import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Core
import Darwin

#if !DASHBOARD_CHECKS
@main struct CenBrowserHubApp: App {
    @StateObject var model = Dashboard()
    init() {
        signal(SIGPIPE, SIG_IGN)
        NSApplication.shared.setActivationPolicy(.regular)
    }
    var body: some Scene {
        Window("Cen Browser Hub", id: "profiles") {
            Home(model: model)
                .frame(minWidth: 980, minHeight: 580)
                .task { await model.start() }
                .task {
                    await model.updates.check(background: true)
                    if model.updates.available { model.alert = model.updates.status }
                }
        }
        .defaultSize(width: 1200, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Tạo profile") { model.editor = Profile() }.keyboardShortcut("n")
                Divider()
                Button("Nhập danh sách profile…") { model.importFromDisk() }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                Button("Xuất sao lưu profile…") { model.exportToDisk() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(model.rows.isEmpty)
            }
        }
    }
}
#endif

@MainActor final class Dashboard: ObservableObject {
    let updates = Updates()
    @Published var rows: [Row] = []
    @Published var editor: Profile?
    @Published var alert: String?
    @Published var serviceError: String?
    @Published var outdatedWorker = false
    @Published var antidetectAvailable = false
    @Published var antidetectName: String?
    @Published var working = Set<UUID>()
    @Published var recovery: String?
    @Published var backups = [BackupInfo]()
    @Published var proxies = [ProxyEntry]()
    @Published var sheet: HubSheet?
    @Published var importing: ImportPlan?
    @Published var batchProgress: String?
    @Published var usages = [UUID: DiskUsage]()
    private var snapshot: UUID?
    private var lastSequence: UInt64 = 0
    private var workerID: UUID?
    private var operations = [UUID: UUID]()
    typealias Transport = @Sendable (Request, String) async throws -> Reply
    private let transport: Transport
    init(transport: @escaping Transport = { request, path in
        try await Task.detached(priority: .userInitiated) { try LocalIPC.call(request, socketPath: path) }.value
    }) { self.transport = transport }
    var starting = false
    private var pollingTask: Task<Void, Never>?
    private let outdatedWorkerMessage = "Tiến trình nền đang chạy bản cũ. Đóng các phiên đang mở rồi bấm Cập nhật tiến trình nền."

    func rpc(_ request: Request, socketPath: String = Paths.socket) async throws -> Reply {
        try await transport(request, socketPath)
    }

    private func ingest(_ reply: Reply) {
        if let id = reply.workerID, let sequence = reply.sequence {
            if workerID == id && sequence < lastSequence { return }
            workerID = id
            lastSequence = sequence
        }
        if reply.unchanged != true {
            if rows != reply.rows { rows = reply.rows }
            snapshot = reply.snapshot
        }
        if proxies != reply.proxies ?? [] { proxies = reply.proxies ?? [] }
        if backups != reply.backups ?? [] { backups = reply.backups ?? [] }
        if recovery != reply.recovery { recovery = reply.recovery }
        let avail = reply.antidetectAvailable ?? false
        if antidetectAvailable != avail { antidetectAvailable = avail }
        if antidetectName != reply.antidetectName { antidetectName = reply.antidetectName }
    }

    private func spawnWorker() async throws {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/CenBrowserHubWorker")
        let sibling = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("CenBrowserHubWorker")
        let url = FileManager.default.isExecutableFile(atPath: bundled.path) ? bundled : sibling
        guard let url else { throw Problem("Không tìm thấy CenBrowserHubWorker.") }
        let worker = Process()
        worker.executableURL = url
        worker.standardInput = FileHandle.nullDevice
        worker.standardOutput = FileHandle.nullDevice
        worker.standardError = FileHandle.nullDevice
        try worker.run()
        for _ in 0..<25 {
            try await Task.sleep(nanoseconds: 100_000_000)
            if (try? await rpc(Request(.list))) != nil { return }
        }
    }

