import Foundation
import Network
import Core

@MainActor private final class Session {
    var profile: Profile
    let relay: Relay
    var browser: ChromePipe?
    var launchLanguage = ""
    var engineName = ""
    var phase = Phase.checking
    var message = ""
    var measured = ""
    var candidate = ""
    var wanted = Action.open
    var credentialChanged = false
    var checkingReplacement = false
    var busy = false
    var launchedPages = false
    var initialTarget: String?
    init(_ profile: Profile, _ relay: Relay) { self.profile = profile; self.relay = relay }
}

@MainActor final class Coordinator {
    let storage: Storage
    private var sessions = [UUID: Session]()
    private var endedMessages = [UUID: String]()
    typealias Launcher = @MainActor (Profile, UInt16, URL?) throws -> (ChromePipe, ResolvedBrowser)
    typealias RelayFactory = (ProxyConfig, String?) -> Relay
    typealias DataCleaner = @MainActor (UUID) throws -> Void
    private let makeBrowser: Launcher
    private let makeRelay: RelayFactory
    private let cleanData: DataCleaner
    var onShutdown: (() -> Void)?

    init(storage: Storage, makeBrowser: @escaping Launcher = { profile, port, probeDirectory in
        let resolved = try ChromeLaunch.resolveBrowser(for: profile)
        let dir = try probeDirectory ?? ChromeLaunch.prepare(profile)
        let env = GeoCatalog.resolveEnvironment(for: profile)
        let args = ChromeLaunch.arguments(profile: profile, dir: dir, port: port, isAntidetect: resolved.isAntidetect, environment: env)
        let mode = probeDirectory == nil ? [] : ["--headless=new"]
        let pipe = try ChromePipe(binary: resolved.executablePath, arguments: mode + args, timezone: env.timezone)
        return (pipe, resolved)
    }, makeRelay: @escaping RelayFactory = { Relay(config: $0, password: $1) }, cleanData: @escaping DataCleaner = {
        try ChromeLaunch.removeData(for: $0)
    }) {
        self.storage = storage
        self.makeBrowser = makeBrowser
        self.makeRelay = makeRelay
        self.cleanData = cleanData
    }

