import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Core

struct ExpiryField: View {
    @Binding var date: Date?
    var body: some View {
        HStack {
            Toggle("Theo dõi ngày hết hạn", isOn: Binding(get: { date != nil }, set: { date = $0 ? Date().addingTimeInterval(30 * 86400) : nil }))
            if date != nil {
                DatePicker("Hết hạn", selection: Binding(get: { date ?? Date() }, set: { date = $0 }), displayedComponents: .date)
                    .labelsHidden()
            }
        }
    }
}

struct ManagementSheet: View {
    @ObservedObject var model: Dashboard
    let page: HubSheet
    @Environment(\.dismiss) private var dismiss

    // Group & Tags state
    @State private var group = ""
    @State private var tagsInput = ""

    // Proxy library state
    @State private var proxyBatchMode = false
    @State private var proxyBatchText = ""
    @State private var proxyDefaultScheme: ProxyScheme = .http
    @State private var endpoint = ""
    @State private var username = ""
    @State private var proxyPassword = ""
    @State private var proxyNote = ""
    @State private var expiry: Date?
    @State private var editing: UUID?
    @State private var proxySearch = ""
    @State private var selectedAssignProxyID: UUID?

    // Cookies state
    @State private var cookieFormat: CookieExportFormat = .json
    @State private var cookieEditorText = ""
    @State private var cookieLoadedCount = 0
    @State private var cookieNotice = ""

    // Backup & Orphans state
    @State private var backupTab = 0
    @State private var backupPassphrase = ""
    @State private var includeSessionData = true
    @State private var keepEncryptedDownloads = false
    @State private var backupNotice = ""

    // Automation state
    @State private var autoEnabled = false
    @State private var autoPort = 45678
    @State private var autoToken = ""
    @State private var autoInitialized = false

    // Shared status
    @State private var error = ""
    @State private var busy = false
    @State private var confirmation: Request?
    @State private var confirmText = ""

    private var title: String {
        switch page {
        case .proxies: return "Thư viện Proxy"
        case .assignProxy(let ids): return "Gán Proxy cho \(ids.count) profile"
        case .cookies: return "Quản lý Cookie trình duyệt"
        case .extensions: return "Tiện ích mở rộng dùng chung"
        case .automation: return "Tự động hóa (Local REST & CDP API)"
        case .backups: return "Sao lưu, Mã hóa & Dọn dữ liệu"
        case .history: return "Lịch sử kết nối"
        case .group: return "Đổi nhóm Profile"
        case .tags: return "Gắn thẻ phân loại"
        case .updates: return "Cập nhật ứng dụng"
        }
    }

