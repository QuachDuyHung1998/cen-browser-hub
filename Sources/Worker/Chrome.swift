import Foundation
import AppKit
import Darwin
import Bridge
import Core

struct ResolvedBrowser: Sendable {
    let executablePath: String
    let displayName: String
    let isAntidetect: Bool
}

@MainActor final class ChromePipe {
    typealias Object = [String: Any]
    private let writer: FileHandle
    private let reader: FileHandle
    private let output = DispatchQueue(label: "cenproxy.cdp.write")
    private var buffer = Data()
    private var counter = 0
    private var pending = [Int: CheckedContinuation<Object, Error>]()
    private var targetSessions = [String: String]()
    private var sessionTypes = [String: String]()
    private var configuredSessions = [String: BrowserEnvironment]()
    private var currentEnvironment: BrowserEnvironment?
    private var autoAttachEnabled = false
    private(set) var exited = false
    let pid: pid_t
    var onExit: (() -> Void)?

    init(binary: String, arguments: [String], timezone: String? = nil) throws {
        var pid: pid_t = 0
        var input: Int32 = -1, output: Int32 = -1
        let args = ([binary] + arguments).map { strdup($0) } + [nil]
        defer { args.forEach { free($0) } }

        var envMap = ProcessInfo.processInfo.environment
        if let tz = timezone, GeoCatalog.isValidTimezone(tz) {
            envMap["TZ"] = tz
        }
        let envList = envMap.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { envList.forEach { free($0) } }

        let err = args.withUnsafeBufferPointer { argBuf in
            envList.withUnsafeBufferPointer { envBuf in
                cp_chrome_spawn(binary, argBuf.baseAddress, envBuf.baseAddress, &pid, &input, &output)
            }
        }
        guard err == 0 else { throw Problem("Không mở được trình duyệt: \(String(cString: strerror(err)))") }
        self.pid = pid
        writer = FileHandle(fileDescriptor: input, closeOnDealloc: true)
        reader = FileHandle(fileDescriptor: output, closeOnDealloc: true)
        // A single blocking reader preserves frame ordering, including at EOF.
        let reader = self.reader
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            while true {
                let bytes = reader.availableData
                if bytes.isEmpty { break }
                DispatchQueue.main.async { [weak self] in self?.ingest(bytes) }
            }
            DispatchQueue.main.async { [weak self] in self?.pipeClosed() }
        }
        DispatchQueue.global(qos: .utility).async { [weak self, pid] in
            while waitpid(pid, nil, 0) < 0 && errno == EINTR {}
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.exited = true
                self.pipeClosed()
                self.onExit?()
            }
        }
    }
    private var disconnected = false
    private func pipeClosed() {
        disconnected = true
        let callbacks = Array(pending.values)
        pending.removeAll()
        targetSessions.removeAll()
        sessionTypes.removeAll()
        configuredSessions.removeAll()
        for callback in callbacks { callback.resume(throwing: Problem("Phiên trình duyệt đã ngắt kết nối.")) }
        if !exited { kill(pid, SIGTERM) }
    }
    private func ingest(_ bytes: Data) {
        buffer.append(bytes)
        while let end = buffer.firstIndex(of: 0) {
            let frame = buffer[..<end]
            defer { buffer.removeSubrange(...end) }
            guard let object = (try? JSONSerialization.jsonObject(with: frame)) as? Object else { continue }
            if let id = object["id"] as? Int {
                guard let cont = pending.removeValue(forKey: id) else { continue }
                if object["error"] != nil { cont.resume(throwing: Problem("Trình duyệt từ chối thao tác trên tab. Hãy thử lại.")) }
                else { cont.resume(returning: object["result"] as? Object ?? [:]) }
            } else if let method = object["method"] as? String {
                handleEvent(method, params: object["params"] as? Object ?? [:])
            }
        }
        if buffer.count > 16 * 1024 * 1024 { pipeClosed() }
    }
    private func handleEvent(_ method: String, params: Object) {
        switch method {
        case "Target.attachedToTarget":
            guard let sessionId = params["sessionId"] as? String else { return }
            let info = params["targetInfo"] as? Object
            let type = info?["type"] as? String ?? "page"
            if let targetId = info?["targetId"] as? String {
                targetSessions[targetId] = sessionId
            }
            sessionTypes[sessionId] = type
            if let env = currentEnvironment {
                Task { @MainActor [weak self] in
                    await self?.configureSession(sessionId, targetType: type, env: env)
                }
            }
        case "Target.detachedFromTarget":
            guard let sessionId = params["sessionId"] as? String else { return }
            configuredSessions.removeValue(forKey: sessionId)
            sessionTypes.removeValue(forKey: sessionId)
            if let targetId = params["targetId"] as? String {
                targetSessions.removeValue(forKey: targetId)
            } else {
                targetSessions = targetSessions.filter { $0.value != sessionId }
            }
        default:
            break
        }
    }
    @discardableResult
    func call(_ method: String, _ params: Object = [:], session: String? = nil, timeout: Double = 10) async throws -> Object {
        guard !disconnected else { throw Problem("Trình duyệt đã đóng.") }
        counter += 1
        let id = counter
        var object: Object = ["id": id, "method": method, "params": params]
        object["sessionId"] = session
        var bytes = try JSONSerialization.data(withJSONObject: object)
        bytes.append(0)
        let message = bytes
        return try await withCheckedThrowingContinuation { cont in
            pending[id] = cont
            output.async { [writer] in
                // SIGPIPE is ignored by the helper. EOF is also reported by the reader.
                try? writer.write(contentsOf: message)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.pending.removeValue(forKey: id)?.resume(throwing: Problem("Trình duyệt hoặc dịch vụ đo IP không phản hồi đúng hạn."))
            }
        }
    }
    func close() async {
        if !exited {
            _ = try? await call("Browser.close", timeout: 2)
            let process = pid
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                if self?.exited == false { kill(process, SIGTERM) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [weak self] in
                if self?.exited == false { kill(process, SIGKILL) }
            }
        }
    }
    func newTab(_ url: String, background: Bool) async throws -> String {
        guard let id = try await call("Target.createTarget", ["url": url, "background": background])["targetId"] as? String else {
            throw Problem("Không tạo được tab trình duyệt.")
        }
        return id
    }
    func targets() async throws -> [Object] {
        (try await call("Target.getTargets")["targetInfos"] as? [Object] ?? []).filter { $0["type"] as? String == "page" }
    }
    func attach(_ target: String) async throws -> String {
        guard let session = try await call("Target.attachToTarget", ["targetId": target, "flatten": true])["sessionId"] as? String else {
            throw Problem("Không thể điều khiển tab.")
        }
        targetSessions[target] = session
        if sessionTypes[session] == nil { sessionTypes[session] = "page" }
        return session
    }
    func session(for target: String) async throws -> String {
        let s: String
        if let existing = targetSessions[target] {
            s = existing
        } else {
            s = try await attach(target)
        }
        if let env = currentEnvironment {
            await configureSession(s, targetType: sessionTypes[s] ?? "page", env: env)
        }
        return s
    }
    func applyEnvironment(_ env: BrowserEnvironment) async {
        currentEnvironment = env
        if !autoAttachEnabled {
            autoAttachEnabled = true
            _ = try? await call("Target.setAutoAttach", ["autoAttach": true, "waitForDebuggerOnStart": false, "flatten": true], timeout: 5)
        }
        if let pages = try? await targets() {
            for page in pages {
                if let targetId = page["targetId"] as? String {
                    _ = try? await session(for: targetId)
                }
            }
        }
        for (sessionId, type) in Array(sessionTypes) {
            await configureSession(sessionId, targetType: type, env: env)
        }
    }
    private func configureSession(_ sessionId: String, targetType: String, env: BrowserEnvironment) async {
        let previous = configuredSessions[sessionId]
        guard previous != env else { return }
        configuredSessions[sessionId] = env

        if previous != nil && previous?.timezone != env.timezone && !(previous?.timezone.isEmpty ?? true) {
            _ = try? await call("Emulation.setTimezoneOverride", ["timezoneId": ""], session: sessionId, timeout: 3)
        }
        if !env.timezone.isEmpty && previous?.timezone != env.timezone {
            _ = try? await call("Emulation.setTimezoneOverride", ["timezoneId": env.timezone], session: sessionId, timeout: 3)
        }

        guard ["page", "iframe"].contains(targetType) else { return }

        if previous != nil && previous?.locale != env.locale {
            _ = try? await call("Emulation.setLocaleOverride", [:], session: sessionId, timeout: 3)
        }
        if !env.locale.isEmpty && previous?.locale != env.locale {
            _ = try? await call("Emulation.setLocaleOverride", ["locale": env.locale], session: sessionId, timeout: 3)
        }

        if let lat = env.latitude, let lon = env.longitude {
            if previous?.latitude != lat || previous?.longitude != lon || previous?.accuracy != env.accuracy {
                _ = try? await call("Emulation.setGeolocationOverride", ["latitude": lat, "longitude": lon, "accuracy": env.accuracy], session: sessionId, timeout: 3)
            }
        } else if previous?.latitude != nil {
            _ = try? await call("Emulation.clearGeolocationOverride", [:], session: sessionId, timeout: 3)
        }
    }
    func focus(_ target: String) async throws {
        try await call("Target.activateTarget", ["targetId": target])
        activate()
    }
    func activate() {
        NSRunningApplication(processIdentifier: pid)?.activate(options: [])
    }
    func navigate(_ target: String, to url: String) async throws {
        let s = try await session(for: target)
        let result = try await call("Page.navigate", ["url": url], session: s)
        if result["errorText"] != nil { throw Problem("Trình duyệt không tải được trang đã chọn.") }
    }

    func measureProbe(relay: Relay, preferredIP: String = "") async throws -> ProbeResult {
        let endpoints = Relay.orderedProbes(preferredIP: preferredIP)
        let startEpoch = relay.generation
        let target = try await newTab("about:blank", background: true)
        do {
            let s = try await attach(target)
            try await call("Network.enable", session: s)
            try await call("Network.setCacheDisabled", ["cacheDisabled": true], session: s)
            try await call("Network.setBypassServiceWorker", ["bypass": true], session: s)

            var lastError: Error = Problem("Dịch vụ đo IP không truy cập được qua proxy.")
            var familyMismatchFallback: ProbeResult?
            for endpoint in endpoints {
                guard relay.generation == startEpoch, !disconnected else { break }
                do {
                    let result = try await probeOnce(endpoint, session: s, relay: relay, epoch: startEpoch)
                    if !preferredIP.isEmpty && (result.ip.contains(":") != preferredIP.contains(":")) {
                        if familyMismatchFallback == nil { familyMismatchFallback = result }
                        continue
                    }
                    _ = try? await call("Target.closeTarget", ["targetId": target], timeout: 3)
                    return result
                } catch {
                    lastError = error
                    if relay.generation != startEpoch || disconnected { break }
                }
            }
            _ = try? await call("Target.closeTarget", ["targetId": target], timeout: 3)
            if let fallback = familyMismatchFallback { return fallback }
            throw lastError
        } catch {
            _ = try? await call("Target.closeTarget", ["targetId": target], timeout: 3)
            throw error
        }
    }

    private func probeOnce(_ endpoint: ProbeEndpoint, session: String, relay: Relay, epoch: Int) async throws -> ProbeResult {
        relay.resetProbe()
        let transfers = relay.probeTransfers
        let sep = endpoint.path.contains("?") ? "&" : "?"
        let url = "https://\(endpoint.host)\(endpoint.path)\(sep)check=\(UUID().uuidString)"
        let nav = try await call("Page.navigate", ["url": url], session: session, timeout: 12)
        guard nav["errorText"] == nil else { throw Problem("Dịch vụ đo IP không truy cập được qua proxy.") }
        let script = "location.href === '\(url)' && document.readyState === 'complete' ? (document.querySelector('pre')?.textContent ?? document.body?.innerText ?? '').slice(0, 2048) : null"
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            guard relay.generation == epoch else { throw Problem("Đường truyền proxy gặp sự cố trong lúc đo IP.") }
            let value = try await call("Runtime.evaluate", ["expression": script, "returnByValue": true], session: session)
            if let body = (value["result"] as? Object)?["value"] as? String {
                guard let parsed = ProbeResult.parse(body, json: endpoint.json) else {
                    throw Problem("Dịch vụ đo IP trả về dữ liệu không hợp lệ.")
                }
                guard relay.probeTransfers > transfers else {
                    throw Problem("Không xác nhận được tab đã đi qua cổng proxy của profile.")
                }
                return parsed
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw Problem("Dịch vụ đo IP hết thời gian chờ.")
    }
}

