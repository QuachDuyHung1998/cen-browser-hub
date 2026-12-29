import SwiftUI
import Core
#if canImport(Sparkle)
import Sparkle
#endif

@MainActor final class Updates: ObservableObject {
    static let releases = URL(string: "https://github.com/QuachDuyHung1998/cen-browser-hub/releases")!
    static let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.6.0"
    @Published var status = ""
    @Published var busy = false
    @Published var available = false
    @Published var automatic: Bool {
        didSet {
            UserDefaults.standard.set(automatic, forKey: "automaticUpdates")
            #if canImport(Sparkle)
            controller.updater.automaticallyChecksForUpdates = automatic
            controller.updater.automaticallyDownloadsUpdates = automatic
            #endif
        }
    }
    #if canImport(Sparkle)
    private let controller: SPUStandardUpdaterController
    #endif

    init() {
        let stored = UserDefaults.standard.object(forKey: "automaticUpdates") as? Bool
        #if canImport(Sparkle)
        let ctrl = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        self.controller = ctrl
        let initial = stored ?? ctrl.updater.automaticallyChecksForUpdates
        self.automatic = initial
        ctrl.updater.automaticallyChecksForUpdates = initial
        ctrl.updater.automaticallyDownloadsUpdates = initial
        #else
        self.automatic = stored ?? false
        #endif
    }

    func check(background: Bool) async {
        guard !busy, !background || automatic else { return }
        #if canImport(Sparkle)
        if background {
            controller.updater.checkForUpdatesInBackground()
        } else {
            controller.checkForUpdates(nil)
        }
        #else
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
            status = available ? "Đã có bản \(version) trên GitHub." : "Bạn đang dùng phiên bản mới nhất (\(Self.current))."
        } catch { status = error.localizedDescription }
        #endif
    }
}

struct UpdatePane: View {
    @ObservedObject var updates: Updates
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(Color(red: 0.04, green: 0.52, blue: 0.47))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cen Browser Hub \(Updates.current)").font(.headline)
                    Text("Quản lý profile trình duyệt Antidetect, Proxy & OpenVPN cho macOS")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            #if canImport(Sparkle)
            Toggle("Tự động kiểm tra và tải bản cập nhật đã ký (Sparkle)", isOn: $updates.automatic)
            #else
            Toggle("Tự động kiểm tra phiên bản mới khi khởi động ứng dụng", isOn: $updates.automatic)
            Text("Bản dựng cục bộ chỉ đối chiếu phiên bản công khai trên GitHub Releases. Để tự động tải và cài đặt, hãy dùng bản phân phối có cấu hình khóa ký Sparkle.")
                .font(.callout).foregroundStyle(.secondary)
            #endif
            HStack(spacing: 12) {
                Button("Kiểm tra ngay") { Task { await updates.check(background: false) } }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 0.04, green: 0.52, blue: 0.47))
                    .disabled(updates.busy)
                if updates.busy { ProgressView().controlSize(.small) }
                Link("Mở trang GitHub Releases", destination: Updates.releases)
            }
            if !updates.status.isEmpty {
                Label(updates.status, systemImage: updates.available ? "sparkles" : "checkmark.seal")
                    .foregroundStyle(updates.available ? .orange : .secondary)
                    .padding(.top, 4)
            }
        }
    }
}