    private var sheetWidth: CGFloat {
        switch page {
        case .proxies, .cookies, .backups, .automation: return 720
        default: return 620
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(title).font(.title2.weight(.bold))
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Đóng") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            switch page {
            case .proxies: proxyLibrary
            case .assignProxy(let ids): assignProxyView(ids)
            case .cookies(let id): cookiesView(id)
            case .extensions: extensionsView
            case .automation: automationView
            case .backups: backupsCenter
            case .history(let id): history(id)
            case .group(let ids): groupForm(ids)
            case .tags(let ids): tagsForm(ids)
            case .updates: UpdatePane(updates: model.updates)
            }
            if !error.isEmpty {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.red).textSelection(.enabled)
            }
        }
        .padding(22)
        .frame(width: sheetWidth)
        .disabled(busy)
        .confirmationDialog(confirmText, isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
                            titleVisibility: .visible, presenting: confirmation) { req in
            Button("Xác nhận", role: .destructive) { send(req, close: req.action == .restore) }
            Button("Hủy", role: .cancel) {}
        }
    }

    private func send(_ request: Request, close: Bool = false, onSuccess: ((Reply) -> Void)? = nil) {
        busy = true
        error = ""
        Task {
            defer { busy = false }
            do {
                let reply = try await model.perform(request)
                if request.action == .saveProxy || request.action == .removeProxy { resetProxy() }
                onSuccess?(reply)
                if close { dismiss() }
            } catch { self.error = error.localizedDescription }
        }
    }

    // MARK: - Group & Tags
    private func groupForm(_ ids: [UUID]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Chọn hoặc nhập tên nhóm cho \(ids.count) profile đã chọn (để trống nếu muốn bỏ phân nhóm).")
                .foregroundStyle(.secondary)
            HStack {
                TextField("Tên nhóm", text: $group, prompt: Text("Ví dụ: YouTube US, TikTok Shop…"))
                let existing = Set(model.rows.map(\.profile.group)).filter { !$0.isEmpty }.sorted()
                if !existing.isEmpty {
                    Menu("Nhóm có sẵn") {
                        ForEach(existing, id: \.self) { value in
                            Button(value) { group = value }
                        }
                    }.fixedSize()
                }
                Button("Áp dụng") {
                    var request = Request(.setGroup)
                    request.ids = ids
                    request.group = group
                    send(request, close: true)
                }.buttonStyle(.borderedProminent).tint(accent)
            }
        }
    }

    private func tagsForm(_ ids: [UUID]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Nhập danh sách thẻ cho \(ids.count) profile (phân cách bằng dấu phẩy, để trống để xóa thẻ).")
                .foregroundStyle(.secondary)
            HStack {
                TextField("Thẻ phân loại", text: $tagsInput, prompt: Text("ưu tiên, nuôi kênh, US"))
                let existing = Set(model.rows.flatMap(\.profile.tagList)).sorted()
                if !existing.isEmpty {
                    Menu("Thêm thẻ sẵn có") {
                        ForEach(existing, id: \.self) { t in
                            Button(t) {
                                let current = tagsInput.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                                if !current.contains(t) {
                                    tagsInput = (current + [t]).joined(separator: ", ")
                                }
                            }
                        }
                    }.fixedSize()
                }
                Button("Lưu thẻ") {
                    var req = Request(.setTags)
                    req.ids = ids
                    req.tags = tagsInput
                    send(req, close: true)
                }.buttonStyle(.borderedProminent).tint(accent)
            }
        }
    }

    // MARK: - Assign Proxy
    private func assignProxyView(_ ids: [UUID]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Chọn một máy chủ từ Thư viện Proxy để áp dụng cho \(ids.count) profile. Nếu proxy đã lưu mật khẩu trong thư viện, mật khẩu sẽ tự động được gán kèm.")
                .font(.callout).foregroundStyle(.secondary)
            List(model.proxies, selection: $selectedAssignProxyID) { item in
                HStack {
                    Text(item.config.scheme.title)
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(schemeColor(item.config.scheme).opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(schemeColor(item.config.scheme))
                    Text(verbatim: "\(item.config.host):\(item.config.port)").font(.body.monospacedDigit())
                    if !item.config.username.isEmpty {
                        Text(verbatim: "· \(item.config.username)").foregroundStyle(.secondary)
                    }
                    if item.hasSavedPassword {
                        Image(systemName: "key.fill").font(.caption).foregroundStyle(accent)
                            .help("Đã có mật khẩu lưu trong Keychain")
                    }
                    Spacer()
                    if let h = model.proxyHealth[item.id], h.reachable {
                        Text(verbatim: "\(countryFlag(h.countryCode)) \(h.ip) · \(h.latencyMs)ms")
                            .font(.caption.monospacedDigit()).foregroundStyle(accent)
                    }
                }
                .tag(item.id)
            }
            .frame(height: 240)

            HStack {
                Spacer()
                Button("Áp dụng Proxy đã chọn") {
                    guard let chosenID = selectedAssignProxyID,
                          let entry = model.proxies.first(where: { $0.id == chosenID }) else { return }
                    var req = Request(.assignProxy)
                    req.proxyEntry = entry
                    req.ids = ids
                    send(req, close: true)
                }
                .buttonStyle(.borderedProminent).tint(accent)
                .disabled(selectedAssignProxyID == nil)
            }
        }
    }

    // MARK: - History
    @ViewBuilder private func history(_ id: UUID) -> some View {
        if let p = model.rows.first(where: { $0.id == id })?.profile {
            HStack {
                Text(p.name).font(.headline)
                Spacer()
                Button("Xóa lịch sử…") {
                    confirmText = "Xóa lịch sử kết nối của \(p.name)?"
                    confirmation = Request(.clearHistory, id: id)
                }.disabled(p.history.isEmpty)
            }
            List(p.history) { item in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: item.failed ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(item.failed ? Color.orange : accent)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.message).textSelection(.enabled)
                        Text("Mục tiêu \(item.expected.isEmpty ? "—" : item.expected)  ·  Đo được \(item.measured.isEmpty ? "—" : item.measured)")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(item.date.formatted(date: .numeric, time: .standard)).font(.caption.monospacedDigit())
                }.padding(.vertical, 3)
            }
            .frame(height: 340)
            .overlay { if p.history.isEmpty { Text("Chưa có sự kiện đo IP nào.").foregroundStyle(.secondary) } }
            Text("Lưu tối đa 40 sự kiện gần nhất trên máy này.").font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: - Proxy Library
    private func resetProxy() {
        endpoint = ""; username = ""; proxyPassword = ""; proxyNote = ""; expiry = nil; editing = nil
    }

    private func populate(_ entry: ProxyEntry) {
        let c = entry.config
        editing = entry.id
        endpoint = "\(c.scheme.rawValue)://\(c.host.contains(":") ? "[\(c.host)]" : c.host):\(c.port)"
        username = c.username
        proxyPassword = ""
        proxyNote = entry.note
        expiry = c.expiresAt
        proxyBatchMode = false
    }

    private func saveSingleProxy() {
        do {
            let parsed = try ProxyConfig.parse(endpoint)
            var entry = ProxyEntry(parsed.config, note: proxyNote)
            if let editing { entry.id = editing }
            if !username.trimmingCharacters(in: .whitespaces).isEmpty {
                entry.config.username = username.trimmingCharacters(in: .whitespaces)
            }
            entry.config.remember = true
            entry.config.expiresAt = expiry
            let pw = !proxyPassword.isEmpty ? proxyPassword : parsed.password
            var request = Request(.saveProxy)
            request.proxyEntry = entry
            request.password = (pw?.isEmpty == false) ? pw : nil
            send(request)
        } catch { self.error = error.localizedDescription }
    }

    private func importBatchProxies() {
        var req = Request(.importProxies)
        req.batchText = proxyBatchText
        req.defaultScheme = proxyDefaultScheme
        send(req) { reply in
            proxyBatchText = ""
            proxyBatchMode = false
            model.alert = "Đã nhập/cập nhật \(reply.importedCount ?? 0) proxy vào thư viện (mật khẩu đã lưu an toàn vào Keychain)."
        }
    }

    private var inventory: [ProxyEntry] {
        var entries = model.proxies
        for p in model.rows.map(\.profile) where p.proxy.scheme != .openVPN {
            guard !entries.contains(where: { $0.config.hasSameEndpoint(as: p.proxy) }) else { continue }
            var entry = ProxyEntry(p.proxy)
            entry.id = p.id
            entries.append(entry)
        }
        return entries.filter {
            proxySearch.isEmpty ||
            [$0.config.endpointLabel, $0.config.username, $0.note].contains { $0.localizedStandardContains(proxySearch) }
        }
    }

    private var proxyLibrary: some View {
        let items = inventory
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 16) {
                Text("Hỗ trợ HTTP, HTTPS và SOCKS5. Lưu kèm mật khẩu trong macOS Keychain để dùng lại nhanh mà không cần nhập lại từng profile.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Picker("Chế độ thêm", selection: $proxyBatchMode) {
                    Text("Thêm đơn lẻ").tag(false)
                    Text("Dán hàng loạt").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }

            if proxyBatchMode {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Dán danh sách proxy (mỗi dòng `host:port:user:pass` hoặc `socks5://user:pass@host:port`):")
                            .font(.caption.weight(.medium))
                        Spacer()
                        Text("Giao thức mặc định:")
                            .font(.caption).foregroundStyle(.secondary)
                        Picker("Mặc định", selection: $proxyDefaultScheme) {
                            Text("HTTP").tag(ProxyScheme.http)
                            Text("HTTPS").tag(ProxyScheme.https)
                            Text("SOCKS5").tag(ProxyScheme.socks5)
                        }.labelsHidden().fixedSize()
                    }
                    TextEditor(text: $proxyBatchText)
                        .font(.system(.caption, design: .monospaced))
                        .frame(height: 92)
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.25)))
                    HStack {
                        Button("Dán từ Clipboard") {
                            if let s = NSPasteboard.general.string(forType: .string) { proxyBatchText = s }
                        }
                        Spacer()
                        Button("Nhập vào Thư viện") { importBatchProxies() }
                            .buttonStyle(.borderedProminent).tint(accent)
                            .disabled(proxyBatchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(10)
                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        TextField("host:port:user:pass hoặc socks5://host:port", text: $endpoint)
                        TextField("Tài khoản", text: $username).frame(width: 130)
                        SecureField(editing != nil ? "Mật khẩu mới (tùy chọn)" : "Mật khẩu", text: $proxyPassword).frame(width: 150)
                    }
                    HStack(spacing: 8) {
                        TextField("Ghi chú nhà cung cấp", text: $proxyNote)
                            .frame(minWidth: 130, maxWidth: 185)
                        ExpiryField(date: $expiry)
                        Spacer()
                        if editing != nil { Button("Hủy sửa") { resetProxy() } }
                        Button(editing == nil ? "Thêm Proxy" : "Cập nhật") { saveSingleProxy() }
                            .buttonStyle(.borderedProminent).tint(accent)
                            .disabled(endpoint.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .padding(10)
                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            }

            HStack {
                TextField("Tìm máy chủ, tài khoản hoặc ghi chú…", text: $proxySearch)
                Button {
                    send(Request(.checkProxy))
                } label: {
                    Label("Kiểm tra tất cả", systemImage: "bolt.horizontal.circle")
                }
                .disabled(items.isEmpty)
            }

            List(items) { item in
                let users = model.rows.filter { $0.profile.proxy.hasSameEndpoint(as: item.config) }
                let saved = model.proxies.contains(where: { $0.id == item.id })
                let health = model.proxyHealth[item.id]
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(item.config.scheme.title)
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(schemeColor(item.config.scheme).opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                                .foregroundStyle(schemeColor(item.config.scheme))
                            Text(verbatim: "\(item.config.host):\(item.config.port)")
                                .font(.callout.monospacedDigit().weight(.medium))
                            if !item.config.username.isEmpty {
                                Text(verbatim: "· \(item.config.username)").font(.caption).foregroundStyle(.secondary)
                            }
                            if item.hasSavedPassword {
                                Image(systemName: "key.fill").font(.caption2).foregroundStyle(accent)
                                    .help("Đã lưu mật khẩu trong Keychain")
                            }
                        }
                        HStack(spacing: 6) {
                            Text(verbatim: users.isEmpty ? "Chưa gắn profile" : "\(users.count) profile: " + users.map(\.profile.name).joined(separator: ", "))
                                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            if !item.note.isEmpty {
                                Text(verbatim: "· \(item.note)").font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                            }
                        }
                    }
                    Spacer()
                    if let health {
                        if health.reachable {
                            Text(verbatim: "\(countryFlag(health.countryCode)) \(health.ip) · \(health.latencyMs)ms")
                                .font(.caption.monospacedDigit().weight(.medium))
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(accent.opacity(0.13), in: Capsule())
                                .foregroundStyle(accent)
                        } else {
                            Text("Lỗi kết nối")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Color.red.opacity(0.14), in: Capsule())
                                .foregroundStyle(.red)
                                .help(health.error ?? "")
                        }
                    }
                    if let date = item.config.expiresAt {
                        VStack(alignment: .trailing) {
                            Text(date.formatted(date: .numeric, time: .omitted)).font(.caption2)
                            if let warning = item.config.expiryWarning() { Text(warning).font(.caption2).foregroundStyle(.orange) }
                        }
                    }
                    Button {
                        var req = Request(.checkProxy)
                        req.proxyEntry = item
                        send(req)
                    } label: { Image(systemName: "waveform.path.ecg") }
                    .buttonStyle(.borderless)
                    .help("Kiểm tra độ trễ & IP ra")

                    Button(saved ? "Sửa" : "Lưu") {
                        populate(item)
                        if !saved { editing = nil }
                    }
                    .controlSize(.small)

                    if saved {
                        Button {
                            var req = Request(.removeProxy)
                            req.proxyEntry = item
                            confirmText = "Xóa proxy này khỏi thư viện (các profile đang dùng vẫn giữ nguyên)?"
                            confirmation = req
                        } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                    }
                }
                .padding(.vertical, 3)
            }
            .frame(height: 255)
        }
    }

    // MARK: - Cookies Manager
    @ViewBuilder private func cookiesView(_ id: UUID) -> some View {
        if let row = model.rows.first(where: { $0.id == id }) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Label(row.profile.name, systemImage: "person.crop.square.fill").font(.headline)
                        Text(row.phase == .ready ? "Đang đọc/ghi trực tiếp trên phiên trình duyệt đang mở" : "Thao tác ngoại tuyến an toàn, không phát sinh lưu lượng mạng")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("Định dạng", selection: $cookieFormat) {
                        Text("JSON").tag(CookieExportFormat.json)
                        Text("Netscape").tag(CookieExportFormat.netscape)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .onChange(of: cookieFormat) { _, _ in loadCookies(id: id) }
                }

                TextEditor(text: $cookieEditorText)
                    .font(.system(.caption, design: .monospaced))
                    .frame(height: 270)
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.25)))

                HStack(spacing: 8) {
                    Button("Tải lại từ Profile") { loadCookies(id: id) }
                    Button("Mở từ tệp…") { importCookieFile() }
                    Button("Lưu ra tệp…") { exportCookieFile(profileName: row.profile.name) }
                        .disabled(cookieEditorText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Sao chép") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(cookieEditorText, forType: .string)
                        cookieNotice = "Đã sao chép vào bộ nhớ tạm."
                    }
                    .disabled(cookieEditorText.isEmpty)

                    Spacer()

                    Button("Xóa sạch Cookie…", role: .destructive) {
                        confirmText = "Xóa toàn bộ Cookie trong trình duyệt của “\(row.profile.name)”?"
                        confirmation = Request(.clearCookies, id: id)
                    }

                    Button("Nạp Cookie vào Profile") {
                        var req = Request(.importCookies, id: id)
                        req.cookieText = cookieEditorText
                        send(req) { reply in
                            cookieNotice = "Đã nạp thành công \(reply.cookieCount ?? 0) cookie vào profile."
                        }
                    }
                    .buttonStyle(.borderedProminent).tint(accent)
                    .disabled(cookieEditorText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                HStack {
                    Text("Hiện có \(cookieLoadedCount) cookie. Chấp nhận dán trực tiếp cả mảng JSON (EditThisCookie / Cookie-Editor) lẫn định dạng Netscape HTTP Cookie File.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if !cookieNotice.isEmpty {
                        Text(cookieNotice).font(.caption.weight(.medium)).foregroundStyle(accent)
                    }
                }
            }
            .task(id: id) { loadCookies(id: id) }
        }
    }

    private func loadCookies(id: UUID) {
        cookieNotice = ""
        var req = Request(.exportCookies, id: id)
        req.cookieFormat = cookieFormat
        send(req) { reply in
            cookieEditorText = reply.cookieText ?? ""
            cookieLoadedCount = reply.cookieCount ?? 0
        }
    }

    private func importCookieFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json, .plainText, .data]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url,
           let content = try? String(contentsOf: url, encoding: .utf8) {
            cookieEditorText = content
            cookieNotice = "Đã đọc tệp \(url.lastPathComponent). Bấm “Nạp Cookie vào Profile” để lưu."
        }
    }

    private func exportCookieFile(profileName: String) {
        let panel = NSSavePanel()
        let ext = cookieFormat == .json ? "json" : "txt"
        panel.nameFieldStringValue = "\(profileName)-cookies.\(ext)"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try Data(cookieEditorText.utf8).write(to: url, options: .atomic)
                cookieNotice = "Đã xuất tệp cookie thành công."
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    // MARK: - Global Extensions
    private var extensionsView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Các tiện ích mở rộng (Unpacked Extensions) được bật tại đây sẽ tự động nạp cho mọi profile khi mở trình duyệt. Bạn cũng có thể gắn tiện ích riêng trong phần Sửa profile → Trình duyệt & Tiện ích.")
                .font(.callout).foregroundStyle(.secondary)

            List {
                ForEach(model.globalExtensions) { item in
                    HStack(spacing: 10) {
                        Toggle("", isOn: Binding(
                            get: { item.enabled },
                            set: { newVal in
                                var updated = model.globalExtensions
                                if let i = updated.firstIndex(where: { $0.path == item.path }) {
                                    updated[i].enabled = newVal
                                    var req = Request(.saveExtensions)
                                    req.globalExtensions = updated
                                    send(req)
                                }
                            }
                        )).labelsHidden()

                        Image(systemName: item.valid ? "puzzlepiece.extension.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(item.valid ? accent : .orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name + (item.version.isEmpty ? "" : " · v\(item.version)")).fontWeight(.medium)
                            Text(item.path).font(.caption2).foregroundStyle(.secondary).truncationMode(.middle).lineLimit(1)
                        }
                        Spacer()
                        Button {
                            let updated = model.globalExtensions.filter { $0.path != item.path }
                            var req = Request(.saveExtensions)
                            req.globalExtensions = updated
                            send(req)
                        } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 3)
                }
            }
            .frame(height: 240)
            .overlay {
                if model.globalExtensions.isEmpty {
                    Text("Chưa có tiện ích dùng chung nào.").foregroundStyle(.secondary)
                }
            }

            HStack {
                Button("Thêm thư mục Tiện ích mở rộng…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.allowsMultipleSelection = true
                    if panel.runModal() == .OK {
                        var next = model.globalExtensions
                        for url in panel.urls {
                            let entry = ExtensionEntry.inspect(at: url.path, enabled: true)
                            if !next.contains(where: { $0.path == entry.path }) {
                                next.append(entry)
                            }
                        }
                        var req = Request(.saveExtensions)
                        req.globalExtensions = next
                        send(req)
                    }
                }
                .buttonStyle(.borderedProminent).tint(accent)
                Spacer()
            }
        }
    }

    // MARK: - Local Automation API
    private var automationView: some View {
        let status = model.automationStatus
        let samplePort = status.listeningPort ?? autoPort
        let sampleCurl = "curl -H \"Authorization: Bearer \(autoToken)\" http://127.0.0.1:\(samplePort)/api/v1/profiles"
        return VStack(alignment: .leading, spacing: 12) {
            Text("Cho phép kịch bản Python / Node.js cục bộ điều khiển mở/đóng profile, đọc/ghi cookie và gửi lệnh Chrome DevTools Protocol (CDP) qua cổng loopback `127.0.0.1` có xác thực Bearer Token.")
                .font(.callout).foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Toggle("Bật Local Automation API trên 127.0.0.1", isOn: $autoEnabled)
                        .fontWeight(.medium)
                    Spacer()
                    if let activePort = status.listeningPort {
                        Label("Đang lắng nghe 127.0.0.1:\(String(activePort))", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.semibold)).foregroundStyle(.green)
                    } else if let err = status.lastError {
                        Text(err).font(.caption).foregroundStyle(.red)
                    }
                }
                HStack {
                    Text("Cổng TCP:")
                    TextField("Cổng", value: $autoPort, format: .number.grouping(.never))
                        .frame(width: 95)
                    Spacer()
                    Text("API Token:")
                    TextField("Bearer Token", text: $autoToken)
                        .font(.system(.caption, design: .monospaced))
                    Button("Tạo mới") { autoToken = AutomationConfig.generateToken() }
                    Button("Sao chép") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(autoToken, forType: .string)
                    }
                }
                HStack {
                    Spacer()
                    Button("Lưu cấu hình API") {
                        var req = Request(.configureAutomation)
                        req.automation = AutomationConfig(enabled: autoEnabled, port: autoPort, token: autoToken)
                        send(req)
                    }
                    .buttonStyle(.borderedProminent).tint(accent)
                }
            }
            .padding(12)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Các Endpoint hỗ trợ & Ví dụ gọi nhanh").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Sao chép lệnh cURL") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(sampleCurl, forType: .string)
                    }.controlSize(.small)
                }
                Text("""
                GET  /api/v1/status                      · Kiểm tra trạng thái Worker
                GET  /api/v1/profiles                    · Liệt kê danh sách profile & IP
                POST /api/v1/profiles/<ID>/open          · Mở profile & xác minh IP
                POST /api/v1/profiles/<ID>/close         · Đóng phiên trình duyệt
                GET  /api/v1/profiles/<ID>/cookies       · Đọc danh sách Cookie JSON
                POST /api/v1/profiles/<ID>/cookies       · Nạp Cookie (JSON hoặc Netscape)
                POST /api/v1/profiles/<ID>/cdp           · Thực thi lệnh CDP {"method":"Page.navigate","params":{...}}
                """)
                .font(.system(size: 11.5, design: .monospaced))
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .textSelection(.enabled)
            }
        }
        .onAppear {
            if !autoInitialized {
                autoEnabled = status.config.enabled
                autoPort = status.config.port
                autoToken = status.config.token
                autoInitialized = true
            }
        }
    }

    // MARK: - Backups, Encrypted Archive & Orphaned Data
    private var backupsCenter: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Chế độ", selection: $backupTab) {
                Text("Sao lưu Mã hóa (AES-256)").tag(0)
                Text(verbatim: "Bản tự lưu cục bộ (\(model.backups.count))").tag(1)
                Text(verbatim: "Dọn dữ liệu mồ côi (\(model.orphans.count))").tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .onChange(of: backupTab) { _, next in
                if next == 2 { send(Request(.scanOrphans)) }
            }

            if backupTab == 0 {
                encryptedBackupPane
            } else if backupTab == 1 {
                localSnapshotsPane
            } else {
                orphanDataPane
            }
        }
    }

    private var encryptedBackupPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Đóng gói toàn bộ danh sách Profile, Thư viện Proxy, **cả mật khẩu Proxy/VPN trong Keychain** và tùy chọn đính kèm **Cookies & Local Storage** vào một tệp duy nhất được mã hóa chuẩn AES-256-GCM (PBKDF2 200.000 vòng).")
                .font(.callout).foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 10) {
                SecureField("Mật khẩu bảo vệ / giải mã (ít nhất 4 ký tự)", text: $backupPassphrase)
                Toggle("Đính kèm dữ liệu phiên đăng nhập (Cookies & Local Storage, bỏ qua Cache nặng)", isOn: $includeSessionData)
                Toggle("Khi khôi phục: giữ nguyên đường dẫn thư mục Tải xuống trong tệp", isOn: $keepEncryptedDownloads)

                HStack(spacing: 12) {
                    Button {
                        exportEncryptedFile()
                    } label: {
                        Label("Xuất gói Sao lưu Mã hóa…", systemImage: "lock.doc.fill")
                    }
                    .buttonStyle(.borderedProminent).tint(accent)
                    .disabled(backupPassphrase.count < 4 || (model.rows.isEmpty && model.proxies.isEmpty))

                    Button {
                        importEncryptedFile()
                    } label: {
                        Label("Khôi phục từ tệp Mã hóa…", systemImage: "lock.open.display")
                    }
                    .disabled(backupPassphrase.count < 4)
                }
            }
            .padding(14)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))

            if !backupNotice.isEmpty {
                Label(backupNotice, systemImage: "checkmark.seal.fill")
                    .font(.callout).foregroundStyle(accent)
            }
        }
    }

    private func exportEncryptedFile() {
        backupNotice = ""
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "cen-browser-hub-encrypted.cenbackup"
        panel.title = "Xuất gói sao lưu mã hóa AES-256"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var req = Request(.exportEncrypted)
        req.password = backupPassphrase
        req.includeSessions = includeSessionData
        send(req) { reply in
            guard let bytes = reply.encryptedData else { return }
            do {
                try bytes.write(to: url, options: .atomic)
                let kb = ByteCountFormatter.string(fromByteCount: Int64(bytes.count), countStyle: .file)
                backupNotice = "Đã xuất gói sao lưu mã hóa (\(kb)) tại \(url.lastPathComponent)."
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func importEncryptedFile() {
        backupNotice = ""
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.title = "Chọn gói sao lưu mã hóa (.cenbackup)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let bytes = try Data(contentsOf: url)
            var req = Request(.importEncrypted)
            req.encryptedData = bytes
            req.password = backupPassphrase
            req.keepDownloads = keepEncryptedDownloads
            send(req) { reply in
                backupNotice = "Đã giải mã và khôi phục thành công \(reply.importedCount ?? 0) profile kèm mật khẩu."
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private var localSnapshotsPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Ứng dụng tự giữ tối đa 5 bản cấu hình cục bộ gần nhất. Khôi phục sẽ thay thế danh sách profile và thư viện proxy (cần đóng mọi phiên đang mở trước khi khôi phục).")
                .font(.callout).foregroundStyle(.secondary)
            List(model.backups) { item in
                HStack {
                    Label(item.date.formatted(date: .long, time: .standard), systemImage: "clock.arrow.circlepath")
                    Spacer()
                    Button("Khôi phục…") {
                        confirmText = "Thay cấu hình hiện tại bằng bản tự lưu lúc \(item.date.formatted())?"
                        confirmation = Request(.restore, id: item.id)
                    }
                }.padding(.vertical, 3)
            }
            .frame(height: 225)
            .overlay { if model.backups.isEmpty { Text("Chưa có bản tự lưu cục bộ.").foregroundStyle(.secondary) } }
        }
    }

    private var orphanDataPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Các thư mục dữ liệu trình duyệt nằm trong `Profiles/` nhưng không còn gắn với bất kỳ profile đang dùng hay trong Thùng rác nào.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Quét lại") { send(Request(.scanOrphans)) }
            }
            List(model.orphans) { item in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.id.uuidString).font(.callout.monospaced())
                        Text("\(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)) · Sửa lần cuối \(item.modifiedAt.formatted(date: .numeric, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Gắn lại thành Profile") {
                        send(Request(.recoverOrphan, id: item.id))
                    }
                    Button("Xóa dữ liệu", role: .destructive) {
                        confirmText = "Xóa vĩnh viễn thư mục dữ liệu mồ côi \(item.id.uuidString.prefix(8))…?"
                        confirmation = Request(.cleanOrphan, id: item.id)
                    }
                }
                .padding(.vertical, 3)
            }
            .frame(height: 225)
            .overlay {
                if model.orphans.isEmpty {
                    Text("Không có thư mục dữ liệu mồ côi nào. Ổ đĩa gọn sạch!").foregroundStyle(.secondary)
                }
            }
        }
    }
}
