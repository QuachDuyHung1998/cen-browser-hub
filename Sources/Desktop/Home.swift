import SwiftUI
import AppKit
import Core

let accent = Color(red: 0.03, green: 0.48, blue: 0.44)

struct Home: View {
    @ObservedObject var model: Dashboard
    @State private var search = ""
    @State private var group: String?
    @State private var tag = ""
    @State private var status: Phase?
    @State private var selected: UUID?
    @State private var confirmingClose: Row?
    @State private var confirmingDelete: Row?
    var groups: [String] { Set(model.rows.map(\.profile.group).filter { !$0.isEmpty }).sorted() }
    var tags: [String] { Set(model.rows.flatMap(\.profile.tagList)).sorted() }
    var visible: [Row] {
        model.rows.filter { r in
            let p = r.profile
            return (group == nil || group == p.group) && (tag.isEmpty || p.tagList.contains(tag)) &&
                (status == nil || status == r.phase) && (search.isEmpty ||
                [p.name, p.group, p.tags, p.proxy.host, p.pinnedIP, p.lastIP, p.geo.countryCode, p.geo.timezone].contains {
                    $0.localizedStandardContains(search)
                })
        }
    }
    var body: some View {
        NavigationSplitView {
            List {
                Section("Thư viện") {
                    sidebarItem("Tất cả profile", icon: "square.grid.2x2", value: nil, count: model.rows.count)
                }
                if !groups.isEmpty {
                    Section("Nhóm") {
                        ForEach(groups, id: \.self) { g in
                            sidebarItem(g, icon: "folder", value: g, count: model.rows.filter { $0.profile.group == g }.count)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationTitle("Cen Proxy")
            .navigationSplitViewColumnWidth(min: 155, ideal: 185)
        } detail: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(group ?? "Tất cả profile").font(.largeTitle.weight(.semibold))
                        HStack(spacing: 8) {
                            Text("\(visible.count) profile").foregroundStyle(.secondary)
                            Text("·").foregroundStyle(.tertiary)
                            Text(model.antidetectAvailable ? "Nhân Antidetect: \(model.antidetectName ?? "Sẵn sàng")" : "Nhân mặc định: Google Chrome + Đồng bộ IP")
                                .font(.callout).foregroundStyle(model.antidetectAvailable ? accent : .secondary)
                        }
                    }
                    Spacer()
                    Menu {
                        Button("Nhập danh sách profile…") { model.importFromDisk() }
                        Button("Xuất sao lưu profile…") { model.exportToDisk() }.disabled(model.rows.isEmpty)
                    } label: {
                        Label("Sao lưu", systemImage: "arrow.up.arrow.down.circle")
                    }.controlSize(.large).fixedSize()
                    Button { model.editor = Profile() } label: { Label("Tạo profile", systemImage: "plus") }
                        .buttonStyle(.borderedProminent).tint(accent).controlSize(.large)
                }.padding(20)
                HStack {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Tìm tên, nhóm, quốc gia hoặc IP", text: $search).textFieldStyle(.plain)
                        if !search.isEmpty {
                            Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                                .buttonStyle(.plain)
                        }
                    }.padding(7).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                    Picker("Trạng thái", selection: $status) {
                        Text("Mọi trạng thái").tag(nil as Phase?)
                        ForEach([Phase.ready, .blocked, .awaitingPin, .checking, .closing, .stopped], id: \.self) { Text($0.title).tag(Optional($0)) }
                    }.labelsHidden().fixedSize()
                    Picker("Thẻ", selection: $tag) {
                        Text("Mọi thẻ").tag("")
                        ForEach(tags, id: \.self) { Text($0).tag($0) }
                    }.labelsHidden().fixedSize()
                }.padding(.horizontal, 20).padding(.bottom, 14)
                if let problem = model.serviceError {
                    HStack {
                        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        Spacer()
                        if model.outdatedWorker {
                            Button("Cập nhật tiến trình nền") { Task { await model.restartWorker() } }
                        } else {
                            Button("Kết nối lại") { Task { await model.start() } }
                        }
                    }.padding(.horizontal, 20).padding(.bottom, 10)
                }
                Divider()
                if visible.isEmpty {
                    ContentUnavailableView {
                        Label(model.rows.isEmpty ? "Chưa có profile" : "Không tìm thấy profile", systemImage: "rectangle.stack")
                    } description: {
                        Text(model.rows.isEmpty ? "Tạo profile đầu tiên hoặc nhập từ tệp sao lưu." : "Thử thay đổi từ khóa hoặc bộ lọc.")
                    } actions: {
                        if model.rows.isEmpty {
                            HStack(spacing: 10) {
                                Button("Tạo profile") { model.editor = Profile() }.buttonStyle(.borderedProminent).tint(accent)
                                Button("Nhập từ tệp…") { model.importFromDisk() }
                            }
                        } else {
                            Button("Xóa bộ lọc") { group = nil; tag = ""; search = ""; status = nil }
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Table(visible, selection: $selected) {
                        TableColumn("Profile") { r in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(r.profile.name).fontWeight(.semibold)
                                Text("\(r.profile.proxy.scheme.rawValue.uppercased()) · \(r.profile.proxy.host):\(r.profile.proxy.port)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }.padding(.vertical, 5)
                        }.width(min: 140, ideal: 195)
                        TableColumn("IP & Vị trí") { r in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.profile.pinnedIP.isEmpty ? "Chưa lưu" : r.profile.pinnedIP).monospacedDigit()
                                let geoLabel = geoCaption(for: r.profile)
                                if !geoLabel.isEmpty {
                                    Text(geoLabel).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }.width(min: 105, ideal: 150)
                        TableColumn("Lần đo gần nhất") { r in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.profile.lastIP.isEmpty ? "—" : r.profile.lastIP).monospacedDigit()
                                if let date = r.profile.checkedAt { Text(date.formatted(date: .numeric, time: .shortened)).font(.caption2).foregroundStyle(.secondary) }
                            }
                        }.width(min: 100, ideal: 125)
                        TableColumn("Trạng thái") { r in
                            HStack(spacing: 5) {
                                Circle().fill(color(r.phase)).frame(width: 7, height: 7)
                                Text(r.phase.title)
                                if r.pending { Image(systemName: "arrow.clockwise").help("Có thay đổi chờ mở lại") }
                            }
                        }.width(min: 96, ideal: 110)
                        TableColumn("Thao tác") { r in
                            HStack(spacing: 8) {
                                Button(primaryTitle(for: r)) {
                                    selected = r.id
                                    model.run(primaryAction(for: r), id: r.id)
                                }.disabled(busy(r))
                                Menu { actions(r) } label: { Image(systemName: "ellipsis.circle") }
                                    .menuStyle(.borderlessButton).fixedSize()
                            }
                        }.width(min: 96, ideal: 115)
                    }
                    .contextMenu(forSelectionType: UUID.self) { ids in
                        if let id = ids.first, let r = model.rows.first(where: { $0.id == id }) { actions(r) }
                    } primaryAction: { ids in
                        if let id = ids.first, let r = model.rows.first(where: { $0.id == id }), !busy(r) {
                            model.run(primaryAction(for: r), id: r.id)
                        }
                    }
                    if let r = visible.first(where: { $0.id == selected }) {
                        Divider()
                        VStack(alignment: .leading, spacing: 7) {
                            HStack {
                                Text(r.profile.name).font(.headline)
                                if !r.profile.tags.isEmpty { Text(r.profile.tags).font(.caption).foregroundStyle(.secondary) }
                                Spacer()
                                Button("Kiểm tra IP") { model.run(.check, id: r.id) }.disabled(busy(r))
                                if r.phase != .stopped { Button("Đóng phiên") { confirmingClose = r } }
                                Button("Xóa…", role: .destructive) { confirmingDelete = r }.disabled(busy(r))
                            }
                            Text(fingerprintSummary(for: r)).font(.caption).foregroundStyle(.secondary)
                            if !r.message.isEmpty { Text(r.message).textSelection(.enabled).foregroundStyle(r.phase == .blocked ? .orange : .secondary) }
                            if r.pending { Text("Cấu hình mới sẽ áp dụng sau khi đóng và mở lại phiên.").font(.callout).foregroundStyle(.orange) }
                            if !r.profile.note.isEmpty { Text(r.profile.note).foregroundStyle(.secondary).lineLimit(2) }
                        }.padding(16)
                    }
                }
            }
        }
        .sheet(item: $model.editor) { profile in
            Editor(model: model, initial: profile, isNew: !model.rows.contains { $0.id == profile.id }, onSaved: { selected = profile.id })
        }
        .alert("Cen Proxy", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("Đóng") { model.alert = nil }
        } message: { Text(model.alert ?? "") }
        .confirmationDialog("Đóng phiên trình duyệt của \(confirmingClose?.profile.name ?? "")?", isPresented: Binding(get: { confirmingClose != nil }, set: { if !$0 { confirmingClose = nil } }), titleVisibility: .visible, presenting: confirmingClose) { row in
            Button("Đóng phiên", role: .destructive) { model.run(.close, id: row.id) }
            Button("Hủy", role: .cancel) {}
        } message: { _ in Text("Các tab của profile sẽ đóng và lượt tải đang chạy sẽ bị ngắt.") }
        .confirmationDialog("Xóa profile “\(confirmingDelete?.profile.name ?? "")”?", isPresented: Binding(get: { confirmingDelete != nil }, set: { if !$0 { confirmingDelete = nil } }), titleVisibility: .visible, presenting: confirmingDelete) { row in
            Button("Xóa profile và dữ liệu trình duyệt", role: .destructive) {
                if selected == row.id { selected = nil }
                model.delete(id: row.id, removeData: true)
            }
            Button("Chỉ xóa cấu hình (giữ dữ liệu trình duyệt)") {
                if selected == row.id { selected = nil }
                model.delete(id: row.id, removeData: false)
            }
            Button("Hủy", role: .cancel) {}
        } message: { row in
            Text(row.phase == .stopped
                 ? "Mật khẩu lưu trong Keychain cũng sẽ được xóa. Các tệp đã tải về trong Downloads vẫn được giữ nguyên."
                 : "Phiên đang mở của profile này sẽ được đóng trước khi xóa.")
        }
    }
    private func geoCaption(for p: Profile) -> String {
        let env = GeoCatalog.resolveEnvironment(for: p)
        return [p.geo.countryCode, env.timezone].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    private func fingerprintSummary(for r: Row) -> String {
        let p = r.profile
        let env = GeoCatalog.resolveEnvironment(for: p)
        let engine = !r.activeEngine.isEmpty ? r.activeEngine : p.fingerprint.browser.title
        var parts = [engine, "Seed #\(p.fingerprint.seed)", p.fingerprint.platform.title, "Ngôn ngữ \(env.locale)"]
        if !env.timezone.isEmpty { parts.append("Múi giờ \(env.timezone)") }
        return parts.joined(separator: " · ")
    }
    private func primaryTitle(for row: Row) -> String {
        row.phase == .awaitingPin ? "Lưu và mở" : row.phase == .blocked ? "Thử lại" : "Mở"
    }
    private func primaryAction(for row: Row) -> Action {
        row.phase == .awaitingPin ? .pin : row.phase == .blocked ? .retry : .open
    }
    private func busy(_ row: Row) -> Bool { model.working.contains(row.id) || [.checking, .closing].contains(row.phase) }
    @ViewBuilder private func actions(_ r: Row) -> some View {
        Button("Kiểm tra IP") { selected = r.id; model.run(.check, id: r.id) }.disabled(busy(r))
        let copyableIP = !r.profile.pinnedIP.isEmpty ? r.profile.pinnedIP : r.profile.lastIP
        if !copyableIP.isEmpty {
            Button("Sao chép IP (\(copyableIP))") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(copyableIP, forType: .string)
            }
        }
        Divider()
        Button("Sửa profile…") { model.editor = r.profile }
        Button("Nhân bản cài đặt…") { model.editor = r.profile.duplicate() }
        if r.phase != .stopped {
            Divider()
            Button("Đóng phiên…") { confirmingClose = r }
        }
        Divider()
        Button("Xóa profile…", role: .destructive) { confirmingDelete = r }.disabled(busy(r))
    }
    private func sidebarItem(_ title: String, icon: String, value: String?, count: Int) -> some View {
        Button { group = value } label: {
            HStack { Label(title, systemImage: icon); Spacer(); Text("\(count)").foregroundStyle(.secondary).monospacedDigit() }
                .padding(6).background(group == value ? accent.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    private func color(_ phase: Phase) -> Color {
        switch phase { case .ready: return accent; case .blocked: return .red; case .checking, .awaitingPin: return .orange; default: return .secondary }
    }
}
