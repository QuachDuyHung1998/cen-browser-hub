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
    private struct CommandError: LocalizedError {
        let message: String
        var errorDescription: String? { "Trình duyệt từ chối thao tác trên tab. \(message)" }
    }
    private let writer: FileHandle
    private let reader: FileHandle
    private let output = DispatchQueue(label: "cenbrowserhub.cdp.write")
    private var buffer = Data()
    private var counter = 0
    private var pending = [Int: CheckedContinuation<Object, Error>]()
    private var targetSessions = [String: String]()
    private var sessionTypes = [String: String]()
    private var configuredSessions = [String: BrowserEnvironment]()
    private var configuring = [String: Task<Void, Error>]()
    private var currentEnvironment: BrowserEnvironment?
    private var autoAttachEnabled = false
    private(set) var exited = false
    let pid: pid_t
    var onExit: (() -> Void)?
    var onEnvironmentError: ((String) -> Void)?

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
                cbh_chrome_spawn(binary, argBuf.baseAddress, envBuf.baseAddress, &pid, &input, &output)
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
                if let error = object["error"] as? Object {
                    cont.resume(throwing: CommandError(message: error["message"] as? String ?? ""))
                }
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
            let waiting = params["waitingForDebugger"] as? Bool == true
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await configureSession(sessionId)
                } catch {
                    if sessionTypes[sessionId] != nil && !disconnected {
                        onEnvironmentError?("Không áp dụng được cấu hình cho tab mới. \(error.localizedDescription)")
                    }
                }
                if waiting {
                    _ = try? await call("Runtime.runIfWaitingForDebugger", session: sessionId, timeout: 3)
                }
            }
        case "Target.detachedFromTarget":
            guard let sessionId = params["sessionId"] as? String else { return }
            configuredSessions.removeValue(forKey: sessionId)
            sessionTypes.removeValue(forKey: sessionId)
            if let targetId = params["targetId"] as? String, targetSessions[targetId] == sessionId {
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
        try await configureSession(s)
        return s
    }
    func applyEnvironment(_ env: BrowserEnvironment) async throws {
        currentEnvironment = env
        if !autoAttachEnabled {
            try await call("Target.setAutoAttach", ["autoAttach": true, "waitForDebuggerOnStart": true, "flatten": true], timeout: 5)
            autoAttachEnabled = true
        }
        for page in try await targets() {
            if let id = page["targetId"] as? String {
                do { _ = try await session(for: id) }
                catch {
                    if try await targets().contains(where: { $0["targetId"] as? String == id }) { throw error }
                }
            }
        }
        for (id, type) in Array(sessionTypes) where type != "page" {
            do { try await configureSession(id) }
            catch { if sessionTypes[id] != nil { throw error } }
        }
    }
    private func configureSession(_ sessionId: String) async throws {
        while let type = sessionTypes[sessionId], let env = currentEnvironment, configuredSessions[sessionId] != env {
            if let task = configuring[sessionId] {
                try await task.value
                continue
            }
            let task = Task { @MainActor in
                defer { configuring[sessionId] = nil }
                try await installEnvironment(env, sessionId: sessionId, targetType: type)
                if sessionTypes[sessionId] != nil { configuredSessions[sessionId] = env }
            }
            configuring[sessionId] = task
            try await task.value
        }
    }
    private func installEnvironment(_ env: BrowserEnvironment, sessionId: String, targetType: String) async throws {
        // Emulation methods on pages also apply to their in-process frames.
        // Non-page targets support different subsets of the protocol.
        guard ["page", "iframe"].contains(targetType) else {
            if !env.timezone.isEmpty || configuredSessions[sessionId]?.timezone.isEmpty == false {
                _ = try? await call("Emulation.setTimezoneOverride", ["timezoneId": env.timezone], session: sessionId, timeout: 3)
            }
            return
        }
        let previous = configuredSessions[sessionId]
        if previous != nil && previous?.timezone != env.timezone && !(previous?.timezone.isEmpty ?? true) {
            try await call("Emulation.setTimezoneOverride", ["timezoneId": ""], session: sessionId, timeout: 3)
        }
        if !env.timezone.isEmpty && previous?.timezone != env.timezone {
            do { try await call("Emulation.setTimezoneOverride", ["timezoneId": env.timezone], session: sessionId, timeout: 3) }
            catch let error as CommandError where error.message == "Timezone override is already in effect" &&
                configuredSessions.values.contains(where: { $0.timezone == env.timezone }) {
                // A same-process popup inherits the existing renderer override.
            }
        }

        if previous != nil && previous?.locale != env.locale {
            try await call("Emulation.setLocaleOverride", [:], session: sessionId, timeout: 3)
        }
        if !env.locale.isEmpty && previous?.locale != env.locale {
            do { try await call("Emulation.setLocaleOverride", ["locale": env.locale], session: sessionId, timeout: 3) }
            catch let error as CommandError where error.message == "Another locale override is already in effect" &&
                configuredSessions.values.contains(where: { $0.locale == env.locale }) {
                // The shared renderer already has this profile's locale.
            }
        }

        if let lat = env.latitude, let lon = env.longitude {
            if previous?.latitude != lat || previous?.longitude != lon || previous?.accuracy != env.accuracy {
                try await call("Emulation.setGeolocationOverride", ["latitude": lat, "longitude": lon, "accuracy": env.accuracy], session: sessionId, timeout: 3)
            }
        } else if previous?.latitude != nil {
            try await call("Emulation.clearGeolocationOverride", [:], session: sessionId, timeout: 3)
        }
    }
    func focus(_ target: String) async throws {
        try await call("Target.activateTarget", ["targetId": target])
        activate()
    }
    func activate() {
        NSRunningApplication(processIdentifier: pid)?.activate(options: [])
    }
    struct NavigationError: LocalizedError {
        let detail: String
        var errorDescription: String? { detail }
    }
    func navigate(_ target: String, to url: String) async throws {
        let s = try await session(for: target)
        let result: Object
        do { result = try await call("Page.navigate", ["url": url], session: s) }
        catch {
            if disconnected { throw error }
            throw NavigationError(detail: error.localizedDescription)
        }
        if let reason = result["errorText"] as? String { throw NavigationError(detail: reason) }
    }

    func measureProbe(relay: Relay, preferredIP: String = "") async throws -> ProbeResult {
        let endpoints = Relay.orderedProbes(preferredIP: preferredIP)
        let startEpoch = relay.generation
        let target = try await newTab("about:blank", background: true)
        do {
            let s = try await session(for: target)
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
            guard let fallback = familyMismatchFallback else { throw lastError }
            _ = try? await call("Target.closeTarget", ["targetId": target], timeout: 3)
            return fallback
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
        let nav: Object
        do { nav = try await call("Page.navigate", ["url": url], session: session, timeout: 12) }
        catch {
            if let reason = relay.probeProblem { throw Problem(reason) }
            if relay.vpn != nil && !disconnected {
                throw Problem("Không nhận được phản hồi từ \(endpoint.host) qua OpenVPN. Kiểm tra DNS và kết nối VPN.")
            }
            throw error
        }
        if let reason = nav["errorText"] as? String {
            if let problem = relay.probeProblem { throw Problem(problem) }
            let route = relay.vpn == nil ? "proxy" : "OpenVPN"
            let code = reason.range(of: #"^net::ERR_[A-Z0-9_]{1,64}$"#, options: .regularExpression) != nil ? " (\(reason))" : ""
            throw Problem("Không truy cập được \(endpoint.host) qua \(route)\(code).")
        }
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

    @MainActor static func binary() throws -> String {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome")
            ?? URL(fileURLWithPath: "/Applications/Google Chrome.app")
        guard let browser = inspectCandidate(url) else {
            throw Problem("Hãy cài Google Chrome hoặc Fingerprint Chromium vào thư mục Applications.")
        }
        return browser.executablePath
    }

    // Dashboard polls every second. Reinspect a framework only after its file changes.
    @MainActor private static var fingerprintSupport = [String: (inode: UInt64, size: UInt64, modified: Date, supported: Bool)]()
    @MainActor private static func supportsFingerprint(_ framework: URL) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: framework.path),
              let inode = attributes[.systemFileNumber] as? NSNumber,
              let size = attributes[.size] as? NSNumber,
              let modified = attributes[.modificationDate] as? Date else { return false }
        if let old = fingerprintSupport[framework.path], old.inode == inode.uint64Value,
           old.size == size.uint64Value, old.modified == modified { return old.supported }
        guard let binary = try? Data(contentsOf: framework, options: .alwaysMapped) else { return false }
        let switches = ["fingerprint", "fingerprint-platform", "fingerprint-brand", "fingerprint-hardware-concurrency"]
        let supported = switches.allSatisfy { binary.range(of: Data(("\0" + $0 + "\0").utf8)) != nil }
        fingerprintSupport[framework.path] = (inode.uint64Value, size.uint64Value, modified, supported)
        return supported
    }

    @MainActor private static func inspectCandidate(_ url: URL) -> ResolvedBrowser? {
        let selected = url.standardizedFileURL.resolvingSymlinksInPath()
        // Accept an existing saved executable path only if it is the main executable of a browser bundle.
        let app = selected.pathExtension == "app" ? selected : selected.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard app.pathExtension == "app", let bundle = Bundle(url: app),
              let executable = bundle.executableURL?.resolvingSymlinksInPath(),
              selected == app || executable.path == selected.path,
              executable.deletingLastPathComponent().path == app.appendingPathComponent("Contents/MacOS").path,
              FileManager.default.isExecutableFile(atPath: executable.path) else { return nil }
        let name = executable.lastPathComponent
        let frameworkName = "\(name) Framework"
        let framework = app.appendingPathComponent("Contents/Frameworks/\(frameworkName).framework")
        let library = framework.appendingPathComponent(frameworkName).resolvingSymlinksInPath()
        guard FileManager.default.isExecutableFile(atPath: library.path),
              FileManager.default.fileExists(atPath: framework.appendingPathComponent("Resources/chrome_100_percent.pak").path) else { return nil }
        let supported = bundle.bundleIdentifier != "com.google.Chrome" && supportsFingerprint(library)
        let title = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? name
        return ResolvedBrowser(executablePath: executable.path, displayName: supported ? "\(title) (Antidetect)" : title, isAntidetect: supported)
    }

    @MainActor static func detectAntidetect() -> ResolvedBrowser? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates: [URL] = [
            Paths.root.appendingPathComponent("Browser/Fingerprint Chromium.app"),
            Paths.root.appendingPathComponent("Browser/Chromium.app"),
            Paths.root.appendingPathComponent("Browser/CloakBrowser.app"),
            URL(fileURLWithPath: "/Applications/Fingerprint Chromium.app"),
            home.appendingPathComponent("Applications/Fingerprint Chromium.app"),
            URL(fileURLWithPath: "/Applications/CloakBrowser.app"),
            home.appendingPathComponent("Applications/CloakBrowser.app"),
            URL(fileURLWithPath: "/Applications/Chromium.app"),
            home.appendingPathComponent("Applications/Chromium.app")
        ]
        for candidate in candidates {
            if let found = inspectCandidate(candidate), found.isAntidetect {
                return found
            }
        }
        return nil
    }

    @MainActor static func resolveBrowser(for profile: Profile) throws -> ResolvedBrowser {
        let custom = profile.fingerprint.customBrowserPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            guard let found = inspectCandidate(URL(fileURLWithPath: custom)) else {
                throw Problem("Hãy chọn ứng dụng Chrome hoặc Chromium hợp lệ tại đường dẫn \(custom).")
            }
            guard profile.fingerprint.browser != .antidetect || found.isAntidetect else {
                throw Problem("Ứng dụng đã chọn thiếu hỗ trợ Fingerprint Chromium. Hãy chọn nhân tương thích hoặc đổi chế độ trình duyệt.")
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

    private static func requireIdle(_ dir: URL) throws {
        let fm = FileManager.default
        let lockPath = dir.appendingPathComponent("SingletonLock").path
        if let target = try? fm.destinationOfSymbolicLink(atPath: lockPath),
           let dash = target.lastIndex(of: "-"),
           let pid = Int32(target[target.index(after: dash)...]),
           cbh_is_chrome_process(pid) != 0 {
            // Chrome owns stale-lock recovery. Never edit its preferences while it is running.
            throw Problem("Thư mục profile đang được trình duyệt sử dụng. Hãy đóng đúng phiên đó rồi thử lại.")
        }
    }

    static func diskUsage(for id: UUID, clear: Bool, root: URL = Paths.root) throws -> DiskUsage {
        let fm = FileManager.default
        let resolvedRoot = root.resolvingSymlinksInPath()
        let dir = resolvedRoot.appendingPathComponent("Profiles/\(id.uuidString)", isDirectory: true)
        guard dir.resolvingSymlinksInPath().path == dir.path
        else { throw Problem("Thư mục profile là liên kết. Không thể dọn tự động.") }
        let names = ["Default/Cache", "Default/Code Cache", "Default/GPUCache", "ShaderCache", "GrShaderCache"]
        let cacheDirs = names.map { dir.appendingPathComponent($0, isDirectory: true) }
        let cachePaths = names.map { "/Profiles/\(id.uuidString)/\($0)/" }
        if clear {
            try requireIdle(dir)
            for cache in cacheDirs where fm.fileExists(atPath: cache.path) {
                guard cache.resolvingSymlinksInPath().path.hasPrefix(dir.resolvingSymlinksInPath().path + "/"),
                      (try cache.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true,
                      (try cache.deletingLastPathComponent().resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true
                else { throw Problem("Bỏ qua cache có liên kết.") }
                try fm.removeItem(at: cache)
            }
        }
        var total: Int64 = 0, cache: Int64 = 0
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]
        if let files = fm.enumerator(at: dir, includingPropertiesForKeys: Array(keys)) {
            for case let url as URL in files {
                guard let info = try? url.resourceValues(forKeys: keys), info.isRegularFile == true, info.isSymbolicLink != true else { continue }
                let bytes = Int64(info.fileSize ?? 0)
                total += bytes
                let path = url.path
                if cachePaths.contains(where: { path.contains($0) }) { cache += bytes }
            }
        }
        return DiskUsage(total: total, cache: cache)
    }

    static func prepare(_ p: Profile, root: URL = Paths.root, downloadsRoot: URL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]) throws -> URL {
        let dir = root.appendingPathComponent("Profiles/\(p.id.uuidString)")
        let fm = FileManager.default
        try requireIdle(dir)
        let sub = dir.appendingPathComponent("Default")
        try Paths.privateDirectory(sub)
        let downloads = p.downloads.isEmpty ? Paths.productDirectory(in: downloadsRoot).appendingPathComponent(p.id.uuidString) : URL(fileURLWithPath: p.downloads)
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
        try requireIdle(dir)
        do {
            try fm.removeItem(at: dir)
        } catch let error as CocoaError where [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) {
            // A previous attempt may already have removed the directory.
        }
        let defaultDownloads = Paths.productDirectory(in: downloadsRoot).appendingPathComponent(id.uuidString)
        if let items = try? fm.contentsOfDirectory(atPath: defaultDownloads.path), items.isEmpty {
            try? fm.removeItem(at: defaultDownloads)
        }
    }
}
