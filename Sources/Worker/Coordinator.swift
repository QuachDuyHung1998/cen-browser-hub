import Foundation
import Network
import Core

@MainActor private final class Session {
    var profile: Profile
    let relay: Relay
    var browser: ChromePipe?
    var probe: ChromePipe?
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
    var preflightEpoch: Int?
    init(_ profile: Profile, _ relay: Relay) { self.profile = profile; self.relay = relay }
}

@MainActor final class Coordinator {
    let storage: Storage
    private let rootDirectory: URL
    private var sessions = [UUID: Session]()
    private var endedMessages = [UUID: String]()
    private var candidates = [UUID: (ip: String, revision: UUID)]()
    private var restarting = [UUID: UUID]()
    private var cleaning = Set<UUID>()
    private var proxyHealth = [UUID: ProxyHealth]()
    private var automationServer: AutomationServer?
    private let workerID = UUID()
    private var sequence: UInt64 = 0
    private var lastRows = [Row]()
    private var snapshot = UUID()
    typealias Launcher = @MainActor (Profile, UInt16, URL?) throws -> (ChromePipe, ResolvedBrowser)
    typealias RelayFactory = (ProxyConfig, String?) -> Relay
    typealias DataCleaner = @MainActor (UUID) throws -> Void
    private let makeBrowser: Launcher
    private let makeRelay: RelayFactory
    private let cleanData: DataCleaner
    var onShutdown: (() -> Void)?

    init(storage: Storage, root: URL = Paths.root, makeBrowser: Launcher? = nil,
         makeRelay: @escaping RelayFactory = { Relay(config: $0, password: $1) },
         cleanData: DataCleaner? = nil) {
        self.storage = storage
        self.rootDirectory = root
        let globals = { [weak storage] in storage?.globalExtensions ?? [] }
        self.makeBrowser = makeBrowser ?? { profile, port, probeDirectory in
            let resolved = try ChromeLaunch.resolveBrowser(for: profile)
            let dir = try probeDirectory ?? ChromeLaunch.prepare(profile, root: root)
            let env = GeoCatalog.resolveEnvironment(for: profile)
            let ext = probeDirectory == nil ? globals() : []
            let args = ChromeLaunch.arguments(profile: profile, dir: dir, port: port,
                                              isAntidetect: resolved.isAntidetect,
                                              supportsDeviceMemory: resolved.supportsDeviceMemory,
                                              environment: env, globalExtensions: ext)
            let mode = probeDirectory == nil ? [] : ["--headless=new"]
            let pipe = try ChromePipe(binary: resolved.executablePath, arguments: mode + args, timezone: env.timezone)
            return (pipe, resolved)
        }
        self.makeRelay = makeRelay
        self.cleanData = cleanData ?? { id in try ChromeLaunch.removeData(for: id, root: root) }
        let server = AutomationServer(coordinator: self)
        self.automationServer = server
        if storage.automation.enabled {
            Task { @MainActor in await server.apply(storage.automation) }
        }
    }

    private var reserved: [UUID: String] {
        var map = [UUID: String]()
        for (id, s) in sessions where s.profile.ipMode != .rotating && !s.profile.pinnedIP.isEmpty {
            map[id] = s.profile.pinnedIP
        }
        return map
    }

    private func pending(_ p: Profile, _ s: Session) -> Bool {
        let a = s.profile
        let pinChanged = p.ipMode != .rotating && p.pinnedIP != a.pinnedIP
        return s.credentialChanged || !p.proxy.hasSameRoute(as: a.proxy) || p.fingerprint != a.fingerprint ||
            p.ipMode != a.ipMode || p.expectedCountry != a.expectedCountry || p.extensions != a.extensions ||
            pinChanged || p.pages != a.pages || p.downloads != a.downloads ||
            p.width != a.width || p.height != a.height || p.language != a.language
    }