enum ChromeLaunch {
    static func arguments(profile: Profile, dir: URL, port: UInt16, isAntidetect: Bool = false, environment: BrowserEnvironment? = nil) -> [String] {
        let env = environment ?? GeoCatalog.resolveEnvironment(for: profile)
        var args = [
            "--user-data-dir=\(dir.path)",
            "--proxy-server=http://127.0.0.1:\(port)",
            "--proxy-bypass-list=<-loopback>",
            "--disable-quic",
            "--force-webrtc-ip-handling-policy=disable_non_proxied_udp",
            "--disable-sync",
            "--disable-background-mode",
            "--disable-background-networking",
            "--no-first-run",
            "--no-default-browser-check",
            "--remote-debugging-pipe",
            "--lang=\(env.locale)",
            "--window-size=\(profile.width),\(profile.height)",
            "--window-position=\(profile.x),\(profile.y)"
        ]
        if isAntidetect {
            args.append("--disable-blink-features=AutomationControlled")
            args.append("--fingerprint=\(profile.fingerprint.seed)")
            args.append("--fingerprint-platform=\(profile.fingerprint.platform.rawValue)")
            args.append("--fingerprint-brand=\(profile.fingerprint.brand)")
            if profile.fingerprint.hardwareConcurrency > 0 {
                args.append("--fingerprint-hardware-concurrency=\(profile.fingerprint.hardwareConcurrency)")
            }
            if !env.timezone.isEmpty {
                args.append("--timezone=\(env.timezone)")
            }
            args.append("--accept-lang=\(env.acceptLanguage)")
        }
        args.append("about:blank")
        return args
    }

