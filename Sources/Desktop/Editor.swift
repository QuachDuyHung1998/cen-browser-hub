import SwiftUI
import AppKit
import Core

struct Editor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: Dashboard
    let initial: Profile
    let isNew: Bool
    let onSaved: () -> Void
    @State private var p: Profile
    @State private var password = ""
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
                Text("Trình duyệt").tag(2)
            }.pickerStyle(.segmented).labelsHidden()
            Form {
                if tab == 0 {
                    Section("Thông tin profile") {
                        TextField("Tên profile", text: $p.name)
                        TextField("Nhóm", text: $p.group)
                        TextField("Thẻ", text: $p.tags, prompt: Text("Phân cách bằng dấu phẩy"))
                        TextField("Ghi chú", text: $p.note, axis: .vertical).lineLimit(2...4)
                    }
                    if isNew { Button("Tiếp tục đến proxy") { tab = 1 } }
                } else if tab == 1 {
                    Section {
                        Picker("Giao thức", selection: $p.proxy.scheme) {
                            Text("HTTPS").tag(ProxyScheme.https)
                            Text("HTTP").tag(ProxyScheme.http)
                        }.pickerStyle(.segmented)
                        TextField("Máy chủ", text: $p.proxy.host, prompt: Text("proxy.example.com"))
                        TextField("Cổng", value: $p.proxy.port, format: .number.grouping(.never))
                        TextField("Tên đăng nhập", text: $p.proxy.username, prompt: Text("Để trống nếu xác thực theo IP"))
                        if !p.proxy.username.isEmpty {
                            SecureField("Mật khẩu", text: $password, prompt: Text(isNew ? "Mật khẩu proxy" : "Để trống để giữ mật khẩu hiện tại"))
                            Toggle("Ghi nhớ trong macOS Keychain", isOn: $p.proxy.remember)
                        }
                    } header: {
                        Text("Kết nối tới proxy")
                    } footer: {
                        if p.proxy.scheme == .http {
                            Text("Proxy HTTP gửi thông tin xác thực tới proxy qua kết nối chưa mã hóa. Các trang HTTPS vẫn dùng TLS.")
                        }
                    }
                    Section {
                        TextField("IP cố định", text: $p.pinnedIP, prompt: Text("Tự đo từ Chrome"))
                    } footer: { Text("Để trống để đo và xác nhận IP ở lần mở đầu tiên, hoặc điền IP do nhà cung cấp cấp.") }
                } else {
                    Section("Khi mở Chrome") {
                        TextField("Ngôn ngữ web", text: $p.language, prompt: Text("vi, en-US…"))
                        TextField("Trang mở đầu", text: $p.pages, prompt: Text("Một URL trên mỗi dòng"), axis: .vertical).lineLimit(2...4)
                        folder("Tải xuống", path: $p.downloads, placeholder: "Thư mục riêng theo profile")
                    }
                    Section("Cửa sổ") {
                        HStack {
                            TextField("Rộng", value: $p.width, format: .number.grouping(.never))
                            TextField("Cao", value: $p.height, format: .number.grouping(.never))
                        }
                        HStack {
                            TextField("Vị trí X", value: $p.x, format: .number.grouping(.never))
                            TextField("Vị trí Y", value: $p.y, format: .number.grouping(.never))
                        }
                    }
                }
            }.formStyle(.grouped)
            if !error.isEmpty { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Spacer()
                Button("Hủy") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Lưu") { save(open: false) }
                if isNew { Button("Lưu và kiểm tra IP") { save(open: true) }.buttonStyle(.borderedProminent).tint(accent) }
            }.disabled(saving)
        }
        .padding(22).frame(width: 580, height: 480)
        .onChange(of: p.proxy.host) { _, _ in clearOldPin() }
        .onChange(of: p.proxy.port) { _, _ in clearOldPin() }
        .onChange(of: p.proxy.username) { _, _ in clearOldPin() }
    }
    private func clearOldPin() { if p.pinnedIP == initial.pinnedIP { p.pinnedIP = "" } }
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
            do { try p.validate(); try await model.save(p, password: password.isEmpty ? nil : password, openAfter: open); onSaved() }
            catch { self.error = error.localizedDescription }
        }
    }
}