    func rows() -> [Row] {
        storage.profiles.map { p in
            guard let s = sessions[p.id] else {
                let candidate = candidates[p.id]
                let awaiting = p.ipMode == .strict && candidate?.revision == p.revision
                let message = candidate != nil && !awaiting ? "Cấu hình vừa thay đổi. Hãy kiểm tra lại IP." : endedMessages[p.id] ?? ""
                return Row(p, awaiting ? .awaitingPin : .stopped, message, false,
                           awaiting ? candidate?.ip ?? "" : "", "", "")
            }
            let activeIP = s.profile.ipMode == .rotating ? s.measured : s.profile.pinnedIP
            return Row(p, s.phase, s.message, pending(p, s), s.measured, activeIP, s.engineName)
        }
    }

    func activeTargets(for id: UUID) async throws -> [[String: Any]] {
        guard let browser = sessions[id]?.browser else { return [] }
        return try await browser.targets()
    }

    func executeCDP(for id: UUID, method: String, params: [String: Any], session: String?) async throws -> [String: Any] {
        guard let s = sessions[id], s.phase == .ready, let browser = s.browser else {
            throw Problem("Profile chưa mở hoặc chưa ở trạng thái sẵn sàng.")
        }
        let blocked = ["Browser.close", "Storage.clearDataForOrigin"]
        guard !blocked.contains(method) else {
            throw Problem("Lệnh \(method) bị hạn chế qua Local API; hãy dùng endpoint /close chính thức.")
        }
        return try await browser.call(method, params, session: session, timeout: 15)
    }

    private func makeReply(importedCount: Int? = nil, error: String? = nil, known: UUID? = nil) -> Reply {
        let detected = ChromeLaunch.detectAntidetect()
        let current = rows()
        if current != lastRows { snapshot = UUID(); lastRows = current }
        var result = Reply(known == snapshot ? [] : current, importedCount: importedCount,
                           antidetectAvailable: detected != nil, antidetectName: detected?.displayName, error: error)
        sequence &+= 1
        result.sequence = sequence
        result.workerID = workerID
        result.unchanged = known == snapshot
        result.snapshot = snapshot
        result.proxies = storage.proxies
        result.trashed = storage.trashed
        result.proxyHealth = proxyHealth.isEmpty ? nil : proxyHealth
        result.globalExtensions = storage.globalExtensions
        result.automationStatus = automationServer?.status ?? AutomationStatus(config: storage.automation)
        result.recovery = storage.recovery
        result.backups = storage.backups
        return result
    }

