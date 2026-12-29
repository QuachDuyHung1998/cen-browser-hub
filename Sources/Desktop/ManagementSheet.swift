import SwiftUI
import Core

struct ExpiryField: View {
    @Binding var date: Date?
    var body: some View {
        HStack {
            Toggle("Theo dõi ngày hết hạn", isOn: Binding(get: { date != nil }, set: { date = $0 ? Date() : nil }))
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
    @State private var group = ""
    @State private var endpoint = ""
    @State private var username = ""
    @State private var expiry: Date?
    @State private var editing: UUID?
    @State private var error = ""
    @State private var busy = false
    @State private var confirmation: Request?
    @State private var confirmText = ""
    @State private var proxySearch = ""

    private var title: String {
        switch page {
        case .proxies: return "Quản lý proxy"
        case .backups: return "Khôi phục cấu hình"
        case .history: return "Lịch sử kết nối"
        case .group: return "Đổi nhóm"
        case .updates: return "Cập nhật ứng dụng"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(title).font(.title2.weight(.semibold))
                Spacer()
                Button("Xong") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            switch page {
            case .proxies: proxyLibrary
            case .backups: backups
            case .history(let id): history(id)
            case .group(let ids): groupForm(ids)
            case .updates: UpdatePane(updates: model.updates)
            }
            if !error.isEmpty {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red).textSelection(.enabled)
            }
        }
        .padding(22).frame(width: 650)
        .disabled(busy)
        .confirmationDialog(confirmText, isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
                            titleVisibility: .visible, presenting: confirmation) { req in
            Button("Xác nhận", role: .destructive) { send(req, close: req.action == .restore) }
            Button("Hủy", role: .cancel) {}
        }
    }

    private func send(_ request: Request, close: Bool = false) {
        busy = true
        error = ""
        Task {
            defer { busy = false }
            do {
                try await model.perform(request)
                if request.action == .saveProxy || request.action == .removeProxy { resetProxy() }
                if close { dismiss() }
            } catch { self.error = error.localizedDescription }
        }
    }

    private func groupForm(_ ids: [UUID]) -> some View {
        VStack(alignment: .leading) {
            Text("Chọn nhóm cho \(ids.count) profile hoặc để trống để bỏ nhóm.")
            HStack {
                TextField("Tên nhóm", text: $group)
                Menu("Nhóm có sẵn") {
                    ForEach(Set(model.rows.map(\.profile.group)).filter { !$0.isEmpty }.sorted(), id: \.self) { value in
                        Button(value) { group = value }
                    }
                }.fixedSize()
                Button("Áp dụng") {
                    var request = Request(.setGroup)
                    request.ids = ids
                    request.group = group
                    send(request, close: true)
                }.buttonStyle(.borderedProminent).tint(accent)
            }
        }
    }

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
                    Image(systemName: item.failed ? "exclamationmark.circle" : "checkmark.circle")
                        .foregroundStyle(item.failed ? Color.orange : accent)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.message).textSelection(.enabled)
                        Text("Dự kiến \(item.expected.isEmpty ? "—" : item.expected)  ·  Đo được \(item.measured.isEmpty ? "—" : item.measured)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(item.date.formatted(date: .numeric, time: .standard)).font(.caption)
                }.padding(.vertical, 4)
            }.frame(height: 340)
                .overlay { if p.history.isEmpty { Text("Chưa có lần đo IP nào.").foregroundStyle(.secondary) } }
            Text("Lưu tối đa 40 sự kiện gần nhất trên máy này.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var backups: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Ứng dụng giữ tối đa 5 bản cấu hình cục bộ. Khôi phục sẽ thay thế danh sách profile và thư viện proxy. Dữ liệu trình duyệt giữ nguyên. Có thể cần nhập lại mật khẩu.")
            List(model.backups) { item in
                HStack {
                    Label(item.date.formatted(date: .long, time: .standard), systemImage: "clock.arrow.circlepath")
                    Spacer()
                    Button("Khôi phục…") {
                        confirmText = "Thay cấu hình hiện tại bằng bản \(item.date.formatted())?"
                        confirmation = Request(.restore, id: item.id)
                    }
                }.padding(.vertical, 4)
            }.frame(height: 225)
                .overlay { if model.backups.isEmpty { Text("Chưa có bản tự lưu.").foregroundStyle(.secondary) } }
            Text("Đóng tất cả phiên trước khi khôi phục. Để thêm profile từ tệp, chọn Nhập JSON hoặc CSV.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func resetProxy() { endpoint = ""; username = ""; expiry = nil; editing = nil }
    private func populate(_ entry: ProxyEntry) {
        let c = entry.config
        editing = entry.id
        endpoint = "\(c.scheme.rawValue)://\(c.host.contains(":") ? "[\(c.host)]" : c.host):\(c.port)"
        username = c.username
        expiry = c.expiresAt
    }
    private func saveProxy() {
        do {
            let parsed = try ProxyConfig.parse(endpoint)
            guard parsed.password?.isEmpty != false else { throw Problem("Thư viện không lưu mật khẩu. Hãy nhập mật khẩu riêng trong từng profile.") }
            var entry = ProxyEntry(parsed.config)
            if let editing { entry.id = editing }
            if !username.isEmpty { entry.config.username = username }
            entry.config.expiresAt = expiry
            var request = Request(.saveProxy)
            request.proxyEntry = entry
            send(request)
        } catch { self.error = error.localizedDescription }
    }

    private var inventory: [ProxyEntry] {
        var entries = model.proxies
        for p in model.rows.map(\.profile) where p.proxy.scheme != .openVPN {
            guard !entries.contains(where: { $0.config.hasSameEndpoint(as: p.proxy) }) else { continue }
            var entry = ProxyEntry(p.proxy)
            entry.id = p.id
            entries.append(entry)
        }
        return entries.filter { proxySearch.isEmpty || ($0.config.endpointLabel + " " + $0.config.username).localizedStandardContains(proxySearch) }
    }
    private var proxyLibrary: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Lưu máy chủ và tên đăng nhập để chọn lại khi tạo profile. Mỗi profile giữ mật khẩu riêng. Ngày hết hạn áp dụng cho các profile cùng máy chủ, cổng, giao thức và tài khoản.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                TextField("http://host:port", text: $endpoint)
                TextField("Tài khoản nếu có", text: $username).frame(width: 180)
                Button(editing == nil ? "Thêm" : "Lưu") { saveProxy() }
                    .buttonStyle(.borderedProminent).tint(accent).disabled(endpoint.isEmpty)
                if editing != nil { Button("Hủy sửa") { resetProxy() } }
            }
            ExpiryField(date: $expiry)
            Divider()
            TextField("Tìm máy chủ hoặc tên đăng nhập", text: $proxySearch)
            List(inventory) { item in
                let users = model.rows.filter { $0.profile.proxy.hasSameEndpoint(as: item.config) }
                let saved = model.proxies.contains(where: { $0.id == item.id })
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text([item.config.endpointLabel, item.config.username].filter { !$0.isEmpty }.joined(separator: " · ")).fontWeight(.medium)
                        Text(users.isEmpty ? "Chưa sử dụng" : users.map(\.profile.name).joined(separator: ", "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer()
                    if let date = item.config.expiresAt {
                        VStack(alignment: .trailing) {
                            Text(date.formatted(date: .numeric, time: .omitted)).font(.caption)
                            if let warning = item.config.expiryWarning() { Text(warning).font(.caption).foregroundStyle(.orange) }
                        }
                    }
                    Button(saved ? "Sửa" : "Thêm vào thư viện") {
                        populate(item)
                        if !saved { editing = nil }
                    }
                    if saved {
                        Button {
                            var req = Request(.removeProxy)
                            req.proxyEntry = item
                            confirmText = "Bỏ khỏi thư viện và giữ nguyên các profile đang sử dụng?"
                            confirmation = req
                        } label: { Image(systemName: "trash") }
                    }
                }.padding(.vertical, 4)
            }.frame(height: 270)
            Text("Đổi máy chủ trong thư viện không chuyển các phiên đang chạy sang máy chủ mới.").font(.caption).foregroundStyle(.secondary)
        }
    }
}
