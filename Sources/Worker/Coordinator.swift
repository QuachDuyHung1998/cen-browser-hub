import Foundation
import Network
import Core

@MainActor private final class Session {
    var profile: Profile
    let relay: Relay
    var browser: ChromePipe?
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
    typealias Launcher = @MainActor (Profile, UInt16) throws -> (ChromePipe, ResolvedBrowser)
    typealias RelayFactory = (ProxyConfig, String?) -> Relay
    typealias DataCleaner = @MainActor (UUID) throws -> Void
    private let makeBrowser: Launcher
    private let makeRelay: RelayFactory
    private let cleanData: DataCleaner
    var onShutdown: (() -> Void)?

    init(storage: Storage, makeBrowser: @escaping Launcher = { profile, port in
        let resolved = try ChromeLaunch.resolveBrowser(for: profile)
        let dir = try ChromeLaunch.prepare(profile)
        let env = GeoCatalog.resolveEnvironment(for: profile)
        let args = ChromeLaunch.arguments(profile: profile, dir: dir, port: port, isAntidetect: resolved.isAntidetect, environment: env)
        let pipe = try ChromePipe(binary: resolved.executablePath, arguments: args, timezone: env.timezone)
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
        try storage.delete(id: id)
        endedMessages[id] = nil
        if removeData {
            try cleanData(id)
        }
    }
    private func launch(_ s: Session) async throws {
        let profile = s.profile
        let port = try await s.relay.start()
        guard sessions[profile.id] === s, s.phase != .closing else { throw Problem("Phiên đã đóng.") }
        let (chrome, resolved) = try makeBrowser(profile, port)
        s.browser = chrome
        s.engineName = resolved.displayName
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
        await chrome.applyEnvironment(GeoCatalog.resolveEnvironment(for: s.profile))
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
            if fresh { try await launch(s) }
            guard let chrome = s.browser else { throw Problem("Trình duyệt chưa sẵn sàng.") }
            let epoch = s.relay.generation
            let probe = try await chrome.measureProbe(relay: s.relay, preferredIP: s.profile.pinnedIP)
            let measured = probe.ip
            guard sessions[profile.id] === s, s.phase != .closing, s.relay.generation == epoch else {
                throw Problem(s.message.isEmpty ? "Đường truyền vừa thay đổi. Hãy thử lại." : s.message)
            }
            s.measured = measured
            let updatedGeo = try storage.record(id: profile.id, measured: measured, pin: false, geo: probe.geo)
            s.profile.geo = updatedGeo
            if let latest = storage.profiles.first(where: { $0.id == profile.id }) {
                s.profile.revision = latest.revision
            }
            do {
                try storage.checkUnique(measured, for: profile.id, reserved: reserved)
                let expected = s.profile.pinnedIP.isEmpty ? (pinning ? expectedCandidate : "") : s.profile.pinnedIP
                guard expected.isEmpty || measured == expected else { throw Problem("Sai IP. Dự kiến \(expected), đo được \(measured).") }
            } catch { s.relay.fault(error.localizedDescription); throw error }
            await chrome.applyEnvironment(GeoCatalog.resolveEnvironment(for: s.profile))
            if s.profile.pinnedIP.isEmpty {
                if !pinning {
                    s.candidate = measured
                    s.phase = .awaitingPin
                    let geoSummary = [updatedGeo.countryCode, updatedGeo.timezone].filter { !$0.isEmpty }.joined(separator: " · ")
                    s.message = geoSummary.isEmpty
                        ? "IP của proxy là \(measured). Chọn Lưu và mở để dùng IP này."
                        : "IP của proxy là \(measured) (\(geoSummary)). Chọn Lưu và mở để dùng IP này."
                    return
                }
                guard let current = storage.profiles.first(where: { $0.id == profile.id }), !pending(current, s) else {
                    throw Problem("Cấu hình đã thay đổi. Đóng và mở lại phiên.")
                }
                let pinnedGeo = try storage.record(id: profile.id, measured: measured, pin: true, geo: probe.geo)
                s.profile.geo = pinnedGeo
                s.profile.pinnedIP = measured
                if let latest = storage.profiles.first(where: { $0.id == profile.id }) {
                    s.profile.revision = latest.revision
                }
                s.candidate = ""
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
    private func verifyReplacement(_ s: Session) async {
        defer { s.checkingReplacement = false }
        guard let browser = s.browser else { s.relay.holdNew(); return }
        let epoch = s.relay.generation
        do {
            let probe = try await browser.measureProbe(relay: s.relay, preferredIP: s.profile.pinnedIP)
            let ip = probe.ip
            guard sessions[s.profile.id] === s, s.phase != .closing, epoch == s.relay.generation else { return }
            s.measured = ip
            let updatedGeo = try storage.record(id: s.profile.id, measured: ip, pin: false, geo: probe.geo)
            s.profile.geo = updatedGeo
            do {
                try storage.checkUnique(ip, for: s.profile.id, reserved: reserved)
                guard ip == s.profile.pinnedIP else { throw Problem("Sai IP. Dự kiến \(s.profile.pinnedIP), đo được \(ip).") }
            } catch { s.relay.fault(error.localizedDescription); return }
            await browser.applyEnvironment(GeoCatalog.resolveEnvironment(for: s.profile))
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
        func openFirst(_ url: String) async throws -> String {
            if let initial = s.initialTarget, pages.contains(where: { $0["targetId"] as? String == initial && $0["url"] as? String == "about:blank" }) {
                s.initialTarget = nil
                _ = try await chrome.session(for: initial)
                if url != "about:blank" { try await chrome.navigate(initial, to: url) }
                return initial
            }
            let created = try await chrome.newTab("about:blank", background: false)
            _ = try await chrome.session(for: created)
            if url != "about:blank" { try await chrome.navigate(created, to: url) }
            return created
        }
        if !s.launchedPages {
            let urls = s.profile.urls
            let first = try await openFirst(urls.first ?? "about:blank")
            for url in urls.dropFirst() {
                let bg = try await chrome.newTab("about:blank", background: true)
                _ = try await chrome.session(for: bg)
                try await chrome.navigate(bg, to: url)
            }
            s.launchedPages = true
            try await chrome.focus(first)
        } else if !pages.isEmpty {
            chrome.activate()
        } else {
            let fresh = try await chrome.newTab("about:blank", background: false)
            _ = try await chrome.session(for: fresh)
            chrome.activate()
        }
    }
}