    func handle(_ req: Request) async -> Reply {
        do {
            switch req.action {
            case .list:
                return makeReply(known: req.snapshot)
            case .save:
                guard let p = req.profile else { throw Problem("Thiếu cấu hình.") }
                try storage.save(p, newPassword: req.password, reserved: reserved, isNew: req.isNew)
                candidates[p.id] = nil
                endedMessages[p.id] = nil
                if req.password != nil, let s = sessions[p.id] {
                    s.credentialChanged = true
                    s.message = "Mật khẩu mới áp dụng khi mở lại phiên."
                }
            case .importProfiles:
                guard let list = req.profiles else { throw Problem("Thiếu danh sách profile cần nhập.") }
                let count = try storage.importProfiles(list, reserved: reserved, keepDownloads: req.keepDownloads == true)
                return makeReply(importedCount: count)
            case .restore:
                guard sessions.isEmpty, restarting.isEmpty, cleaning.isEmpty, let id = req.id else {
                    throw Problem("Đóng tất cả phiên trước khi khôi phục.")
                }
                try storage.restore(id)
                candidates.removeAll()
                endedMessages.removeAll()
            case .saveProxy, .removeProxy:
                guard let proxy = req.proxyEntry else { throw Problem("Thiếu proxy.") }
                try storage.manageProxy(proxy, password: req.password, remove: req.action == .removeProxy)
                if req.action == .removeProxy { proxyHealth[proxy.id] = nil }
            case .importProxies:
                guard let text = req.batchText else { throw Problem("Thiếu danh sách proxy cần nhập.") }
                let count = try storage.importProxies(text, defaultScheme: req.defaultScheme ?? .http, rememberInKeychain: true)
                return makeReply(importedCount: count)
            case .assignProxy:
                guard let proxy = req.proxyEntry, let ids = req.ids else { throw Problem("Thiếu proxy hoặc danh sách profile.") }
                try storage.assignProxy(entryID: proxy.id, profileIDs: ids)
                for id in ids { candidates[id] = nil; endedMessages[id] = nil }
            case .checkProxy:
                if let single = req.proxyEntry {
                    let profileMatch = storage.profiles.first { $0.id == single.id }
                    let pw = req.password
                        ?? storage.proxyPassword(for: single)
                        ?? storage.sharedLibraryPassword(for: single.config)
                        ?? (profileMatch.flatMap { try? storage.password($0) })
                    let health = await Relay.probeProxy(config: single.config, password: pw)
                    proxyHealth[single.id] = health
                    var res = makeReply(known: req.snapshot)
                    res.proxyHealth = proxyHealth
                    if !health.reachable, req.id == nil {
                        // Still return health dictionary without throwing so batch UI renders status badges cleanly.
                    }
                    return res
                } else {
                    var targets = storage.proxies
                    var passwords = [UUID: String?]()
                    for item in targets {
                        passwords[item.id] = storage.proxyPassword(for: item)
                    }
                    for p in storage.profiles where p.proxy.scheme != .openVPN {
                        guard !targets.contains(where: { $0.config.hasSameEndpoint(as: p.proxy) }) else { continue }
                        var adhoc = ProxyEntry(p.proxy)
                        adhoc.id = p.id
                        targets.append(adhoc)
                        passwords[p.id] = try? storage.password(p)
                    }
                    await withTaskGroup(of: (UUID, ProxyHealth).self) { group in
                        for item in targets.prefix(32) {
                            let pw = passwords[item.id] ?? nil
                            group.addTask {
                                let h = await Relay.probeProxy(config: item.config, password: pw)
                                return (item.id, h)
                            }
                        }
                        for await (id, h) in group {
                            proxyHealth[id] = h
                        }
                    }
                    var res = makeReply(known: req.snapshot)
                    res.proxyHealth = proxyHealth
                    return res
                }
            case .favorite, .clearHistory:
                guard let id = req.id else { throw Problem("Thiếu mã profile.") }
                if req.action == .favorite { try storage.update(id, editing: true) { $0.favorite.toggle() } }
                else { try storage.update(id) { $0.history.removeAll() } }
            case .setGroup:
                guard let ids = req.ids, let group = req.group else { throw Problem("Thiếu thông tin nhóm.") }
                try storage.setGroup(ids, group: group)
            case .setTags:
                guard let ids = req.ids, let tags = req.tags else { throw Problem("Thiếu thông tin thẻ.") }
                try storage.setTags(ids, tags: tags)
            case .diskUsage, .clearCache:
                guard let id = req.id, storage.profiles.contains(where: { $0.id == id }),
                      !cleaning.contains(id), restarting[id] == nil,
                      req.action != .clearCache || sessions[id] == nil else { throw Problem("Đóng phiên trước khi dọn cache.") }
                cleaning.insert(id)
                defer { cleaning.remove(id) }
                let rootDir = rootDirectory
                let clearFlag = req.action == .clearCache
                let usage = try await Task.detached(priority: .utility) {
                    try ChromeLaunch.diskUsage(for: id, clear: clearFlag, root: rootDir)
                }.value
                var result = makeReply(known: req.snapshot)
                result.usage = usage
                return result
            case .trash:
                let ids = req.ids ?? (req.id.map { [$0] } ?? [])
                guard !ids.isEmpty else { throw Problem("Thiếu mã profile cần chuyển vào thùng rác.") }
                for id in ids {
                    try await trashProfile(id)
                }
            case .restoreTrash:
                guard let id = req.id else { throw Problem("Thiếu mã profile cần khôi phục.") }
                try storage.restoreFromTrash(id: id, reserved: reserved)
            case .deleteTrash:
                guard let id = req.id, cleaning.insert(id).inserted else { throw Problem("Profile đang xử lý.") }
                defer { cleaning.remove(id) }
                if req.removeData ?? true { try cleanData(id) }
                try storage.deleteFromTrash(id: id)
            case .emptyTrash:
                let ids = storage.trashed.map(\.id)
                for id in ids {
                    guard cleaning.insert(id).inserted else { continue }
                    defer { cleaning.remove(id) }
                    try? cleanData(id)
                }
                _ = try storage.emptyTrash()
            case .scanOrphans:
                let known = Set((storage.profiles + storage.trashed).map(\.id))
                let rootDir = rootDirectory
                let found = await Task.detached(priority: .utility) {
                    ChromeLaunch.scanOrphans(knownIDs: known, root: rootDir)
                }.value
                var res = makeReply(known: req.snapshot)
                res.orphans = found
                return res
            case .cleanOrphan:
                guard let id = req.id,
                      !storage.profiles.contains(where: { $0.id == id }),
                      !storage.trashed.contains(where: { $0.id == id }),
                      cleaning.insert(id).inserted else {
                    throw Problem("Thư mục không hợp lệ hoặc đang gắn với một profile.")
                }
                defer { cleaning.remove(id) }
                try cleanData(id)
                let known = Set((storage.profiles + storage.trashed).map(\.id))
                var res = makeReply(known: req.snapshot)
                res.orphans = ChromeLaunch.scanOrphans(knownIDs: known, root: rootDirectory)
                return res
            case .recoverOrphan:
                guard let id = req.id else { throw Problem("Thiếu mã thư mục cần khôi phục.") }
                try storage.recoverOrphanProfile(id: id)
                let known = Set((storage.profiles + storage.trashed).map(\.id))
                var res = makeReply()
                res.orphans = ChromeLaunch.scanOrphans(knownIDs: known, root: rootDirectory)
                return res
            case .exportCookies, .importCookies, .clearCookies:
                guard let id = req.id, let p = storage.profiles.first(where: { $0.id == id }) else {
                    throw Problem("Profile không tồn tại.")
                }
                guard restarting[id] == nil, !cleaning.contains(id) else {
                    throw Problem("Profile đang xử lý. Vui lòng chờ.")
                }
                return try await handleCookies(req, profile: p)
            case .saveExtensions:
                guard let ext = req.globalExtensions else { throw Problem("Thiếu danh sách tiện ích mở rộng.") }
                try storage.saveGlobalExtensions(ext)
            case .exportEncrypted:
                guard let passphrase = req.password else { throw Problem("Nhập mật khẩu để mã hóa bản sao lưu.") }
                var sessionBundles: [UUID: [String: Data]]?
                if req.includeSessions == true {
                    guard sessions.isEmpty else {
                        throw Problem("Hãy đóng các phiên đang mở trước khi sao lưu kèm dữ liệu phiên đăng nhập.")
                    }
                    var map = [UUID: [String: Data]]()
                    for p in storage.profiles {
                        let files = ChromeLaunch.exportSessionFiles(for: p.id, root: rootDirectory)
                        if !files.isEmpty { map[p.id] = files }
                    }
                    sessionBundles = map
                }
                let archive = try storage.exportEncrypted(passphrase: passphrase, sessionFiles: sessionBundles)
                var res = makeReply(known: req.snapshot)
                res.encryptedData = archive
                return res
            case .importEncrypted:
                guard let archive = req.encryptedData, let passphrase = req.password else {
                    throw Problem("Thiếu tệp sao lưu mã hóa hoặc mật khẩu giải mã.")
                }
                let outcome = try storage.importEncrypted(archive, passphrase: passphrase, reserved: reserved,
                                                          keepDownloads: req.keepDownloads == true)
                for (id, files) in outcome.sessions {
                    try? ChromeLaunch.restoreSessionFiles(files, for: id, root: rootDirectory)
                }
                return makeReply(importedCount: outcome.count)
            case .arrangeWindows:
                await arrangeWindows(layout: req.windowLayout ?? .grid, screen: req.screenBounds ?? ScreenBounds(), filterIDs: req.ids)
            case .openDiagnostics:
                guard let id = req.id else { throw Problem("Thiếu mã profile.") }
                try await openDiagnostics(for: id)
            case .configureAutomation:
                guard let cfg = req.automation else { throw Problem("Thiếu cấu hình Local API.") }
                try storage.saveAutomation(cfg)
                await automationServer?.apply(storage.automation)
            case .delete:
                guard let id = req.id else { throw Problem("Thiếu mã profile.") }
                try await deleteProfile(id, removeData: req.removeData ?? true)
            case .shutdown:
                guard sessions.isEmpty, restarting.isEmpty, cleaning.isEmpty else {
                    throw Problem("Đang có phiên hoạt động. Hãy đóng các phiên trước khi khởi động lại tiến trình nền.")
                }
                automationServer?.stop()
                onShutdown?()
            case .close:
                guard let id = req.id, storage.profiles.contains(where: { $0.id == id }) else { throw Problem("Profile không tồn tại.") }
                restarting[id] = nil
                candidates[id] = nil
                endedMessages[id] = nil
                await close(id)
            case .restart:
                guard let id = req.id, restarting[id] == nil, !cleaning.contains(id) else { throw Problem("Phiên đang xử lý.") }
                let token = UUID()
                restarting[id] = token
                defer { if restarting[id] == token { restarting[id] = nil } }
                try await closeAndWait(id)
                guard restarting[id] == token, let p = storage.profiles.first(where: { $0.id == id }) else {
                    throw Problem("Đã hủy mở lại phiên.")
                }
                try await operate(.open, profile: p)
            case .open, .check, .pin, .retry:
                guard let id = req.id, let p = storage.profiles.first(where: { $0.id == id }) else { throw Problem("Profile không tồn tại.") }
                guard restarting[id] == nil, !cleaning.contains(id) else { throw Problem("Profile đang xử lý.") }
                try await operate(req.action, profile: p)
            }
            return makeReply()
        } catch { return makeReply(error: error.localizedDescription) }
    }