    func start() async {
        guard !starting else { return }
        starting = true
        pollingTask?.cancel()

        do {
            if let existing = try? await rpc(Request(.list)) {
                let isCurrent = existing.supportsHTTPProxy == true && existing.workerVersion == currentWorkerVersion
                if !isCurrent && existing.rows.allSatisfy({ $0.phase == .stopped }) {
                    _ = try? await rpc(Request(.shutdown))
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    if (try? await rpc(Request(.list))) == nil {
                        try await spawnWorker()
                    }
                }
            } else {
                if Paths.socket != Paths.legacySocket,
                   let legacy = try? await rpc(Request(.list), socketPath: Paths.legacySocket),
                   legacy.rows.contains(where: { $0.phase != .stopped }) {
                    serviceError = "Phát hiện tiến trình nền bản 1.1 đang giữ phiên mở. Hãy đóng các phiên cũ hoặc thoát CenProxyWorker trong Activity Monitor rồi bấm Kết nối lại."
                    starting = false
                    return
                }
                try await spawnWorker()
            }
        } catch {
            serviceError = error.localizedDescription
            starting = false
            return
        }
        starting = false

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                do {
                    var poll = Request(.list)
                    poll.snapshot = snapshot
                    let reply = try await rpc(poll)
                    guard !Task.isCancelled else { return }
                    ingest(reply)
                    let isCurrent = reply.supportsHTTPProxy == true && reply.workerVersion == currentWorkerVersion
                    if outdatedWorker != !isCurrent { outdatedWorker = !isCurrent }
                    let nextError: String? = isCurrent ? nil : outdatedWorkerMessage
                    if serviceError != nextError { serviceError = nextError }
                } catch {
                    if serviceError != error.localizedDescription { serviceError = error.localizedDescription }
                    return
                }
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
            }
        }
        pollingTask = task
        await task.value
    }

    func restartWorker() async {
        do {
            let reply = try await rpc(Request(.shutdown))
            if let error = reply.error {
                alert = error
                return
            }
            pollingTask?.cancel()
            try? await Task.sleep(nanoseconds: 250_000_000)
            await start()
        } catch {
            alert = error.localizedDescription
        }
    }

    @discardableResult
    func perform(_ request: Request) async throws -> Reply {
        if outdatedWorker && request.action != .close { throw Problem(outdatedWorkerMessage) }
        if [.save, .importProfiles].contains(request.action) {
            var probe = Request(.list)
            probe.snapshot = snapshot
            let capabilities = try await rpc(probe)
            guard capabilities.supportsHTTPProxy == true, capabilities.workerVersion == currentWorkerVersion else {
                throw Problem(outdatedWorkerMessage)
            }
        }
        var req = request
        req.snapshot = snapshot
        let reply = try await rpc(req)
        ingest(reply)
        if let error = reply.error { throw Problem(error) }
        return reply
    }

    private func execute(_ request: Request) async -> String? {
        guard let id = request.id else { return "Thiếu mã profile." }
        // A close supersedes an in-flight open/check. Its completion owns the busy state.
        guard request.action == .close || operations[id] == nil else { return "Phiên đang xử lý." }
        let ticket = UUID()
        operations[id] = ticket
        working.insert(id)
        defer {
            if operations[id] == ticket { operations[id] = nil; working.remove(id) }
        }
        do {
            let reply = try await perform(request)
            if let usage = reply.usage { usages[id] = usage }
            if request.action == .delete { usages[id] = nil }
            return nil
        } catch { return operations[id] == ticket ? error.localizedDescription : nil }
    }

    func run(_ action: Action, id: UUID) {
        Task { if let error = await execute(Request(action, id: id)) { alert = error } }
    }

    func delete(id: UUID, removeData: Bool) {
        Task { if let error = await execute(Request(.delete, id: id, removeData: removeData)) { alert = error } }
    }

    func batch(_ action: Action, rows selected: [Row]) {
        guard batchProgress == nil, !selected.isEmpty else { return }
        batchProgress = "0 / \(selected.count)"
        Task {
            var errors = [String]()
            var done = 0
            for offset in stride(from: 0, to: selected.count, by: 3) {
                let slice = selected[offset..<min(offset + 3, selected.count)]
                await withTaskGroup(of: String?.self) { group in
                    for row in slice {
                        group.addTask { @MainActor in
                            if let message = await self.execute(Request(action, id: row.id)) { return "\(row.profile.name) — \(message)" }
                            return nil
                        }
                    }
                    for await failure in group {
                        if let failure { errors.append(failure) }
                        done += 1
                        batchProgress = "\(done) / \(selected.count)"
                    }
                }
            }
            batchProgress = nil
            alert = (["Hoàn tất \(done - errors.count)/\(done) profile."] + errors.prefix(10)).joined(separator: "\n")
        }
    }

    func save(_ p: Profile, password: String?, openAfter: Bool, isNew: Bool) async throws {
        var req = Request(.save, profile: p, password: password)
        req.isNew = isNew
        try await perform(req)
        editor = nil
        if openAfter { run(.check, id: p.id) }
    }

    func exportToDisk() {
        guard !rows.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "cen-browser-hub-profiles.json"
        panel.title = "Xuất sao lưu profile"
        panel.message = "Bao gồm email đã nhập, cấu hình và proxy. Không bao gồm mật khẩu, lịch sử kết nối hay dữ liệu trình duyệt."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let profiles = rows.map(\.profile)
        Task {
            do {
                try await Task.detached { try ProfileBackup(profiles: profiles).encoded().write(to: url, options: .atomic) }.value
            } catch { alert = "Không xuất được tệp sao lưu. \(error.localizedDescription)" }
        }
    }

    func importFromDisk() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = recovery == nil ? [.json, .commaSeparatedText] : [.json]
        panel.title = "Nhập danh sách profile"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let profiles = try await Task.detached {
                    let data = try Data(contentsOf: url, options: .mappedIfSafe)
                    guard data.count <= LocalIPC.maxMessage else { throw Problem("Tệp vượt 128 MiB. Hãy chia nhỏ tệp nhập.") }
                    return try url.pathExtension.lowercased() == "csv" ? ProfileCSV.decode(data) : ProfileBackup.decode(data)
                }.value
                guard !profiles.isEmpty else { throw Problem("Không có profile để nhập.") }
                importing = ImportPlan(profiles: profiles, existing: rows)
            } catch { alert = "Không đọc được tệp. \(error.localizedDescription)" }
        }
    }

    func confirmImport(_ plan: ImportPlan, keepDownloads: Bool) {
        Task {
            do {
                var req = Request(.importProfiles, profiles: plan.profiles)
                req.keepDownloads = keepDownloads
                let reply = try await perform(req)
                alert = "Đã nhập \(reply.importedCount ?? 0) profile. Chọn lại tệp .ovpn, trình duyệt riêng và nhập lại mật khẩu nếu cần."
            } catch { alert = error.localizedDescription }
        }
    }
}

struct ImportPlan: Identifiable {
    let id = UUID()
    let profiles: [Profile]
    let changes: String
    let customFolders: Int

    init(profiles: [Profile], existing: [Row]) {
        self.profiles = profiles
        customFolders = profiles.filter { !$0.downloads.isEmpty }.count
        var ids = Set(existing.map(\.id))
        var ips = Set(existing.flatMap { [$0.profile.pinnedIP, $0.activeIP] })
        var duplicates = 0, conflicts = 0
        for p in profiles {
            if !ids.insert(p.id).inserted { duplicates += 1 }
            if !p.pinnedIP.isEmpty, !ips.insert(canonicalIP(p.pinnedIP) ?? p.pinnedIP).inserted { conflicts += 1 }
        }
        changes = "\(duplicates) ID trùng sẽ được cấp ID và Seed mới. \(conflicts) IP trùng sẽ được bỏ ghim. \(customFolders) thư mục tải xuống riêng. Cần chọn lại tệp VPN và nhập mật khẩu nếu có."
    }
}

enum HubSheet: Identifiable {
    case proxies, history(UUID), backups, group([UUID]), updates
    var id: String { String(describing: self) }
}
