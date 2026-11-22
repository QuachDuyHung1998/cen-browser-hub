import Foundation
import AppKit
import Darwin
import Bridge
import Core

@MainActor final class ChromePipe {
    typealias Object = [String: Any]
    private let writer: FileHandle
    private let reader: FileHandle
    private let output = DispatchQueue(label: "cenproxy.cdp.write")
    private var buffer = Data()
    private var counter = 0
    private var pending = [Int: CheckedContinuation<Object, Error>]()
    private(set) var exited = false
    let pid: pid_t
    var onExit: (() -> Void)?

    init(binary: String, arguments: [String]) throws {
        var pid: pid_t = 0
        var input: Int32 = -1, output: Int32 = -1
        let args = ([binary] + arguments).map { strdup($0) } + [nil]
        defer { args.forEach { free($0) } }
        let err = args.withUnsafeBufferPointer { cp_chrome_spawn(binary, $0.baseAddress, &pid, &input, &output) }
        guard err == 0 else { throw Problem("Không mở được Chrome: \(String(cString: strerror(err)))") }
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
        for callback in callbacks { callback.resume(throwing: Problem("Phiên Chrome đã ngắt kết nối.")) }
        if !exited { kill(pid, SIGTERM) }
    }
    private func ingest(_ bytes: Data) {
        buffer.append(bytes)
        while let end = buffer.firstIndex(of: 0) {
            let frame = buffer[..<end]
            defer { buffer.removeSubrange(...end) }
            guard let object = (try? JSONSerialization.jsonObject(with: frame)) as? Object,
                  let id = object["id"] as? Int, let cont = pending.removeValue(forKey: id) else { continue }
            if object["error"] != nil { cont.resume(throwing: Problem("Chrome từ chối thao tác trên tab. Hãy thử lại.")) }
            else { cont.resume(returning: object["result"] as? Object ?? [:]) }
        }
        if buffer.count > 16 * 1024 * 1024 { pipeClosed() }
    }
    @discardableResult
    func call(_ method: String, _ params: Object = [:], session: String? = nil, timeout: Double = 10) async throws -> Object {
        guard !disconnected else { throw Problem("Chrome đã đóng.") }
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
                self?.pending.removeValue(forKey: id)?.resume(throwing: Problem("Chrome hoặc dịch vụ đo IP không phản hồi đúng hạn."))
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
            throw Problem("Không tạo được tab Chrome.")
        }
        return id
    }
    func targets() async throws -> [Object] {
        (try await call("Target.getTargets")["targetInfos"] as? [Object] ?? []).filter { $0["type"] as? String == "page" }
    }
    func attach(_ target: String) async throws -> String {
        guard let session = try await call("Target.attachToTarget", ["targetId": target, "flatten": true])["sessionId"] as? String else { throw Problem("Không thể điều khiển tab.") }
        return session
    }
    func focus(_ target: String) async throws {
        try await call("Target.activateTarget", ["targetId": target])
        activate()
    }
    func activate() {
        NSRunningApplication(processIdentifier: pid)?.activate(options: [])
    }
    func navigate(_ target: String, to url: String) async throws {
        let session = try await attach(target)
        do {
            let result = try await call("Page.navigate", ["url": url], session: session)
            if result["errorText"] != nil { throw Problem("Chrome không tải được trang đã chọn.") }
        } catch {
            _ = try? await call("Target.detachFromTarget", ["sessionId": session])
            throw error
        }
        _ = try? await call("Target.detachFromTarget", ["sessionId": session])
    }

    func measureIP(relay: Relay, preferredIP: String = "") async throws -> String {
        let endpoints = Relay.orderedProbes(preferredIP: preferredIP)
        let startEpoch = relay.generation
        let target = try await newTab("about:blank", background: true)
        do {
            let session = try await attach(target)
            try await call("Network.enable", session: session)
            try await call("Network.setCacheDisabled", ["cacheDisabled": true], session: session)
            try await call("Network.setBypassServiceWorker", ["bypass": true], session: session)

            var lastError: Error = Problem("Dịch vụ đo IP không truy cập được qua proxy.")
            for endpoint in endpoints {
                guard relay.generation == startEpoch, !disconnected else { break }
                do {
                    let ip = try await probeOnce(endpoint, session: session, relay: relay, epoch: startEpoch)
                    _ = try? await call("Target.closeTarget", ["targetId": target], timeout: 3)
                    return ip
                } catch {
                    lastError = error
                    if relay.generation != startEpoch || disconnected { break }
                }
            }
            _ = try? await call("Target.closeTarget", ["targetId": target], timeout: 3)
            throw lastError
        } catch {
            _ = try? await call("Target.closeTarget", ["targetId": target], timeout: 3)
            throw error
        }
    }

    private func probeOnce(_ endpoint: ProbeEndpoint, session: String, relay: Relay, epoch: Int) async throws -> String {
        relay.resetProbe()
        let transfers = relay.probeTransfers
        let sep = endpoint.path.contains("?") ? "&" : "?"
        let url = "https://\(endpoint.host)\(endpoint.path)\(sep)check=\(UUID().uuidString)"
        let nav = try await call("Page.navigate", ["url": url], session: session, timeout: 12)
        guard nav["errorText"] == nil else { throw Problem("Dịch vụ đo IP không truy cập được qua proxy.") }
        let script = "location.href === '\(url)' && document.readyState === 'complete' ? (document.querySelector('pre')?.textContent ?? document.body?.innerText ?? '').slice(0, 256) : null"
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            guard relay.generation == epoch else { throw Problem("Đường truyền proxy gặp sự cố trong lúc đo IP.") }
            let value = try await call("Runtime.evaluate", ["expression": script, "returnByValue": true], session: session)
            if let body = (value["result"] as? Object)?["value"] as? String {
                let rawCandidate: String?
                if endpoint.json {
                    let json = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
                    rawCandidate = json?["ip"] as? String
                } else {
                    rawCandidate = body.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                guard let raw = rawCandidate, let ip = canonicalIP(raw) else {
                    throw Problem("Dịch vụ đo IP trả về dữ liệu không hợp lệ.")
                }
                guard relay.probeTransfers > transfers else {
                    throw Problem("Không xác nhận được tab đã đi qua cổng proxy của profile.")
                }
                return ip
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw Problem("Dịch vụ đo IP hết thời gian chờ.")
    }
}

enum ChromeLaunch {
    static func arguments(profile: Profile, dir: URL, port: UInt16) -> [String] {
        ["--user-data-dir=\(dir.path)",
         "--proxy-server=http://127.0.0.1:\(port)",
         "--proxy-bypass-list=<-loopback>",
         "--host-resolver-rules=MAP * ~NOTFOUND , EXCLUDE 127.0.0.1",
         "--disable-quic",
         "--force-webrtc-ip-handling-policy=disable_non_proxied_udp",
         "--disable-sync",
         "--disable-background-mode",
         "--disable-background-networking",
         "--no-first-run",
         "--no-default-browser-check",
         "--remote-debugging-pipe",
         "--lang=\(profile.language)",
         "--window-size=\(profile.width),\(profile.height)",
         "--window-position=\(profile.x),\(profile.y)",
         "about:blank"]
    }
    static func binary() throws -> String {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome")
            ?? URL(fileURLWithPath: "/Applications/Google Chrome.app")
        guard let path = Bundle(url: url)?.executableURL?.path, FileManager.default.isExecutableFile(atPath: path) else {
            throw Problem("Hãy cài Google Chrome vào thư mục Applications.")
        }
        return path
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
            throw Problem("Thư mục profile đang được Chrome sử dụng. Hãy đóng đúng phiên đó rồi thử lại.")
        }
        let sub = dir.appendingPathComponent("Default")
        try Paths.privateDirectory(sub)
        let downloads = p.downloads.isEmpty ? downloadsRoot.appendingPathComponent("CenProxy/\(p.id.uuidString)") : URL(fileURLWithPath: p.downloads)
        try fm.createDirectory(at: downloads, withIntermediateDirectories: true)
        let prefs = sub.appendingPathComponent("Preferences")
        var obj: [String: Any] = [:]
        if fm.fileExists(atPath: prefs.path) {
            guard let existing = try JSONSerialization.jsonObject(with: Data(contentsOf: prefs)) as? [String: Any] else { throw Problem("Tệp Preferences của Chrome không hợp lệ.") }
            obj = existing
        }
        func set(_ section: String, _ key: String, _ value: Any) {
            var group = obj[section] as? [String: Any] ?? [:]
            group[key] = value
            obj[section] = group
        }
        set("intl", "selected_languages", p.language)
        set("intl", "accept_languages", p.language)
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