    private func handleCookies(_ req: Request, profile: Profile) async throws -> Reply {
        let id = profile.id
        if let active = sessions[id], let browser = active.browser {
            switch req.action {
            case .exportCookies:
                let list = try await browser.getCookies()
                let text = req.cookieFormat == .netscape ? CookieCodec.encodeNetscape(list) : try CookieCodec.encodeJSON(list)
                var res = makeReply(known: req.snapshot)
                res.cookieText = text
                res.cookieCount = list.count
                return res
            case .importCookies:
                let incoming = try CookieCodec.decode(req.cookieText ?? "")
                try await browser.setCookies(incoming)
                var res = makeReply(known: req.snapshot)
                res.cookieCount = incoming.count
                return res
            case .clearCookies:
                try await browser.clearCookies()
                var res = makeReply(known: req.snapshot)
                res.cookieCount = 0
                return res
            default: break
            }
        }
        guard sessions[id] == nil else {
            throw Problem("Phiên đang khởi động hoặc đang đóng. Hãy thử lại sau giây lát.")
        }
        cleaning.insert(id)
        defer { cleaning.remove(id) }
        switch req.action {
        case .exportCookies:
            let list = try await ChromeLaunch.offlineCookies(for: profile, root: rootDirectory) { pipe in
                try await pipe.getCookies()
            }
            let text = req.cookieFormat == .netscape ? CookieCodec.encodeNetscape(list) : try CookieCodec.encodeJSON(list)
            var res = makeReply(known: req.snapshot)
            res.cookieText = text
            res.cookieCount = list.count
            return res
        case .importCookies:
            let incoming = try CookieCodec.decode(req.cookieText ?? "")
            _ = try await ChromeLaunch.offlineCookies(for: profile, root: rootDirectory) { pipe in
                try await pipe.setCookies(incoming)
                return []
            }
            var res = makeReply(known: req.snapshot)
            res.cookieCount = incoming.count
            return res
        case .clearCookies:
            _ = try await ChromeLaunch.offlineCookies(for: profile, root: rootDirectory) { pipe in
                try await pipe.clearCookies()
                return []
            }
            var res = makeReply(known: req.snapshot)
            res.cookieCount = 0
            return res
        default:
            return makeReply(known: req.snapshot)
        }
    }

