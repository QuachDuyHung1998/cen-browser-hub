import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Core
import Darwin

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

@MainActor final class Dashboard: ObservableObject {
    @Published var rows: [Row] = []
    @Published var editor: Profile?
    @Published var alert: String?
    @Published var serviceError: String?
    @Published var outdatedWorker = false
    @Published var antidetectAvailable = false
    @Published var antidetectName: String?
    @Published var working = Set<UUID>()
    var starting = false
    private var pollingTask: Task<Void, Never>?
    private let outdatedWorkerMessage = "Tiến trình nền đang chạy bản cũ. Đóng các phiên đang mở rồi bấm Cập nhật tiến trình nền."

    func rpc(_ request: Request, socketPath: String = Paths.socket) async throws -> Reply {
        try await Task.detached(priority: .userInitiated) { try LocalIPC.call(request, socketPath: socketPath) }.value
    }

    private func ingest(_ reply: Reply) {
        if rows != reply.rows { rows = reply.rows }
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
                    let reply = try await rpc(Request(.list))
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

    func run(_ action: Action, id: UUID) {
        guard working.insert(id).inserted else { return }
        Task {
            defer { working.remove(id) }
            do {
                let reply = try await rpc(Request(action, id: id))
                ingest(reply)
                if let error = reply.error, !rows.contains(where: { $0.id == id && $0.message == error }) { alert = error }
            } catch { alert = error.localizedDescription }
        }
    }

    func delete(id: UUID, removeData: Bool) {
        guard working.insert(id).inserted else { return }
        Task {
            defer { working.remove(id) }
            do {
                let reply = try await rpc(Request(.delete, id: id, removeData: removeData))
                ingest(reply)
                if let error = reply.error { alert = error }
            } catch { alert = error.localizedDescription }
        }
    }

    private func requireCurrentWorker() async throws {
        let capabilities = try await rpc(Request(.list))
        guard capabilities.supportsHTTPProxy == true, capabilities.workerVersion == currentWorkerVersion else {
            throw Problem(outdatedWorkerMessage)
        }
    }

    func save(_ p: Profile, password: String?, openAfter: Bool) async throws {
        try await requireCurrentWorker()
        let result = try await rpc(Request(.save, profile: p, password: password))
        if let error = result.error { throw Problem(error) }
        ingest(result)
        editor = nil
        if openAfter { run(.open, id: p.id) }
    }

    func exportToDisk() {
        guard !rows.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "cen-browser-hub-profiles.json"
        panel.title = "Xuất sao lưu profile"
        panel.message = "Tệp sao lưu chứa cài đặt profile, vân tay và proxy (không bao gồm mật khẩu)."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try ProfileBackup(profiles: rows.map(\.profile)).encoded()
            try data.write(to: url, options: .atomic)
        } catch {
            alert = "Không xuất được tệp sao lưu: \(error.localizedDescription)"
        }
    }

    func importFromDisk() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.title = "Nhập danh sách profile"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let data = try Data(contentsOf: url)
                let incoming = try ProfileBackup.decode(data)
                try await requireCurrentWorker()
                let reply = try await rpc(Request(.importProfiles, profiles: incoming))
                if let error = reply.error { throw Problem(error) }
                ingest(reply)
                let count = reply.importedCount ?? incoming.count
                alert = "Đã nhập \(count) profile. Trong phần Sửa profile, hãy chọn lại tệp .ovpn, trình duyệt riêng và nhập lại mật khẩu nếu cần."
            } catch {
                alert = "Không nhập được tệp cấu hình: \(error.localizedDescription)"
            }
        }
    }
}
