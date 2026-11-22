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
                        HStack {
                            TextField("Dán nhanh", text: $quickProxy, prompt: Text("host:port:user:pass hoặc http://user:pass@host:port"))
                                .onSubmit { applyQuickProxy() }
                            Button("Điền") { applyQuickProxy() }
                                .disabled(quickProxy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    } header: {
                        Text("Điền nhanh chuỗi proxy")
                    }
                    Section {
                        Picker("Giao thức", selection: $p.proxy.scheme) {
                            Text("HTTP").tag(ProxyScheme.http)
                            Text("HTTPS").tag(ProxyScheme.https)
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
                            Text("Phổ biến nhất (http://). Các trang HTTPS vẫn được mã hóa TLS đầu-cuối; xác thực Basic gửi qua kết nối HTTP tới proxy.")
                        } else {
                            Text("Chỉ chọn HTTPS khi nhà cung cấp cấp proxy bọc TLS (https://).")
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
        .padding(22).frame(width: 590, height: 530)
        .onChange(of: p.proxy.scheme) { _, _ in syncPinAfterProxyEdit() }
        .onChange(of: p.proxy.host) { _, _ in syncPinAfterProxyEdit() }
        .onChange(of: p.proxy.port) { _, _ in syncPinAfterProxyEdit() }
        .onChange(of: p.proxy.username) { _, _ in syncPinAfterProxyEdit() }
    }
    private func syncPinAfterProxyEdit() {
        let sameEndpoint = p.proxy.scheme == initial.proxy.scheme &&
            p.proxy.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == initial.proxy.host &&
            p.proxy.port == initial.proxy.port &&
            p.proxy.username == initial.proxy.username
        if sameEndpoint {
            if p.pinnedIP.isEmpty { p.pinnedIP = initial.pinnedIP }
        } else if p.pinnedIP == initial.pinnedIP {
            p.pinnedIP = ""
        }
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
                if !quickProxy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && p.proxy.host.isEmpty {
                    let remember = p.proxy.remember
                    let parsed = try ProxyConfig.parse(quickProxy)
                    p.proxy = parsed.config
                    p.proxy.remember = parsed.config.username.isEmpty ? false : remember
                    if password.isEmpty { password = parsed.password ?? "" }
                    quickProxy = ""
                }
                try p.validate()
                try await model.save(p, password: password.isEmpty ? nil : password, openAfter: open)
                onSaved()
            } catch { self.error = error.localizedDescription }
        }
    }
}