    private func arrangeWindows(layout: WindowLayout, screen: ScreenBounds, filterIDs: [UUID]?) async {
        let filterSet = filterIDs.map(Set.init)
        let ordered = storage.profiles.compactMap { p -> (Profile, ChromePipe)? in
            if let filterSet, !filterSet.contains(p.id) { return nil }
            guard let s = sessions[p.id], let b = s.browser, s.phase != .closing else { return nil }
            return (p, b)
        }
        guard !ordered.isEmpty else { return }
        let count = ordered.count

        switch layout {
        case .grid:
            let cols = Int(ceil(sqrt(Double(count))))
            let rowsCount = Int(ceil(Double(count) / Double(cols)))
            let cellW = max(380, screen.width / max(1, cols))
            let cellH = max(300, screen.height / max(1, rowsCount))
            for (idx, pair) in ordered.enumerated() {
                let col = idx % cols
                let row = idx / cols
                let x = screen.x + col * cellW
                let y = screen.y + row * cellH
                await pair.1.setWindowBounds(x: x, y: y, width: cellW, height: cellH, bringToFront: idx == ordered.count - 1)
                try? storage.update(pair.0.id) {
                    $0.x = x; $0.y = y; $0.width = cellW; $0.height = cellH
                }
            }
        case .cascade:
            let w = min(max(960, Int(Double(screen.width) * 0.72)), screen.width)
            let h = min(max(640, Int(Double(screen.height) * 0.78)), screen.height)
            for (idx, pair) in ordered.enumerated() {
                let step = idx % 10
                let x = min(screen.x + step * 36, max(screen.x, screen.x + screen.width - w))
                let y = min(screen.y + step * 30, max(screen.y, screen.y + screen.height - h))
                await pair.1.setWindowBounds(x: x, y: y, width: w, height: h, bringToFront: true)
                try? storage.update(pair.0.id) {
                    $0.x = x; $0.y = y; $0.width = w; $0.height = h
                }
            }
        }
    }

