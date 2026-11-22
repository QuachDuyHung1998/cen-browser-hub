import SwiftUI
import AppKit
import Core
import Darwin

@main struct CenProxyApp: App {
    @StateObject var model = Dashboard()
    init() {
        signal(SIGPIPE, SIG_IGN)
        NSApplication.shared.setActivationPolicy(.regular)
    }
    var body: some Scene {
        Window("Cen Proxy", id: "profiles") {
            Home(model: model)
                .frame(minWidth: 960, minHeight: 570)
                .task { await model.start() }
        }
        .defaultSize(width: 1180, height: 740)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Tạo profile") { model.editor = Profile() }.keyboardShortcut("n")
            }
        }
    }
}

@MainActor final class Dashboard: ObservableObject {
    @Published var rows: [Row] = []
    @Published var editor: Profile?
    @Published var alert: String?
    @Published var serviceError: String?
    @Published var working = Set<UUID>()
    var starting = false
    private let oldWorkerMessage = "Tiến trình nền đang dùng bản chỉ hỗ trợ HTTPS. Đóng các phiên trong Cen Proxy, thoát CenProxyWorker trong Activity Monitor rồi chọn Kết nối lại. Mật khẩu chỉ giữ trong bộ nhớ sẽ cần nhập lại."

    func rpc(_ request: Request) async throws -> Reply {
        try await Task.detached(priority: .userInitiated) { try LocalIPC.call(request) }.value
    }
    func start() async {
        guard !starting else { return }
        starting = true
        defer { starting = false }
        if (try? await rpc(Request(.list))) == nil {
            let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/CenProxyWorker")
            let sibling = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("CenProxyWorker")
            let url = FileManager.default.isExecutableFile(atPath: bundled.path) ? bundled : sibling
            do {
                guard let url else { throw Problem("Không tìm thấy CenProxyWorker.") }
                let worker = Process()
                worker.executableURL = url
                worker.standardInput = FileHandle.nullDevice
                worker.standardOutput = FileHandle.nullDevice
                worker.standardError = FileHandle.nullDevice
                try worker.run()
                for _ in 0..<25 {
                    try await Task.sleep(nanoseconds: 100_000_000)
                    if (try? await rpc(Request(.list))) != nil { break }
                }
            } catch { serviceError = error.localizedDescription; return }
        }
        while !Task.isCancelled {
            do {
                let reply = try await rpc(Request(.list))
                rows = reply.rows
                serviceError = reply.supportsHTTPProxy == true ? nil : oldWorkerMessage
            } catch { serviceError = error.localizedDescription; return }
            do { try await Task.sleep(nanoseconds: 800_000_000) } catch { return }
        }
    }
    func run(_ action: Action, id: UUID) {
        guard working.insert(id).inserted else { return }
        Task {
            defer { working.remove(id) }
            do {
                let reply = try await rpc(Request(action, id: id))
                rows = reply.rows
                if let error = reply.error, !rows.contains(where: { $0.id == id && $0.message == error }) { alert = error }
            } catch { alert = error.localizedDescription }
        }
    }
    func save(_ p: Profile, password: String?, openAfter: Bool) async throws {
        if p.proxy.scheme == .http {
            let capabilities = try await rpc(Request(.list))
            guard capabilities.supportsHTTPProxy == true else { throw Problem(oldWorkerMessage) }
        }
        let result = try await rpc(Request(.save, profile: p, password: password))
        if let error = result.error { throw Problem(error) }
        rows = result.rows
        editor = nil
        if openAfter { run(.open, id: p.id) }
    }
}
