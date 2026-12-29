import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Core

struct Editor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: Dashboard
    let initial: Profile
    let isNew: Bool
    let isRunning: Bool
    let onSaved: () -> Void
    @State private var p: Profile
    @State private var password = ""
    @State private var quickProxy = ""
    @State private var error = ""
    @State private var saving = false
    @State private var testingProxy = false
    @State private var proxyTestResult: ProxyHealth?
    @State private var tab = 0

    private static let popularCountries = ["VN", "US", "GB", "JP", "KR", "SG", "DE", "FR", "CA", "AU", "TH", "TW"]
    private static let windowPresets: [(String, Int, Int)] = [
        ("MacBook 13\" (1280 × 800)", 1280, 800),
        ("HD Laptop (1366 × 768)", 1366, 768),
        ("MacBook 14\" (1440 × 900)", 1440, 900),
        ("HD+ (1600 × 900)", 1600, 900),
        ("Full HD (1920 × 1080)", 1920, 1080)
    ]

    init(model: Dashboard, initial: Profile, isNew: Bool, isRunning: Bool = false, onSaved: @escaping () -> Void) {
        self.model = model
        self.initial = initial
        self.isNew = isNew
        self.isRunning = isRunning
        self.onSaved = onSaved
        _p = State(initialValue: initial)
    }

    private var matchedLibraryProxy: ProxyEntry? {
        model.proxies.first { $0.config.hasSameEndpoint(as: p.proxy) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(isNew ? "Tạo profile mới" : "Chỉnh sửa profile")
                        .font(.title2.weight(.bold))
                    Text(verbatim: isNew ? "Cấu hình danh tính, proxy/VPN và lớp chống phát hiện độc lập"
                                         : "\(initial.name) · Seed #\(p.fingerprint.seed)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if isRunning {
                    Label("Phiên đang mở", systemImage: "bolt.circle.fill")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Color.green.opacity(0.14), in: Capsule())
                        .foregroundStyle(.green)
                }
            }

            HStack(spacing: 6) {
                tabButton(0, "Hồ sơ", "person.text.rectangle")
                tabButton(1, "Proxy & IP", "network")
                tabButton(2, "Chống phát hiện", "shield.lefthalf.filled")
                tabButton(3, "Trình duyệt & Tiện ích", "macwindow.badge.plus")
            }
            .padding(4)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))

            Form {
                if tab == 0 {
                    basicTab
                } else if tab == 1 {
                    proxyTab
                } else if tab == 2 {
                    antidetectTab
                } else {
                    browserTab
                }
            }
            .formStyle(.grouped)

            if !error.isEmpty {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            HStack(spacing: 10) {
                Button("Hủy") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Lưu") { save(followUp: nil) }
                if !isRunning {
                    Button("Lưu & Kiểm tra IP") { save(followUp: .check) }
                }
                Button(isRunning ? "Lưu & Mở lại" : "Lưu & Mở") {
                    save(followUp: isRunning ? .restart : .open)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .tint(accent)
            }
            .disabled(saving)
        }
        .padding(22)
        .frame(width: 685, height: 635)
        .onChange(of: p.proxy.ovpnPath) { _, _ in syncPinAfterProxyEdit(); proxyTestResult = nil }
        .onChange(of: p.proxy.host) { _, _ in syncPinAfterProxyEdit(); proxyTestResult = nil }
        .onChange(of: p.proxy.port) { _, _ in syncPinAfterProxyEdit(); proxyTestResult = nil }
        .onChange(of: p.proxy.username) { _, _ in
            if isNew && !p.proxy.username.isEmpty { p.proxy.remember = true }
            syncPinAfterProxyEdit()
            proxyTestResult = nil
        }
    }

    private func tabButton(_ index: Int, _ title: String, _ icon: String) -> some View {
        let active = tab == index
        return Button { tab = index } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                Text(title).fontWeight(active ? .semibold : .regular)
            }
            .font(.callout)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(active ? Color(nsColor: .controlBackgroundColor) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .foregroundStyle(active ? accent : .primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var basicTab: some View {
        Section("Định danh & Phân loại") {
            TextField("Tên profile", text: $p.name, prompt: Text("Ví dụ: Kênh YouTube US 01"))
            TextField("Email liên kết", text: $p.email, prompt: Text("ten@example.com"))
            HStack {
                TextField("Nhóm (Thư mục)", text: $p.group, prompt: Text("Ví dụ: Studio, TikTok, Khách hàng"))
                let existingGroups = Set(model.rows.map(\.profile.group)).filter { !$0.isEmpty }.sorted()
                if !existingGroups.isEmpty {
                    Menu("Chọn nhóm") {
                        Button("Không thuộc nhóm") { p.group = "" }
                        Divider()
                        ForEach(existingGroups, id: \.self) { g in
                            Button(g) { p.group = g }
                        }
                    }.fixedSize()
                }
            }
            TextField("Thẻ phân loại", text: $p.tags, prompt: Text("YouTube, US, ưu tiên"))
            TextField("Ghi chú", text: $p.note, prompt: Text("Ghi chú tài khoản, người phụ trách, lưu ý vận hành…"), axis: .vertical)
                .lineLimit(3...5)
        }
    }

    @ViewBuilder private var proxyTab: some View {
        Section {
            Picker("Giao thức", selection: Binding(get: { p.proxy.scheme }, set: selectScheme)) {
                Text("HTTP").tag(ProxyScheme.http)
                Text("HTTPS").tag(ProxyScheme.https)
                Text("SOCKS5").tag(ProxyScheme.socks5)
                Text("OpenVPN").tag(ProxyScheme.openVPN)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if p.proxy.scheme == .openVPN {
                HStack {
                    Label(p.proxy.ovpnPath.isEmpty ? "Chưa chọn tệp .ovpn" : URL(fileURLWithPath: p.proxy.ovpnPath).lastPathComponent,
                          systemImage: "doc.badge.gearshape")
                        .lineLimit(1)
                        .foregroundStyle(p.proxy.ovpnPath.isEmpty ? .secondary : .primary)
                        .help(p.proxy.ovpnPath)
                    Spacer()
                    Button("Chọn tệp .ovpn…") { pickVPNFile() }
                }
                HStack {
                    TextField("DNS qua VPN", text: $p.proxy.vpnDNS, prompt: Text("Tự động theo máy chủ VPN"))
                    Menu("Chọn DNS") {
                        Button("Tự động theo VPN") { p.proxy.vpnDNS = "" }
                        Button("Cloudflare (1.1.1.1, 1.0.0.1)") { p.proxy.vpnDNS = "1.1.1.1, 1.0.0.1" }
                        Button("Google (8.8.8.8, 8.8.4.4)") { p.proxy.vpnDNS = "8.8.8.8, 8.8.4.4" }
                        Button("Quad9 (9.9.9.9, 149.112.112.112)") { p.proxy.vpnDNS = "9.9.9.9, 149.112.112.112" }
                    }.fixedSize()
                }
                if p.proxy.vpnDNS.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Toggle("Dùng Google DNS dự phòng khi VPN không cấp DNS", isOn: $p.proxy.useGoogleDNSFallback)
                }
            } else {
                if !model.proxies.isEmpty {
                    Menu("Chọn từ Thư viện Proxy (\(String(model.proxies.count)))") {
                        ForEach(model.proxies) { entry in
                            let keyMark = entry.hasSavedPassword ? " · Đã lưu mật khẩu" : ""
                            Button("\(entry.config.endpointLabel)  \(entry.config.username)\(keyMark)") {
                                let keepRemember = p.proxy.remember
                                p.proxy = entry.config
                                p.proxy.remember = entry.config.username.isEmpty ? false : (keepRemember || isNew)
                                password = ""
                                quickProxy = ""
                                proxyTestResult = nil
                                syncPinAfterProxyEdit()
                            }
                        }
                    }
                }
                HStack(spacing: 6) {
                    TextField("Dán nhanh", text: $quickProxy, prompt: Text("host:port:user:pass hoặc socks5://user:pass@host:port"))
                        .onSubmit { applyQuickProxy() }
                    Button("Dán") {
                        if let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !clip.isEmpty {
                            quickProxy = clip
                            applyQuickProxy()
                        }
                    }.help("Dán trực tiếp từ bộ nhớ tạm và tự tách trường")
                    Button("Điền") { applyQuickProxy() }
                        .disabled(quickProxy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                HStack {
                    TextField("Máy chủ", text: $p.proxy.host, prompt: Text("proxy.example.com hoặc IP"))
                    TextField("Cổng", value: $p.proxy.port, format: .number.grouping(.never))
                        .frame(width: 110)
                }
            }

            TextField("Tên đăng nhập", text: $p.proxy.username,
                      prompt: Text(p.proxy.scheme == .openVPN ? "Để trống nếu xác thực bằng chứng chỉ" : "Để trống nếu proxy xác thực theo IP"))
            if !p.proxy.username.isEmpty {
                let hasLibraryPw = matchedLibraryProxy?.hasSavedPassword == true
                let keepExisting = p.proxy.hasSameEndpoint(as: initial.proxy) && !isNew
                SecureField("Mật khẩu", text: $password,
                            prompt: Text(keepExisting ? "Để trống để giữ mật khẩu hiện tại"
                                                      : (hasLibraryPw ? "Để trống để dùng mật khẩu đã lưu trong Thư viện Proxy" : "Nhập mật khẩu")))
                Toggle("Ghi nhớ mật khẩu trong macOS Keychain", isOn: $p.proxy.remember)
            }

            if let item = matchedLibraryProxy {
                LabeledContent("Hạn dùng (theo Thư viện)", value: item.config.expiresAt?.formatted(date: .numeric, time: .omitted) ?? "Chưa đặt")
            } else {
                ExpiryField(date: $p.proxy.expiresAt)
            }

            if p.proxy.scheme != .openVPN {
                HStack {
                    Button {
                        testCurrentProxy()
                    } label: {
                        HStack(spacing: 6) {
                            if testingProxy { ProgressView().controlSize(.small) }
                            else { Image(systemName: "bolt.horizontal.circle") }
                            Text(testingProxy ? "Đang đo thử…" : "Kiểm tra thử Proxy")
                        }
                    }
                    .disabled(testingProxy || (p.proxy.host.trimmingCharacters(in: .whitespaces).isEmpty && quickProxy.trimmingCharacters(in: .whitespaces).isEmpty))

                    if let res = proxyTestResult {
                        if res.reachable {
                            let flag = countryFlag(res.countryCode)
                            Text(verbatim: "Hoạt động · \(res.latencyMs) ms · \(flag) \(res.countryCode) · \(res.ip)")
                                .font(.caption.monospacedDigit().weight(.medium))
                                .foregroundStyle(accent)
                        } else {
                            Text(res.error ?? "Không kết nối được")
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .lineLimit(1)
                        }
                    }
                }
            }
        } header: {
            Text("Đường truyền Proxy / VPN")
        } footer: {
            switch p.proxy.scheme {
            case .http:
                Text("HTTP Proxy tiêu chuẩn (http://). Lưu lượng HTTPS vẫn mã hóa TLS đầu-cuối tới trang đích.")
            case .https:
                Text("Chỉ chọn HTTPS khi nhà cung cấp cấp cổng Proxy bọc TLS (https://).")
            case .socks5:
                Text("SOCKS5 hỗ trợ chuyển tiếp TCP và phân giải tên miền từ xa qua máy chủ SOCKS5 (chống rò rỉ DNS cục bộ).")
            case .openVPN:
                Text("Chạy đường hầm OpenVPN cô lập riêng cho profile này qua OvpnLane (không cần quyền root, không đổi mạng toàn máy).")
            }
        }

        Section {
            Picker("Chế độ xác minh IP", selection: $p.ipMode) {
                ForEach(IPVerificationMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            if p.ipMode == .rotating {
                HStack {
                    TextField("Khóa mã quốc gia (tùy chọn)", text: $p.expectedCountry, prompt: Text("Để trống hoặc nhập US, VN, JP…"))
                    Menu("Chọn nhanh") {
                        Button("Không khóa quốc gia") { p.expectedCountry = "" }
                        Divider()
                        ForEach(Self.popularCountries, id: \.self) { code in
                            Button("\(countryFlag(code)) \(code)") { p.expectedCountry = code }
                        }
                    }.fixedSize()
                }
            } else {
                TextField("IP cố định", text: $p.pinnedIP, prompt: Text(p.ipMode == .autoPin ? "Để trống để tự ghim ở lần mở đầu tiên" : "Tự đo và xác nhận từ trình duyệt"))
            }
        } header: {
            Text("Chính sách địa chỉ IP")
        } footer: {
            switch p.ipMode {
            case .strict:
                Text("Đảm bảo mỗi profile dùng một IP cố định duy nhất và dừng xác nhận trước lần mở đầu tiên.")
            case .autoPin:
                Text("Tự động lưu ghim IP ngay ở lần mở đầu tiên nếu IP chưa trùng với profile khác, rồi mở thẳng trang web.")
            case .rotating:
                Text("Dành cho Proxy dân cư / Mobile xoay IP liên tục. Không khóa phiên khi IP đổi; nếu đặt Mã quốc gia, ứng dụng sẽ chặn ngay khi IP xoay lạc sang nước khác.")
            }
        }
    }

    @ViewBuilder private var antidetectTab: some View {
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
            Text("Nhân thực thi trình duyệt")
        } footer: {
            if !p.fingerprint.customBrowserPath.isEmpty {
                Text("Đang chỉ định trình duyệt riêng tại \(p.fingerprint.customBrowserPath).")
            } else if model.antidetectAvailable, let name = model.antidetectName {
                Text("Đã phát hiện \(name). Chế độ Tự động sẽ kích hoạt lớp tách biệt vân tay phần cứng C++.")
            } else {
                Text("Đang dùng Google Chrome chuẩn (đồng bộ Múi giờ, Ngôn ngữ & Geolocation theo IP). Cài thêm Fingerprint Chromium vào /Applications để tách biệt vân tay C++.")
            }
        }

        Section {
            HStack {
                Text("Mã vân tay (Seed)")
                Spacer()
                Text(String(p.fingerprint.seed)).font(.body.monospacedDigit()).foregroundStyle(.secondary)
                Button("Sao chép") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(String(p.fingerprint.seed), forType: .string)
                }
                Button("Đổi Seed mới") { p.fingerprint.seed = FingerprintConfig.randomSeed() }
            }
            Picker("Hệ điều hành giả lập", selection: $p.fingerprint.platform) {
                ForEach(PlatformKind.allCases, id: \.self) { item in
                    Text(item.title).tag(item)
                }
            }
            Picker("Thương hiệu trình duyệt", selection: $p.fingerprint.brand) {
                ForEach(FingerprintConfig.supportedBrands, id: \.self) { brand in
                    Text(brand).tag(brand)
                }
            }
            Picker("Số nhân CPU", selection: $p.fingerprint.hardwareConcurrency) {
                Text("Tự động theo Seed").tag(0)
                ForEach(FingerprintConfig.coreChoices.filter { $0 > 0 }, id: \.self) { cores in
                    Text(verbatim: "\(cores) nhân").tag(cores)
                }
            }
            Picker("Bộ nhớ RAM", selection: $p.fingerprint.deviceMemory) {
                Text("Mặc định theo nhân trình duyệt").tag(0)
                ForEach(FingerprintConfig.memoryChoices.filter { $0 > 0 }, id: \.self) { mem in
                    Text(verbatim: "\(mem) GB").tag(mem)
                }
            }
            Picker("Chế độ WebRTC", selection: $p.fingerprint.webrtcPolicy) {
                ForEach(WebRTCPolicy.allCases, id: \.self) { policy in
                    Text(policy.title).tag(policy)
                }
            }
        } header: {
            Text("Vân tay phần cứng & WebRTC")
        } footer: {
            Text("Seed cố định tạo vân tay riêng biệt cho Canvas, WebGL, AudioContext, ClientRects và Font. Không nên đổi Seed sau khi đã đăng nhập tài khoản quan trọng.")
        }

        Section("Đồng bộ môi trường theo vị trí IP") {
            Toggle("Tự động khớp Múi giờ theo IP của proxy", isOn: $p.fingerprint.autoGeo)
            if !p.fingerprint.autoGeo {
                HStack {
                    TextField("Múi giờ thủ công", text: $p.fingerprint.manualTimezone, prompt: Text("America/New_York, Asia/Tokyo…"))
                    Menu("Chọn nhanh") {
                        ForEach(GeoCatalog.commonTimezones, id: \.self) { tz in
                            Button(tz) { p.fingerprint.manualTimezone = tz }
                        }
                    }.fixedSize()
                }
            } else if !p.geo.timezone.isEmpty {
                LabeledContent("Múi giờ đã ghi nhận") {
                    Text([countryFlag(p.geo.countryCode), p.geo.countryCode, p.geo.timezone].filter { !$0.isEmpty }.joined(separator: " "))
                        .foregroundStyle(.secondary)
                }
            }
            Toggle("Tự động khớp Ngôn ngữ web theo quốc gia IP", isOn: $p.fingerprint.autoLanguage)
            Toggle("Đồng bộ tọa độ Geolocation theo vị trí IP", isOn: $p.fingerprint.spoofGeolocation)
        }
    }

    @ViewBuilder private var browserTab: some View {
        Section {
            TextField(p.fingerprint.autoLanguage ? "Ngôn ngữ dự phòng" : "Ngôn ngữ web",
                      text: $p.language, prompt: Text("vi, en-US, ja-JP…"))
            TextField("Trang mở đầu", text: $p.pages, prompt: Text("Mỗi dòng một URL (https://www.youtube.com/…)"), axis: .vertical)
                .lineLimit(2...4)
            folder("Thư mục tải xuống", path: $p.downloads, placeholder: "Mặc định tách riêng theo từng profile")
        } header: {
            Text("Khởi động & Ngôn ngữ")
        }

        Section("Kích thước & Vị trí cửa sổ") {
            HStack {
                TextField("Rộng (px)", value: $p.width, format: .number.grouping(.never))
                TextField("Cao (px)", value: $p.height, format: .number.grouping(.never))
                Menu("Kích thước chuẩn") {
                    ForEach(Self.windowPresets, id: \.0) { preset in
                        Button(preset.0) { p.width = preset.1; p.height = preset.2 }
                    }
                }.fixedSize()
            }
            HStack {
                TextField("Tọa độ X", value: $p.x, format: .number.grouping(.never))
                TextField("Tọa độ Y", value: $p.y, format: .number.grouping(.never))
                Button("Xếp lệch tự động") {
                    let pos = Profile.cascadePosition(index: Int.random(in: 0..<10))
                    p.x = pos.x; p.y = pos.y
                }
            }
        }

        Section {
            let activeGlobals = model.globalExtensions.filter(\.enabled)
            if !activeGlobals.isEmpty {
                LabeledContent("Tiện ích dùng chung đang bật") {
                    Text(activeGlobals.map(\.name).joined(separator: ", "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if p.extensions.isEmpty {
                Text("Chưa gắn tiện ích mở rộng riêng cho profile này.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(p.extensions, id: \.self) { extPath in
                    let info = ExtensionEntry.inspect(at: extPath)
                    HStack {
                        Image(systemName: info.valid ? "puzzlepiece.extension.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(info.valid ? accent : .orange)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(info.name + (info.version.isEmpty ? "" : " v\(info.version)")).fontWeight(.medium)
                            Text(extPath).font(.caption2).foregroundStyle(.secondary).truncationMode(.middle).lineLimit(1)
                        }
                        Spacer()
                        Button("Gỡ") { p.extensions.removeAll { $0 == extPath } }
                            .controlSize(.small)
                    }
                }
            }
            Button("Thêm thư mục Tiện ích mở rộng (Unpacked)…") { pickExtensionFolder() }
        } header: {
            Text("Tiện ích mở rộng (Chrome Extensions)")
        } footer: {
            Text("Chọn thư mục tiện ích đã giải nén có chứa tệp manifest.json.")
        }
    }

    private func selectScheme(_ scheme: ProxyScheme) {
        let old = p.proxy.scheme
        guard old != scheme else { return }
        p.proxy.scheme = scheme
        password = ""
        quickProxy = ""
        proxyTestResult = nil
        if old == .openVPN || scheme == .openVPN {
            p.proxy.username = ""
            p.proxy.remember = scheme != .openVPN && isNew
            if scheme != .openVPN && p.proxy.port == 0 { p.proxy.port = scheme == .socks5 ? 1080 : 8080 }
        }
        syncPinAfterProxyEdit()
    }

    private func syncPinAfterProxyEdit() {
        p.updatePin(afterEditing: initial)
    }

    private func applyQuickProxy() {
        do {
            let remember = p.proxy.remember || isNew
            let parsed = try ProxyConfig.parse(quickProxy)
            p.proxy = parsed.config
            p.proxy.remember = parsed.config.username.isEmpty ? false : remember
            password = parsed.password ?? ""
            quickProxy = ""
            error = ""
            proxyTestResult = nil
            syncPinAfterProxyEdit()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func testCurrentProxy() {
        error = ""
        proxyTestResult = nil
        if !quickProxy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            applyQuickProxy()
            if !error.isEmpty { return }
        }
        testingProxy = true
        let cfg = p.proxy
        let pw = password.isEmpty ? nil : password
        Task {
            defer { testingProxy = false }
            do {
                var probeProfile = Profile()
                probeProfile.name = "Probe"
                probeProfile.proxy = cfg
                probeProfile.proxy.remember = false
                try probeProfile.validate()
                var entry = ProxyEntry(probeProfile.proxy)
                entry.id = p.id
                var req = Request(.checkProxy, id: p.id)
                req.proxyEntry = entry
                req.password = pw
                let reply = try await model.perform(req)
                proxyTestResult = reply.proxyHealth?[entry.id]
            } catch {
                self.error = error.localizedDescription
            }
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

    private func pickExtensionFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Thêm tiện ích"
        if panel.runModal() == .OK {
            for url in panel.urls {
                let checked = ExtensionEntry.inspect(at: url.path)
                if !checked.valid {
                    error = "Thư mục “\(url.lastPathComponent)” không có manifest.json hợp lệ."
                } else if !p.extensions.contains(checked.path) {
                    p.extensions.append(checked.path)
                    error = ""
                }
            }
        }
    }

    private func folder(_ label: String, path: Binding<String>, placeholder: String) -> some View {
        HStack {
            TextField(label, text: path, prompt: Text(placeholder))
            if !path.wrappedValue.isEmpty {
                Button("Mặc định") { path.wrappedValue = "" }.controlSize(.small)
            }
            Button("Chọn…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.allowsMultipleSelection = false
                if panel.runModal() == .OK, let url = panel.url { path.wrappedValue = url.path }
            }
        }
    }

    private func save(followUp: Action?) {
        saving = true
        Task {
            defer { saving = false }
            do {
                if p.proxy.scheme != .openVPN && !quickProxy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let remember = p.proxy.remember || isNew
                    let parsed = try ProxyConfig.parse(quickProxy)
                    if !p.proxy.hasSameEndpoint(as: parsed.config) { password = "" }
                    p.proxy = parsed.config
                    p.proxy.remember = parsed.config.username.isEmpty ? false : remember
                    if let supplied = parsed.password, !supplied.isEmpty { password = supplied }
                    quickProxy = ""
                    syncPinAfterProxyEdit()
                }
                try p.validate()
                try await model.save(p, password: password.isEmpty ? nil : password, followUp: followUp, isNew: isNew)
                onSaved()
            } catch { self.error = error.localizedDescription }
        }
    }
}