    private func openDiagnostics(for id: UUID) async throws {
        if sessions[id] == nil {
            guard let p = storage.profiles.first(where: { $0.id == id }) else { throw Problem("Profile không tồn tại.") }
            try await operate(.open, profile: p)
        }
        guard let s = sessions[id], let browser = s.browser else {
            throw Problem("Hãy mở profile và xác nhận IP trước khi xem trang chẩn đoán.")
        }
        let current = storage.profiles.first(where: { $0.id == id }) ?? s.profile
        let activeIP = s.measured.isEmpty ? current.pinnedIP : s.measured
        let html = DiagnosticsHTML.render(profile: current, activeIP: activeIP, engineName: s.engineName)
        try await browser.openDiagnosticsTab(html: html)
    }

    private func close(_ id: UUID) async {
        guard let s = sessions[id] else { return }
        if let browser = s.browser, s.phase == .ready, let bounds = await browser.windowBounds() {
            try? storage.update(id) {
                $0.x = bounds.x
                $0.y = bounds.y
                $0.width = bounds.width
                $0.height = bounds.height
            }
        }
        s.phase = .closing
        s.relay.stop()
        if let browser = s.browser { await browser.close() }
        else {
            if let probe = s.probe { await probe.close() }
            if sessions[id] === s { sessions[id] = nil }
        }
    }

