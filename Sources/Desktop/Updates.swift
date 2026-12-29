import SwiftUI
import Core
#if canImport(Sparkle)
import Sparkle
#endif

@MainActor final class Updates: ObservableObject {
    static let releases = URL(string: "https://github.com/QuachDuyHung1998/cen-browser-hub/releases")!
    static let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.5.2"
    @Published var status = ""
    @Published var busy = false
    @Published var available = false
    @Published var automatic = UserDefaults.standard.bool(forKey: "automaticUpdates") {
        didSet {
            UserDefaults.standard.set(automatic, forKey: "automaticUpdates")
            #if canImport(Sparkle)
            controller.updater.automaticallyChecksForUpdates = automatic
            controller.updater.automaticallyDownloadsUpdates = automatic
            #endif
        }
    }
    #if canImport(Sparkle)
    private let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    #endif

    func check(background: Bool) async {
        guard !busy, !background || automatic else { return }
        #if canImport(Sparkle)
        if !background { controller.checkForUpdates(nil) }
        #else
        // Local ad-hoc builds have no release signing identity. Only check metadata.
        struct Release: Decodable { let tag_name: String }
        busy = true
        defer { busy = false }
        do {
            let url = URL(string: "https://api.github.com/repos/QuachDuyHung1998/cen-browser-hub/releases/latest")!
            let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 12))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw Problem("Không tìm thấy bản phát hành công khai trên GitHub hoặc kho mã cần quyền truy cập.")
            }
            let tag = try JSONDecoder().decode(Release.self, from: data).tag_name
            let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            guard version.range(of: #"^\d+(\.\d+){1,3}$"#, options: .regularExpression) != nil else { throw Problem("Phiên bản phát hành không hợp lệ.") }
            available = version.compare(Self.current, options: .numeric) == .orderedDescending
            status = available ? "Đã có bản \(version) trên GitHub." : "Bạn đang dùng phiên bản mới nhất."
        } catch { status = error.localizedDescription }
        #endif
    }
}

struct UpdatePane: View {
    @ObservedObject var updates: Updates
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Cen Browser Hub \(Updates.current)").font(.headline)
            #if canImport(Sparkle)
            Toggle("Tự kiểm tra và tải bản cập nhật đã ký", isOn: $updates.automatic)
            #else
            Toggle("Kiểm tra bản mới khi mở ứng dụng", isOn: $updates.automatic)
            Text("Bản build cục bộ chỉ kiểm tra phiên bản trên GitHub. Tự động cài đặt cần bản phát hành có cấu hình ký cập nhật.")
                .font(.callout).foregroundStyle(.secondary)
            #endif
            HStack {
                Button("Kiểm tra ngay") { Task { await updates.check(background: false) } }.disabled(updates.busy)
                if updates.busy { ProgressView().controlSize(.small) }
                Link("Xem bản phát hành", destination: Updates.releases)
            }
            if !updates.status.isEmpty { Text(updates.status) }
        }
    }
}