    private var reserved: [UUID: String] { sessions.mapValues { $0.profile.pinnedIP } }
    private func pending(_ p: Profile, _ s: Session) -> Bool {
        let a = s.profile
        return s.credentialChanged || p.proxy != a.proxy || p.fingerprint != a.fingerprint ||
            p.pinnedIP != a.pinnedIP || p.pages != a.pages || p.downloads != a.downloads ||
            p.width != a.width || p.height != a.height || p.x != a.x || p.y != a.y || p.language != a.language
    }
    func rows() -> [Row] {
        storage.profiles.map { p in
            guard let s = sessions[p.id] else { return Row(p, .stopped, endedMessages[p.id] ?? "", false, "", "", "") }
            return Row(p, s.phase, s.message, pending(p, s), s.measured, s.profile.pinnedIP, s.engineName)
        }
    }
    private func makeReply(importedCount: Int? = nil, error: String? = nil) -> Reply {
        let detected = ChromeLaunch.detectAntidetect()
        return Reply(rows(), importedCount: importedCount, antidetectAvailable: detected != nil, antidetectName: detected?.displayName, error: error)
    }
    func handle(_ req: Request) async -> Reply {
        do {
            switch req.action {
            case .list:
                break
            case .save:
                guard let p = req.profile else { throw Problem("Thiếu cấu hình.") }
                try storage.save(p, newPassword: req.password, reserved: reserved)
                if req.password != nil, let s = sessions[p.id] {
                    s.credentialChanged = true
                    s.message = "Mật khẩu mới áp dụng khi mở lại phiên."
                }
            case .importProfiles:
                guard let list = req.profiles else { throw Problem("Thiếu danh sách profile cần nhập.") }
                let count = try storage.importProfiles(list, reserved: reserved)
                return makeReply(importedCount: count)
            case .delete:
                guard let id = req.id else { throw Problem("Thiếu mã profile.") }
                try await deleteProfile(id, removeData: req.removeData ?? true)
            case .shutdown:
                guard sessions.isEmpty else {
                    throw Problem("Đang có phiên hoạt động. Hãy đóng các phiên trước khi khởi động lại tiến trình nền.")
                }
                onShutdown?()
            case .close:
                guard let id = req.id, storage.profiles.contains(where: { $0.id == id }) else { throw Problem("Profile không tồn tại.") }
                await close(id)
            case .open, .check, .pin, .retry:
                guard let id = req.id, let p = storage.profiles.first(where: { $0.id == id }) else { throw Problem("Profile không tồn tại.") }
                try await operate(req.action, profile: p)
            }
            return makeReply()
        } catch { return makeReply(error: error.localizedDescription) }
    }
    private func close(_ id: UUID) async {
        guard let s = sessions[id] else { return }
        s.phase = .closing
        s.relay.stop()
        if let browser = s.browser { await browser.close() }
        else { sessions[id] = nil }
    }
    private func deleteProfile(_ id: UUID, removeData: Bool) async throws {
        if sessions[id] != nil {
            await close(id)
            for _ in 0..<80 where sessions[id] != nil {
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            guard sessions[id] == nil else {
                throw Problem("Phiên trình duyệt chưa đóng hoàn tất. Vui lòng thử lại sau giây lát.")
            }
        }
        guard storage.profiles.contains(where: { $0.id == id }) else { throw Problem("Profile không tồn tại.") }
        if removeData {
            try cleanData(id)
        }
        try storage.delete(id: id)
        endedMessages[id] = nil
    }
    private func measureBeforeLaunch(_ s: Session, port: UInt16) async throws {
        // Chromium sends the first navigation request before a new target receives CDP settings.
        // Measure through the locked relay using a disposable profile, then write native preferences.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("CenBrowserHub-Probe-\(UUID())")
        try Paths.privateDirectory(dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        let (probe, _) = try makeBrowser(s.profile, port, dir)
        let epoch = s.relay.generation
        let result: Result<ProbeResult, Error>
        do { result = .success(try await probe.measureProbe(relay: s.relay, preferredIP: s.profile.pinnedIP)) }
        catch { result = .failure(error) }
        await probe.close()
        while !probe.exited { try await Task.sleep(nanoseconds: 50_000_000) }
        guard sessions[s.profile.id] === s, s.phase != .closing, s.relay.generation == epoch else {
            throw Problem(s.message.isEmpty ? "Phiên hoặc đường truyền vừa thay đổi." : s.message)
        }
        try accept(result.get(), for: s, expected: s.profile.pinnedIP, pin: false)
    }
    private func launch(_ s: Session) async throws {
        let port = try await s.relay.start()
        guard sessions[s.profile.id] === s, s.phase != .closing else { throw Problem("Phiên đã đóng.") }
        let hasPinnedCountry = !s.profile.pinnedIP.isEmpty && s.profile.geo.sourceIP == s.profile.pinnedIP && !s.profile.geo.countryCode.isEmpty
        if s.profile.fingerprint.autoLanguage && !hasPinnedCountry {
            try await measureBeforeLaunch(s, port: port)
        }
        let profile = s.profile
        let (chrome, resolved) = try makeBrowser(profile, port, nil)
        s.launchLanguage = GeoCatalog.resolveEnvironment(for: profile).acceptLanguage
        s.browser = chrome
        s.engineName = resolved.displayName
        chrome.onEnvironmentError = { [weak s] message in
            guard let s, s.phase != .closing else { return }
            s.relay.fault(message)
        }
        chrome.onExit = { [weak self, weak s] in
            guard let self, let s, sessions[profile.id] === s else { return }
            if s.phase == .checking { endedMessages[profile.id] = "Trình duyệt đã thoát trong lúc khởi động hoặc kiểm tra." }
            s.relay.stop()
            sessions[profile.id] = nil
        }
        var targets = try await chrome.targets()
        for _ in 0..<30 where targets.isEmpty {
            try await Task.sleep(nanoseconds: 100_000_000)
            targets = try await chrome.targets()
        }
        if let target = targets.first?["targetId"] as? String {
            let window = try await chrome.call("Browser.getWindowForTarget", ["targetId": target])
            if let windowID = window["windowId"] as? Int {
                _ = try? await chrome.call("Browser.setWindowBounds", ["windowId": windowID,
                    "bounds": ["left": profile.x, "top": profile.y, "width": profile.width, "height": profile.height]])
            }
        }
        s.initialTarget = targets.first(where: { $0["url"] as? String == "about:blank" })?["targetId"] as? String
        try await chrome.applyEnvironment(GeoCatalog.resolveEnvironment(for: s.profile))
    }
    private func operate(_ action: Action, profile: Profile) async throws {
        let s: Session
        let fresh = sessions[profile.id] == nil
        if let existing = sessions[profile.id] { s = existing }
        else {
            guard action != .pin else { throw Problem("Hãy kiểm tra lại IP.") }
            let relay = makeRelay(profile.proxy, try storage.password(profile))
            s = Session(profile, relay)
            sessions[profile.id] = s
            endedMessages[profile.id] = nil
            relay.onRecheck = { [weak self, weak s] in
                guard let self, let s, s.phase == .ready, !s.checkingReplacement else { return }
                s.checkingReplacement = true
                s.phase = .checking
                Task { @MainActor in await self.verifyReplacement(s) }
            }
            relay.onFault = { [weak s] reason in
                guard let s, s.phase != .closing else { return }
                s.message = reason
                s.candidate = ""
                s.phase = .blocked
            }
        }
        guard !s.busy, !s.checkingReplacement, s.phase != .closing else { throw Problem("Phiên đang xử lý. Vui lòng chờ.") }
        let pinning = action == .pin
        if pinning {
            guard !s.candidate.isEmpty, s.phase == .awaitingPin, !pending(profile, s) else {
                throw Problem("Cấu hình đã thay đổi hoặc IP chưa được đo. Hãy đóng và mở lại phiên.")
            }
        } else if action != .retry { s.wanted = action }
        if pinning && s.wanted == .check { s.wanted = .open }
        let expectedCandidate = s.candidate
        s.busy = true
        defer { s.busy = false }
        s.phase = .checking
        s.message = ""
        do {
            if action == .retry && !fresh {
                try await s.relay.reconnectVPNIfNeeded()
            }
            let epoch = s.relay.generation
            if fresh { try await launch(s) }
            guard let chrome = s.browser else { throw Problem("Trình duyệt chưa sẵn sàng.") }
            // A cold, unpinned profile already has a candidate from the disposable browser.
            // Confirmation always measures again in the actual browser before releasing traffic.
            if !fresh || s.measured.isEmpty || !s.profile.pinnedIP.isEmpty {
                let probe = try await chrome.measureProbe(relay: s.relay, preferredIP: s.profile.pinnedIP)
                guard sessions[profile.id] === s, s.phase != .closing, s.relay.generation == epoch else {
                    throw Problem(s.message.isEmpty ? "Đường truyền vừa thay đổi. Hãy thử lại." : s.message)
                }
                let expected = pinning ? expectedCandidate : s.profile.pinnedIP
                try accept(probe, for: s, expected: expected, pin: pinning)
            }
            try await applyVerifiedEnvironment(s, chrome)
            guard sessions[profile.id] === s, s.phase != .closing, s.relay.generation == epoch else {
                throw Problem(s.message.isEmpty ? "Phiên hoặc đường truyền vừa thay đổi." : s.message)
            }
            if s.profile.pinnedIP.isEmpty {
                s.candidate = s.measured
                s.phase = .awaitingPin
                let location = [s.profile.geo.countryCode, s.profile.geo.timezone].filter { !$0.isEmpty }.joined(separator: " · ")
                let detail = location.isEmpty ? "" : " (\(location))"
                s.message = "IP của profile là \(s.measured)\(detail). Chọn Lưu và mở để dùng IP này."
                return
            }
            s.relay.allow()
            s.phase = .ready
            if s.wanted != .check { try await present(s, chrome) }
        } catch {
            if sessions[profile.id] === s && s.phase != .closing {
                if s.phase != .blocked { s.message = error.localizedDescription }
                s.phase = .blocked
                s.relay.holdNew()
                if s.browser == nil {
                    s.relay.stop()
                    sessions[profile.id] = nil
                    endedMessages[profile.id] = s.message
                }
            }
            throw Problem(s.message.isEmpty ? error.localizedDescription : s.message)
        }
    }
    private func accept(_ probe: ProbeResult, for s: Session, expected: String, pin: Bool) throws {
        s.measured = probe.ip
        if pin {
            guard let current = storage.profiles.first(where: { $0.id == s.profile.id }), !pending(current, s) else {
                throw Problem("Cấu hình đã thay đổi. Đóng và mở lại phiên.")
            }
        }
        do {
            s.profile.geo = try storage.record(for: s.profile, measured: probe.ip, expected: expected,
                                              pin: pin, geo: probe.geo, reserved: reserved)
            if pin {
                s.profile.pinnedIP = probe.ip
                s.candidate = ""
            }
        } catch {
            s.relay.fault(error.localizedDescription)
            throw error
        }
    }
    private func applyVerifiedEnvironment(_ s: Session, _ browser: ChromePipe) async throws {
        let env = GeoCatalog.resolveEnvironment(for: s.profile)
        guard env.acceptLanguage == s.launchLanguage else {
            let message = "Ngôn ngữ theo IP vừa thay đổi. Đóng và mở lại phiên để cập nhật ngôn ngữ cho mọi yêu cầu."
            s.relay.fault(message)
            throw Problem(message)
        }
        try await browser.applyEnvironment(env)
    }
    private func verifyReplacement(_ s: Session) async {
        defer { s.checkingReplacement = false }
        guard let browser = s.browser else { s.relay.holdNew(); return }
        let epoch = s.relay.generation
        do {
            let probe = try await browser.measureProbe(relay: s.relay, preferredIP: s.profile.pinnedIP)
            guard sessions[s.profile.id] === s, s.phase != .closing, epoch == s.relay.generation else { return }
            try accept(probe, for: s, expected: s.profile.pinnedIP, pin: false)
            try await applyVerifiedEnvironment(s, browser)
            guard sessions[s.profile.id] === s, s.phase != .closing, epoch == s.relay.generation else { return }
            s.phase = .ready
            s.message = ""
            s.relay.allow()
        } catch {
            guard sessions[s.profile.id] === s, s.phase != .closing, epoch == s.relay.generation else { return }
            s.relay.holdNew()
            s.phase = .blocked
            s.message = error.localizedDescription
        }
    }
    private func present(_ s: Session, _ chrome: ChromePipe) async throws {
        let pages = try await chrome.targets()
        if !s.launchedPages {
            let urls = s.profile.urls
            var first: String?
            var warnings = [String]()
            for url in urls.isEmpty ? ["about:blank"] : urls {
                let target: String
                if first == nil, let initial = s.initialTarget,
                   pages.contains(where: { $0["targetId"] as? String == initial && $0["url"] as? String == "about:blank" }) {
                    target = initial
                } else {
                    target = try await chrome.newTab("about:blank", background: first != nil)
                }
                s.initialTarget = nil
                if first == nil { first = target }
                if url == "about:blank" { _ = try await chrome.session(for: target) }
                else {
                    do { try await chrome.navigate(target, to: url) }
                    catch let error as ChromePipe.NavigationError {
                        let host = URLComponents(string: url)?.host ?? url
                        warnings.append("Không tải được trang mở đầu \(host) (\(error.detail)).")
                    }
                }
                guard sessions[s.profile.id] === s, s.relay.open, s.phase != .closing else {
                    throw Problem(s.message.isEmpty ? "Phiên hoặc đường truyền đã đóng." : s.message)
                }
            }
            s.launchedPages = true
            if !warnings.isEmpty { s.message = warnings.joined(separator: "\n") }
            if let first { try await chrome.focus(first) }
        } else if !pages.isEmpty {
            chrome.activate()
        } else {
            let fresh = try await chrome.newTab("about:blank", background: false)
            _ = try await chrome.session(for: fresh)
            chrome.activate()
        }
    }
}