    private func closeAndWait(_ id: UUID) async throws {
        if sessions[id] != nil {
            await close(id)
            for _ in 0..<80 where sessions[id] != nil {
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            guard sessions[id] == nil else {
                throw Problem("Phiên trình duyệt chưa đóng hoàn tất. Vui lòng thử lại sau giây lát.")
            }
        }
    }

    private func trashProfile(_ id: UUID) async throws {
        guard restarting[id] == nil, cleaning.insert(id).inserted else { throw Problem("Profile đang xử lý.") }
        defer { cleaning.remove(id) }
        try await closeAndWait(id)
        try storage.trash(id: id)
        candidates[id] = nil
        endedMessages[id] = nil
    }

    private func deleteProfile(_ id: UUID, removeData: Bool) async throws {
        guard restarting[id] == nil, cleaning.insert(id).inserted else { throw Problem("Profile đang xử lý.") }
        defer { cleaning.remove(id) }
        try await closeAndWait(id)
        guard storage.profiles.contains(where: { $0.id == id }) || storage.trashed.contains(where: { $0.id == id }) else {
            throw Problem("Profile không tồn tại.")
        }
        if removeData {
            try cleanData(id)
        }
        try storage.delete(id: id)
        candidates[id] = nil
        endedMessages[id] = nil
    }

    private func measureBeforeLaunch(_ s: Session, port: UInt16) async throws {
        // Chromium sends the first navigation request before a new target receives CDP settings.
        // Measure through the locked relay using a disposable profile, then write native preferences.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("CenBrowserHub-Probe-\(UUID())")
        try Paths.privateDirectory(dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        let (probe, _) = try makeBrowser(s.profile, port, dir)
        s.probe = probe
        defer { s.probe = nil }
        let epoch = s.relay.generation
        let preferred = s.profile.ipMode == .rotating ? "" : s.profile.pinnedIP
        let result: Result<ProbeResult, Error>
        do { result = .success(try await probe.measureProbe(relay: s.relay, preferredIP: preferred)) }
        catch { result = .failure(error) }
        await probe.close()
        while !probe.exited { try await Task.sleep(nanoseconds: 50_000_000) }
        guard sessions[s.profile.id] === s, s.phase != .closing, s.relay.generation == epoch else {
            throw Problem(s.message.isEmpty ? "Phiên hoặc đường truyền vừa thay đổi." : s.message)
        }
        let autoPinNow = s.profile.ipMode == .autoPin && s.profile.pinnedIP.isEmpty && s.wanted != .check
        try accept(result.get(), for: s, expected: s.profile.pinnedIP, pin: autoPinNow)
        s.preflightEpoch = epoch
    }

    private func launch(_ s: Session) async throws {
        let port = try await s.relay.start()
        guard sessions[s.profile.id] === s, s.phase != .closing else { throw Problem("Phiên đã đóng.") }
        let hasPinnedCountry = s.profile.ipMode != .rotating && !s.profile.pinnedIP.isEmpty &&
            s.profile.geo.sourceIP == s.profile.pinnedIP && !s.profile.geo.countryCode.isEmpty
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
            let candidate = candidates[profile.id]
            guard action != .pin || candidate?.revision == profile.revision else { throw Problem("Hãy kiểm tra lại IP.") }
            let relay = makeRelay(profile.proxy, try storage.password(profile))
            s = Session(profile, relay)
            candidates[profile.id] = nil
            if action == .pin, let candidate {
                s.phase = .awaitingPin
                s.candidate = candidate.ip
            }
            sessions[profile.id] = s
            endedMessages[profile.id] = nil
            relay.onRecheck = { [weak self, weak s] in
                guard let self, let s, s.phase == .ready, !s.checkingReplacement else { return }
                s.checkingReplacement = true
                s.phase = .checking
                Task { @MainActor in await self.verifyReplacement(s) }
            }
            relay.onFault = { [weak self, weak s] reason in
                guard let s, s.phase != .closing else { return }
                self?.logFailure(s, reason)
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
            if fresh && action == .check {
                let port = try await s.relay.start()
                guard sessions[profile.id] === s, s.phase != .closing else { throw Problem("Đã hủy kiểm tra.") }
                try await measureBeforeLaunch(s, port: port)
                guard let current = storage.profiles.first(where: { $0.id == profile.id }),
                      !pending(current, s) else { throw Problem("Cấu hình đã thay đổi. Hãy kiểm tra lại.") }
                s.relay.stop()
                sessions[profile.id] = nil
                if current.ipMode == .rotating {
                    let loc = current.geo.countryCode.isEmpty ? "" : " (\(current.geo.countryCode))"
                    endedMessages[profile.id] = "Proxy xoay hoạt động tốt · IP hiện tại \(s.measured)\(loc)."
                } else if current.pinnedIP.isEmpty {
                    if current.ipMode == .autoPin {
                        endedMessages[profile.id] = "Đo được \(s.measured). Khi bấm Mở, ứng dụng sẽ tự động ghim IP này."
                    } else {
                        candidates[profile.id] = (s.measured, current.revision)
                        endedMessages[profile.id] = "Đo được \(s.measured). Chọn Lưu và mở để xác nhận sau khi đo lại."
                    }
                } else {
                    endedMessages[profile.id] = "IP \(s.measured) khớp với IP đã ghim."
                }
                return
            }
            if fresh { try await launch(s) }
            guard let chrome = s.browser else { throw Problem("Trình duyệt chưa sẵn sàng.") }

            let alreadyVerifiedInThisEpoch = fresh && !pinning && s.preflightEpoch == epoch && !s.measured.isEmpty &&
                (s.profile.ipMode == .rotating || (s.profile.ipMode == .autoPin && !s.profile.pinnedIP.isEmpty) || s.profile.pinnedIP.isEmpty)
            s.preflightEpoch = nil

            if !alreadyVerifiedInThisEpoch && (pinning || !fresh || s.measured.isEmpty || !s.profile.pinnedIP.isEmpty || s.profile.ipMode != .strict) {
                let preferred = s.profile.ipMode == .rotating ? "" : s.profile.pinnedIP
                let probe = try await chrome.measureProbe(relay: s.relay, preferredIP: preferred)
                guard sessions[profile.id] === s, s.phase != .closing, s.relay.generation == epoch else {
                    throw Problem(s.message.isEmpty ? "Đường truyền vừa thay đổi. Hãy thử lại." : s.message)
                }
                let shouldAutoPin = !pinning && s.profile.ipMode == .autoPin && s.profile.pinnedIP.isEmpty && s.wanted != .check
                let expected = pinning ? expectedCandidate : s.profile.pinnedIP
                try accept(probe, for: s, expected: expected, pin: pinning || shouldAutoPin)
            }
            try await applyVerifiedEnvironment(s, chrome)
            guard sessions[profile.id] === s, s.phase != .closing, s.relay.generation == epoch else {
                throw Problem(s.message.isEmpty ? "Phiên hoặc đường truyền vừa thay đổi." : s.message)
            }
            if s.profile.ipMode == .strict && s.profile.pinnedIP.isEmpty {
                s.candidate = s.measured
                s.phase = .awaitingPin
                let location = [s.profile.geo.countryCode, s.profile.geo.timezone].filter { !$0.isEmpty }.joined(separator: " · ")
                let detail = location.isEmpty ? "" : " (\(location))"
                s.message = "IP của profile là \(s.measured)\(detail). Chọn Lưu và mở để dùng IP này."
                return
            }
            s.relay.allow()
            s.phase = .ready
            if s.wanted != .check {
                try await present(s, chrome)
                if sessions[profile.id] === s, s.phase == .ready {
                    do { try storage.update(profile.id) { $0.lastOpenedAt = Date() } }
                    catch { s.message = "Không lưu được thời gian mở gần nhất. \(error.localizedDescription)" }
                }
            }
        } catch {
            if sessions[profile.id] === s && s.phase != .closing {
                if s.phase != .blocked { s.message = error.localizedDescription }
                logFailure(s, s.message)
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

    private func logFailure(_ s: Session, _ reason: String) {
        let id = s.profile.id
        if let recent = storage.profiles.first(where: { $0.id == id })?.history.first,
           recent.message == reason, recent.date.timeIntervalSinceNow > -1 { return }
        let exp = s.profile.ipMode == .rotating ? s.profile.expectedCountry : s.profile.pinnedIP
        try? storage.update(id) { $0.log(ConnectionEvent(expected: exp, measured: "", message: reason, failed: true)) }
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
                                              pin: pin, geo: probe.geo, reserved: reserved,
                                              googleFallback: s.relay.vpn?.usingGoogleDNSFallback == true)
            if pin && s.profile.ipMode != .rotating {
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
        if env.acceptLanguage != s.launchLanguage {
            if s.profile.ipMode == .rotating && s.profile.expectedCountry.isEmpty {
                // In unlocked rotating mode, keep session running with the new timezone/coords while warning about language change.
                try await browser.applyEnvironment(env)
                return
            }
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
            let preferred = s.profile.ipMode == .rotating ? "" : s.profile.pinnedIP
            let probe = try await browser.measureProbe(relay: s.relay, preferredIP: preferred)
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
            logFailure(s, s.message)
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