    static func binary() throws -> String {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome")
            ?? URL(fileURLWithPath: "/Applications/Google Chrome.app")
        guard let path = Bundle(url: url)?.executableURL?.path, FileManager.default.isExecutableFile(atPath: path) else {
            throw Problem("Hãy cài Google Chrome hoặc Fingerprint Chromium vào thư mục Applications.")
        }
        return path
    }

    private static func inspectCandidate(_ url: URL, allowGoogleChrome: Bool) -> ResolvedBrowser? {
        let fm = FileManager.default
        if url.pathExtension == "app" || (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            guard let bundle = Bundle(url: url),
                  let exec = bundle.executableURL?.path,
                  fm.isExecutableFile(atPath: exec) else { return nil }
            let bundleID = bundle.bundleIdentifier ?? ""
            let isGoogle = bundleID == "com.google.Chrome"
            if isGoogle && !allowGoogleChrome { return nil }
            let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? url.deletingPathExtension().lastPathComponent
            return ResolvedBrowser(executablePath: exec, displayName: isGoogle ? "Google Chrome" : "\(name) (Antidetect)", isAntidetect: !isGoogle)
        } else if fm.isExecutableFile(atPath: url.path) {
            let isGoogle = url.path.contains("Google Chrome.app")
            if isGoogle && !allowGoogleChrome { return nil }
            return ResolvedBrowser(executablePath: url.path, displayName: isGoogle ? "Google Chrome" : "\(url.lastPathComponent) (Antidetect)", isAntidetect: !isGoogle)
        }
        return nil
    }

