import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Core

struct Editor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: Dashboard
    let initial: Profile
    let isNew: Bool
    let onSaved: () -> Void
    @State private var p: Profile
    @State private var password = ""
    @State private var quickProxy = ""
    @State private var error = ""
    @State private var saving = false
    @State private var tab = 0
    init(model: Dashboard, initial: Profile, isNew: Bool, onSaved: @escaping () -> Void) {
        self.model = model; self.initial = initial; self.isNew = isNew; self.onSaved = onSaved
        _p = State(initialValue: initial)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isNew ? "Tạo profile" : "Sửa profile").font(.title.weight(.semibold))
            Picker("Cấu hình", selection: $tab) {
                Text("Profile").tag(0)
                Text("Proxy").tag(1)
                Text("Chống phát hiện").tag(2)
                Text("Trình duyệt").tag(3)
            }.pickerStyle(.segmented).labelsHidden()
            Form {
                if tab == 0 {
                    Section {
                        TextField("Tên profile", text: $p.name)
                        TextField("Email", text: $p.email, prompt: Text("ten@example.com"))
                        TextField("Nhóm", text: $p.group)
                        TextField("Thẻ phân loại", text: $p.tags, prompt: Text("YouTube, đang làm, ưu tiên"))
                            .help("Gắn nhiều nhãn để tìm và lọc profile trong màn hình quản lý.")
                        TextField("Ghi chú", text: $p.note, axis: .vertical).lineLimit(2...4)
                    } footer: {
                        Text("Thẻ dùng để tìm và lọc profile. Phân cách nhiều thẻ bằng dấu phẩy.")
                    }
                } else if tab == 1 {
                    Section {
                        Picker("Kết nối", selection: Binding(get: { p.proxy.scheme }, set: selectScheme)) {
                            Text("HTTP").tag(ProxyScheme.http)
                            Text("HTTPS").tag(ProxyScheme.https)
                            Text("OpenVPN").tag(ProxyScheme.openVPN)
                        }.pickerStyle(.segmented)
                        if p.proxy.scheme == .openVPN {
                            HStack {
                                Text(p.proxy.ovpnPath.isEmpty ? "Chưa chọn tệp" : URL(fileURLWithPath: p.proxy.ovpnPath).lastPathComponent)
                                    .lineLimit(1).help(p.proxy.ovpnPath)
                                Spacer()
                                Button("Chọn tệp .ovpn…") { pickVPNFile() }
                            }
                            HStack {
                                TextField("DNS qua VPN", text: $p.proxy.vpnDNS, prompt: Text("Tự động theo máy chủ VPN"))
                                Menu("Chọn DNS") {
                                    Button("Tự động theo VPN") { p.proxy.vpnDNS = "" }
                                    Button("Cloudflare (1.1.1.1, 1.0.0.1)") { p.proxy.vpnDNS = "1.1.1.1, 1.0.0.1" }
                                    Button("Google (8.8.8.8, 8.8.4.4)") { p.proxy.vpnDNS = "8.8.8.8, 8.8.4.4" }
                                }.fixedSize()
                            }
                            if p.proxy.vpnDNS.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Toggle("Dùng Google DNS khi VPN không cấp DNS", isOn: $p.proxy.useGoogleDNSFallback)
                            }
                        } else {
                            if !model.proxies.isEmpty {
                                Menu("Chọn từ thư viện proxy") {
                                    ForEach(model.proxies) { entry in
                                        Button(entry.config.endpointLabel + "  " + entry.config.username) {
                                            p.proxy = entry.config
                                            password = ""
                                            quickProxy = ""
                                            syncPinAfterProxyEdit()
                                        }
                                    }
                                }
                            }
                            HStack {
                                TextField("Dán nhanh", text: $quickProxy, prompt: Text("host:port:user:pass hoặc http://user:pass@host:port"))
                                    .onSubmit { applyQuickProxy() }
                                Button("Điền") { applyQuickProxy() }
                                    .disabled(quickProxy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                            TextField("Máy chủ", text: $p.proxy.host, prompt: Text("proxy.example.com"))
                            TextField("Cổng", value: $p.proxy.port, format: .number.grouping(.never))
                        }
                        TextField("Tên đăng nhập", text: $p.proxy.username,
                                  prompt: Text(p.proxy.scheme == .openVPN ? "Để trống nếu dùng chứng chỉ" : "Để trống nếu xác thực theo IP"))
                        if !p.proxy.username.isEmpty {
                            SecureField("Mật khẩu", text: $password,
                                        prompt: Text(p.proxy.hasSameEndpoint(as: initial.proxy) && !isNew
                                                     ? "Để trống để giữ mật khẩu hiện tại" : "Nhập mật khẩu"))
                            Toggle("Ghi nhớ trong macOS Keychain", isOn: $p.proxy.remember)
                        }
                        if let item = model.proxies.first(where: { $0.config.hasSameEndpoint(as: p.proxy) }) {
                            LabeledContent("Hạn trong thư viện", value: item.config.expiresAt?.formatted(date: .numeric, time: .omitted) ?? "Chưa đặt")
                        } else {
                            ExpiryField(date: $p.proxy.expiresAt)
                        }
                    } header: {
                        Text("Kết nối của profile")
                    } footer: {
                        if p.proxy.scheme == .openVPN {
                            Text("Để trống để ưu tiên DNS của VPN hoặc nhập tối đa 3 IP, cách nhau bằng dấu phẩy. Nhà cung cấp DNS được dùng sẽ nhận tên miền qua đường hầm VPN.")
                        } else if p.proxy.scheme == .http {
                            Text("Phổ biến nhất (http://). Các trang HTTPS vẫn được mã hóa TLS đầu-cuối; xác thực Basic gửi qua kết nối HTTP tới proxy.")
                        } else {
                            Text("Chỉ chọn HTTPS khi nhà cung cấp cấp proxy bọc TLS (https://).")
                        }
                    }
                    Section {
                        TextField("IP cố định", text: $p.pinnedIP, prompt: Text("Tự đo từ trình duyệt"))
                    } footer: { Text("Dùng kết nối có IP đầu ra ổn định. Điền IP do nhà cung cấp cấp hoặc để trống để xác nhận sau lần đo đầu tiên. Với proxy xoay IP, trang web có thể thấy địa chỉ khác lần đo gần nhất.") }
                } else if tab == 2 {
                    Section {
                        Picker("Nhân trình duyệt", selection: $p.fingerprint.browser) {
                            ForEach(BrowserKind.allCases, id: \.self) { kind in
                                Text(kind.title).tag(kind)
                            }
                        }
                        HStack {
                            TextField("Ứng dụng riêng", text: $p.fingerprint.customBrowserPath, prompt: Text("Mặc định tự dò trong /Applications"))
                            if !p.fingerprint.customBrowserPath.isEmpty {
                                Button("Xóa") { p.fingerprint.customBrowserPath = "" }
                            }
                            Button("Chọn .app…") { pickBrowserApp() }
                        }
                    } header: {
                        Text("Nhân trình duyệt")
                    } footer: {
                        if !p.fingerprint.customBrowserPath.isEmpty {
                            Text("Đang chỉ định trình duyệt riêng tại \(p.fingerprint.customBrowserPath).")
                        } else if model.antidetectAvailable, let name = model.antidetectName {
                            Text("Đã phát hiện \(name) trên máy. Chế độ Tự động sẽ dùng nhân Antidetect C++.")
                        } else {
                            Text("Chưa thấy Fingerprint Chromium trong /Applications (chế độ Tự động sẽ chạy Google Chrome chuẩn + đồng bộ môi trường theo IP). Cài Fingerprint Chromium để tách biệt thêm vân tay phần cứng C++.")
                        }
                    }

                    Section {
                        HStack {
                            Text("Mã vân tay (Seed)")
                            Spacer()
                            Text(String(p.fingerprint.seed)).monospacedDigit().foregroundStyle(.secondary)
                            Button("Tạo mã mới") { p.fingerprint.seed = FingerprintConfig.randomSeed() }
                        }
                        Picker("Hệ điều hành", selection: $p.fingerprint.platform) {
                            ForEach(PlatformKind.allCases, id: \.self) { item in
                                Text(item.title).tag(item)
                            }
                        }
                        Picker("Thương hiệu", selection: $p.fingerprint.brand) {
                            ForEach(FingerprintConfig.supportedBrands, id: \.self) { brand in
                                Text(brand).tag(brand)
                            }
                        }
                        Picker("Số nhân CPU", selection: $p.fingerprint.hardwareConcurrency) {
                            Text("Tự động theo Seed").tag(0)
                            ForEach(FingerprintConfig.coreChoices.filter { $0 > 0 }, id: \.self) { cores in
                                Text("\(cores) nhân").tag(cores)
                            }
                        }
                    } header: {
                        Text("Vân tay phần cứng (nhân Antidetect C++)")
                    } footer: {
                        Text("Mỗi profile có một Seed cố định tạo vân tay riêng cho Canvas, WebGL, Audio và Font. Hạn chế đổi Seed sau khi đã đăng nhập tài khoản.")
                    }

                    Section {
                        Toggle("Tự động khớp Múi giờ theo IP của proxy", isOn: $p.fingerprint.autoGeo)
                        if !p.fingerprint.autoGeo {
                            HStack {
                                TextField("Múi giờ", text: $p.fingerprint.manualTimezone, prompt: Text("America/New_York, Asia/Tokyo…"))
                                Menu("Chọn nhanh") {
                                    ForEach(GeoCatalog.commonTimezones, id: \.self) { tz in
                                        Button(tz) { p.fingerprint.manualTimezone = tz }
                                    }
                                }.fixedSize()
                            }
                        } else if !p.geo.timezone.isEmpty {
                            LabeledContent("Múi giờ đã đo") {
                                Text([p.geo.countryCode, p.geo.timezone].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Toggle("Tự động khớp Ngôn ngữ web theo quốc gia IP", isOn: $p.fingerprint.autoLanguage)
                        Toggle("Đồng bộ tọa độ Geolocation theo vị trí IP", isOn: $p.fingerprint.spoofGeolocation)
                    } header: {
                        Text("Đồng bộ môi trường theo IP (mọi nhân trình duyệt)")
                    }
                } else {
                    Section {
                        TextField(p.fingerprint.autoLanguage ? "Ngôn ngữ dự phòng" : "Ngôn ngữ web",
                                  text: $p.language, prompt: Text("vi, en-US…"))
                    } footer: {
                        if p.fingerprint.autoLanguage {
                            Text("Tự khớp ngôn ngữ theo IP đang bật trong tab Chống phát hiện. Ngôn ngữ dự phòng dùng khi chưa xác định được quốc gia IP.")
                        }
                    }
                    Section("Khi mở trình duyệt") {
                        TextField("Trang mở đầu", text: $p.pages, prompt: Text("Một URL trên mỗi dòng"), axis: .vertical).lineLimit(2...4)
                        folder("Tải xuống", path: $p.downloads, placeholder: "Thư mục riêng theo profile")
                    }
                    Section("Cửa sổ") {
                        HStack {
                            TextField("Rộng (px)", value: $p.width, format: .number.grouping(.never))
                            TextField("Cao (px)", value: $p.height, format: .number.grouping(.never))
                        }
                    }
                }
            }.formStyle(.grouped)
            if !error.isEmpty { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Spacer()
                Button("Hủy") { dismiss() }.keyboardShortcut(.cancelAction)
                if isNew {
                    Button("Lưu") { save(open: false) }
                    Button("Lưu và kiểm tra IP") { save(open: true) }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent).tint(accent)
                } else {
                    Button("Lưu") { save(open: false) }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent).tint(accent)
                }
            }.disabled(saving)
        }
        .padding(22).frame(width: 630, height: 575)
        .onChange(of: p.proxy.ovpnPath) { _, _ in syncPinAfterProxyEdit() }
        .onChange(of: p.proxy.host) { _, _ in syncPinAfterProxyEdit() }
        .onChange(of: p.proxy.port) { _, _ in syncPinAfterProxyEdit() }
        .onChange(of: p.proxy.username) { _, _ in syncPinAfterProxyEdit() }
    }
    private func selectScheme(_ scheme: ProxyScheme) {
        let old = p.proxy.scheme
        guard old != scheme else { return }
        p.proxy.scheme = scheme
        password = ""
        quickProxy = ""
        if old == .openVPN || scheme == .openVPN {
            p.proxy.username = ""
            p.proxy.remember = false
            if scheme != .openVPN && p.proxy.port == 0 { p.proxy.port = 8080 }
        }
        syncPinAfterProxyEdit()
    }
    private func syncPinAfterProxyEdit() {
        p.updatePin(afterEditing: initial)
    }
    private func applyQuickProxy() {
        do {
            let remember = p.proxy.remember
            let parsed = try ProxyConfig.parse(quickProxy)
            p.proxy = parsed.config
            p.proxy.remember = parsed.config.username.isEmpty ? false : remember
            password = parsed.password ?? ""
            quickProxy = ""
            error = ""
            syncPinAfterProxyEdit()
        } catch {
            self.error = error.localizedDescription
        }
    }
    private func pickVPNFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "ovpn") ?? .data]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            if p.proxy.ovpnPath != url.path { password = "" }
            p.proxy.ovpnPath = url.path
        }
    }
    private func pickBrowserApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            p.fingerprint.customBrowserPath = url.path
        }
    }
    private func folder(_ label: String, path: Binding<String>, placeholder: String) -> some View {
        HStack {
            TextField(label, text: path, prompt: Text(placeholder))
            Button("Chọn…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.allowsMultipleSelection = false
                if panel.runModal() == .OK, let url = panel.url { path.wrappedValue = url.path }
            }
        }
    }
    private func save(open: Bool) {
        saving = true
        Task {
            defer { saving = false }
            do {
                if p.proxy.scheme != .openVPN && !quickProxy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let remember = p.proxy.remember
                    let parsed = try ProxyConfig.parse(quickProxy)
                    if !p.proxy.hasSameEndpoint(as: parsed.config) { password = "" }
                    p.proxy = parsed.config
                    p.proxy.remember = parsed.config.username.isEmpty ? false : remember
                    if let supplied = parsed.password, !supplied.isEmpty { password = supplied }
                    quickProxy = ""
                    syncPinAfterProxyEdit()
                }
                try p.validate()
                try await model.save(p, password: password.isEmpty ? nil : password, openAfter: open, isNew: isNew)
                onSaved()
            } catch { self.error = error.localizedDescription }
        }
    }
}