    static func detectAntidetect() -> ResolvedBrowser? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates: [URL] = [
            Paths.root.appendingPathComponent("Browser/Fingerprint Chromium.app"),
            Paths.root.appendingPathComponent("Browser/Chromium.app"),
            URL(fileURLWithPath: "/Applications/Fingerprint Chromium.app"),
            home.appendingPathComponent("Applications/Fingerprint Chromium.app"),
            URL(fileURLWithPath: "/Applications/CloakBrowser.app"),
            home.appendingPathComponent("Applications/CloakBrowser.app"),
            URL(fileURLWithPath: "/Applications/Chromium.app"),
            home.appendingPathComponent("Applications/Chromium.app")
        ]
        for candidate in candidates {
            if let found = inspectCandidate(candidate, allowGoogleChrome: false) {
                return found
            }
        }
        return nil
    }

    static func resolveBrowser(for profile: Profile) throws -> ResolvedBrowser {
        let custom = profile.fingerprint.customBrowserPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            guard let found = inspectCandidate(URL(fileURLWithPath: custom), allowGoogleChrome: true) else {
                throw Problem("Không mở được trình duyệt tại đường dẫn: \(custom)")
            }
            return found
        }
        switch profile.fingerprint.browser {
        case .auto:
            if let anti = detectAntidetect() { return anti }
            return ResolvedBrowser(executablePath: try binary(), displayName: "Google Chrome", isAntidetect: false)
        case .antidetect:
            if let anti = detectAntidetect() { return anti }
            throw Problem("Chưa tìm thấy Fingerprint Chromium trong /Applications. Hãy cài Fingerprint Chromium (macOS arm64) hoặc chọn tệp .app trong Sửa profile → Chống phát hiện.")
        case .chrome:
            return ResolvedBrowser(executablePath: try binary(), displayName: "Google Chrome", isAntidetect: false)
        }
    }

    static func prepare(_ p: Profile, root: URL = Paths.root, downloadsRoot: URL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]) throws -> URL {
        let dir = root.appendingPathComponent("Profiles/\(p.id.uuidString)")
        let fm = FileManager.default
        let lockPath = dir.appendingPathComponent("SingletonLock").path
        if let target = try? fm.destinationOfSymbolicLink(atPath: lockPath),
           let dash = target.lastIndex(of: "-"),
           let pid = Int32(target[target.index(after: dash)...]),
           cp_is_chrome_process(pid) != 0 {
            // Chrome owns stale-lock recovery. Never edit its preferences while it is running.
            throw Problem("Thư mục profile đang được trình duyệt sử dụng. Hãy đóng đúng phiên đó rồi thử lại.")
        }
        let sub = dir.appendingPathComponent("Default")
        try Paths.privateDirectory(sub)
        let downloads = p.downloads.isEmpty ? downloadsRoot.appendingPathComponent("CenProxy/\(p.id.uuidString)") : URL(fileURLWithPath: p.downloads)
        try fm.createDirectory(at: downloads, withIntermediateDirectories: true)
        let prefs = sub.appendingPathComponent("Preferences")
        var obj: [String: Any] = [:]
        if fm.fileExists(atPath: prefs.path) {
            guard let existing = try JSONSerialization.jsonObject(with: Data(contentsOf: prefs)) as? [String: Any] else { throw Problem("Tệp Preferences của trình duyệt không hợp lệ.") }
            obj = existing
        }
        func set(_ section: String, _ key: String, _ value: Any) {
            var group = obj[section] as? [String: Any] ?? [:]
            group[key] = value
            obj[section] = group
        }
        let env = GeoCatalog.resolveEnvironment(for: p)
        set("intl", "selected_languages", env.acceptLanguage)
        set("intl", "accept_languages", env.acceptLanguage)
        set("webrtc", "ip_handling_policy", "disable_non_proxied_udp")
        set("dns_prefetching", "enabled", false)
        set("download", "default_directory", downloads.path)
        set("download", "prompt_for_download", false)
        set("session", "restore_on_startup", 5)
        try JSONSerialization.data(withJSONObject: obj).write(to: prefs, options: .atomic)
        return dir
    }

    static func removeData(for id: UUID, root: URL = Paths.root, downloadsRoot: URL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]) throws {
        let fm = FileManager.default
        let dir = root.appendingPathComponent("Profiles/\(id.uuidString)")
        if fm.fileExists(atPath: dir.path) {
            try fm.removeItem(at: dir)
        }
        let defaultDownloads = downloadsRoot.appendingPathComponent("CenProxy/\(id.uuidString)")
        if let items = try? fm.contentsOfDirectory(atPath: defaultDownloads.path), items.isEmpty {
            try? fm.removeItem(at: defaultDownloads)
        }
    }
}
