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
    @State private var favorites = false
    @State private var sort = 0
    @State private var selection = Set<UUID>()
    @State private var closing = [Row]()
    @State private var restart: Row?
    @State private var deleting: Row?
    @State private var clear: Row?

    var groups: [String: Int] {
        model.rows.reduce(into: [:]) { counts, row in
            if !row.profile.group.isEmpty { counts[row.profile.group, default: 0] += 1 }
        }
    }
    var tags: [String] { Set(model.rows.flatMap(\.profile.tagList)).sorted() }
    var visible: [Row] {
        let filtered = model.rows.filter { r in
            let p = r.profile
            return (!favorites || p.favorite) && (group == nil || group == p.group) && (tag.isEmpty || p.tagList.contains(tag)) &&
                (status == nil || status == r.phase) && (search.isEmpty ||
                [p.name, p.email, p.group, p.tags, p.proxy.endpointLabel, p.pinnedIP, p.lastIP, r.activeIP,
                 r.measured, p.geo.countryCode, p.geo.timezone].contains { $0.localizedStandardContains(search) })
        }
        switch sort {
        case 1: return filtered.sorted { ($0.profile.lastOpenedAt ?? .distantPast) > ($1.profile.lastOpenedAt ?? .distantPast) }
        case 2: return filtered.sorted { $0.profile.name.localizedStandardCompare($1.profile.name) == .orderedAscending }
        case 3: return filtered.sorted { ($0.profile.proxy.expiresAt ?? .distantFuture) < ($1.profile.proxy.expiresAt ?? .distantFuture) }
        default: return filtered
        }
    }

    var body: some View {
        let rows = visible
        let chosen = rows.filter { selection.contains($0.id) }
        NavigationSplitView {
            sidebar
        } detail: {
            VStack(alignment: .leading, spacing: 0) {
                header(rows.count)
                filters
                messages
                Divider()
                if rows.isEmpty {
                    ContentUnavailableView {
                        Label(model.rows.isEmpty ? "Chưa có profile" : "Không tìm thấy profile", systemImage: "rectangle.stack")
                    } description: {
                        Text(model.rows.isEmpty ? "Tạo profile đầu tiên hoặc nhập từ tệp JSON, CSV." : "Thử thay đổi từ khóa hoặc bộ lọc.")
                    } actions: {
                        if model.rows.isEmpty {
                            Button("Nhập từ tệp…") { model.importFromDisk() }
                        } else { Button("Xóa bộ lọc") { resetFilters() } }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    table(rows)
                    if !chosen.isEmpty {
                        Divider()
                        if chosen.count == 1, let row = chosen.first { details(row) }
                        else { batchTools(chosen) }
                    }
                }
            }
        }
        .sheet(item: $model.editor) { profile in
            Editor(model: model, initial: profile, isNew: !model.rows.contains { $0.id == profile.id }, onSaved: {
                if !visible.contains(where: { $0.id == profile.id }) { resetFilters() }
                selection = [profile.id]
            })
        }
        .sheet(item: $model.sheet) { sheet in ManagementSheet(model: model, page: sheet) }
        .alert("Cen Browser Hub", isPresented: exists($model.alert)) {
            Button("Đóng") { model.alert = nil }
        } message: { Text(model.alert ?? "") }
        .confirmationDialog("Nhập \(model.importing?.profiles.count ?? 0) profile?", isPresented: exists($model.importing),
                            titleVisibility: .visible, presenting: model.importing) { plan in
            Button("Nhập với thư mục tải xuống mặc định") { model.confirmImport(plan, keepDownloads: false) }
            if plan.customFolders > 0 {
                Button("Giữ đường dẫn tải xuống trong tệp") { model.confirmImport(plan, keepDownloads: true) }
            }
            Button("Hủy", role: .cancel) {}
        } message: { Text($0.changes) }
        .confirmationDialog("Đóng \(closing.count) phiên?", isPresented: Binding(get: { !closing.isEmpty }, set: { if !$0 { closing = [] } }),
                            titleVisibility: .visible, presenting: closing) { rows in
            Button("Đóng phiên", role: .destructive) {
                if rows.count == 1, let id = rows.first?.id { model.run(.close, id: id) }
                else { model.batch(.close, rows: rows) }
            }
            Button("Hủy", role: .cancel) {}
        } message: { _ in Text("Các tab và lượt tải đang chạy sẽ bị ngắt. Kiểm tra IP đang chờ sẽ bị hủy.") }
        .confirmationDialog("Đóng và mở lại phiên?", isPresented: exists($restart), titleVisibility: .visible, presenting: restart) { row in
            Button("Mở lại và áp dụng cấu hình") { model.run(.restart, id: row.id) }
            Button("Hủy", role: .cancel) {}
        } message: { Text("Các tab và lượt tải đang chạy của \($0.profile.name) sẽ đóng.") }
        .confirmationDialog("Dọn cache của profile?", isPresented: exists($clear), titleVisibility: .visible, presenting: clear) { row in
            Button("Dọn cache", role: .destructive) { model.run(.clearCache, id: row.id) }
            Button("Hủy", role: .cancel) {}
        } message: { Text("Chỉ xóa cache trình duyệt của \($0.profile.name). Giữ cookie, lịch sử và tệp tải xuống.") }
        .confirmationDialog("Xóa profile “\(deleting?.profile.name ?? "")”?", isPresented: exists($deleting), titleVisibility: .visible, presenting: deleting) { row in
            Button("Xóa profile và dữ liệu trình duyệt", role: .destructive) { model.delete(id: row.id, removeData: true) }
            Button("Chỉ xóa cấu hình (giữ dữ liệu trình duyệt)") { model.delete(id: row.id, removeData: false) }
            Button("Hủy", role: .cancel) {}
        } message: { _ in Text("Phiên sẽ đóng và mật khẩu Keychain bị xóa. Các tệp trong Downloads được giữ nguyên. Bản tự lưu chỉ khôi phục cấu hình.") }
    }

    private func exists<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }
    private func resetFilters() { group = nil; favorites = false; tag = ""; status = nil; search = "" }
    private var sidebar: some View {
        let counts = groups
        return List {
            Section("Thư viện") {
                sidebarItem("Tất cả profile", "square.grid.2x2", nil, model.rows.count)
                sidebarItem("Yêu thích", "star", nil, model.rows.filter(\.profile.favorite).count, starred: true)
                Button { model.sheet = .proxies } label: { Label("Quản lý proxy", systemImage: "network") }
                    .buttonStyle(.plain).padding(6)
            }
            if !counts.isEmpty {
                Section("Nhóm") {
                    ForEach(counts.keys.sorted(), id: \.self) { title in sidebarItem(title, "folder", title, counts[title] ?? 0) }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("Cen Browser Hub")
        .navigationSplitViewColumnWidth(min: 155, ideal: 185)
    }

    private func sidebarItem(_ title: String, _ icon: String, _ value: String?, _ count: Int, starred: Bool = false) -> some View {
        Button { group = value; favorites = starred; selection.removeAll() } label: {
            HStack {
                Label(title, systemImage: icon)
                Spacer()
                Text("\(count)").foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(6).background(group == value && favorites == starred ? accent.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func header(_ count: Int) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(favorites ? "Yêu thích" : group ?? "Tất cả profile").font(.largeTitle.weight(.semibold)).lineLimit(1)
                HStack {
                    Text("\(count) profile").foregroundStyle(.secondary)
                    Text("·").foregroundStyle(.tertiary)
                    Text(model.antidetectName ?? "Google Chrome").foregroundStyle(accent).lineLimit(1)
                    if let progress = model.batchProgress { ProgressView().controlSize(.small); Text(progress) }
                }.font(.callout)
            }
            Spacer()
            Menu {
                Button("Nhập JSON hoặc CSV…") { model.importFromDisk() }
                Button("Xuất sao lưu JSON…") { model.exportToDisk() }.disabled(model.rows.isEmpty)
                Button("Khôi phục bản tự lưu…") { model.sheet = .backups }
                Divider()
                Button("Cập nhật ứng dụng…") { model.sheet = .updates }
            } label: { Label("Sao lưu", systemImage: "arrow.up.arrow.down.circle") }.controlSize(.large).fixedSize()
            Button { model.editor = Profile() } label: { Label("Tạo profile", systemImage: "plus") }
                .buttonStyle(.borderedProminent).tint(accent).controlSize(.large).disabled(model.recovery != nil)
        }.padding(18)
    }

    private var filters: some View {
        HStack {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Tìm tên, email, nhóm hoặc IP", text: $search).textFieldStyle(.plain)
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain)
                }
            }.padding(7).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            Picker("Trạng thái", selection: $status) {
                Text("Mọi trạng thái").tag(nil as Phase?)
                ForEach([Phase.ready, .blocked, .awaitingPin, .checking, .closing, .stopped], id: \.self) { Text($0.title).tag(Optional($0)) }
            }.labelsHidden().fixedSize()
            Picker("Thẻ", selection: $tag) {
                Text("Mọi thẻ").tag("")
                ForEach(tags, id: \.self) { Text($0).tag($0) }
            }.labelsHidden().frame(maxWidth: 135)
            Picker("Sắp xếp", selection: $sort) {
                Text("Mặc định").tag(0)
                Text("Mở gần đây").tag(1)
                Text("Theo tên").tag(2)
                Text("Hạn proxy").tag(3)
            }.labelsHidden().fixedSize()
        }.padding(.horizontal, 18).padding(.bottom, 12)
    }

    @ViewBuilder private var messages: some View {
        if let problem = model.serviceError {
            HStack {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Spacer()
                if model.outdatedWorker { Button("Cập nhật tiến trình nền") { Task { await model.restartWorker() } } }
                else { Button("Kết nối lại") { Task { await model.start() } } }
            }.padding(.horizontal, 18).padding(.bottom, 10)
        }
        if let reason = model.recovery {
            HStack {
                Text(reason).foregroundStyle(.orange)
                Button("Khôi phục…") { model.sheet = .backups }
            }.padding(.horizontal, 18).padding(.bottom, 10)
        }
    }

    private func table(_ rows: [Row]) -> some View {
        Table(rows, selection: $selection) {
            TableColumn("Profile") { r in
                HStack(spacing: 6) {
                    Button { model.run(.favorite, id: r.id) } label: {
                        Image(systemName: r.profile.favorite ? "star.fill" : "star").foregroundStyle(r.profile.favorite ? Color.orange : Color.secondary)
                    }.buttonStyle(.plain).help("Đổi trạng thái yêu thích")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.profile.name).fontWeight(.semibold)
                        Text(r.profile.email.isEmpty ? r.profile.proxy.endpointLabel : r.profile.email)
                            .font(.caption).foregroundStyle(.secondary).truncationMode(.middle)
                    }.lineLimit(1)
                }.padding(.vertical, 5)
            }.width(min: 140, ideal: 210)
            TableColumn("IP ghim") { r in
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.displayedPin.isEmpty ? "Chưa lưu" : r.displayedPin).monospacedDigit()
                    if r.pending {
                        Text("Lần sau · " + (r.profile.pinnedIP.isEmpty ? "Chưa ghim" : r.profile.pinnedIP)).foregroundStyle(.orange).font(.caption)
                    } else {
                        Text([r.profile.geo.countryCode, r.profile.geo.timezone].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary)
                    }
                }.lineLimit(1)
            }.width(min: 105, ideal: 155)
            TableColumn("Lần đo gần nhất") { r in
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.latestMeasurement.isEmpty ? "—" : r.latestMeasurement).monospacedDigit()
                    if !r.latestMeasurement.isEmpty, let date = r.profile.history.first(where: { $0.measured == r.latestMeasurement })?.date ?? r.profile.checkedAt {
                        Text(date.formatted(date: .numeric, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
                    }
                }.lineLimit(1)
            }.width(min: 102, ideal: 134)
            TableColumn("Trạng thái") { r in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Circle().fill(color(r.phase)).frame(width: 7, height: 7)
                        Text(r.phase.title)
                        if r.pending { Image(systemName: "arrow.clockwise").help("Có thay đổi chờ mở lại") }
                    }
                    if let expiry = r.profile.proxy.expiryWarning() { Text(expiry).font(.caption).foregroundStyle(.orange) }
                }
            }.width(min: 96, ideal: 125)
            TableColumn("Thao tác") { r in
                HStack {
                    Button(primaryTitle(r)) { selection = [r.id]; model.run(primary(r), id: r.id) }.disabled(busy(r))
                    Menu { actions(r) } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
                }
            }.width(min: 110, ideal: 128)
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let r = rows.first(where: { ids.contains($0.id) }), ids.count == 1 { actions(r) }
            else if ids.count > 1 { batchButtons(rows.filter { ids.contains($0.id) }) }
        } primaryAction: { ids in
            if ids.count == 1, let r = rows.first(where: { ids.contains($0.id) }), !busy(r) { model.run(primary(r), id: r.id) }
        }
    }

    private func batchTools(_ rows: [Row]) -> some View {
        HStack {
            Text("Đã chọn \(rows.count) profile").font(.headline)
            Spacer()
            batchButtons(rows)
        }.padding(16).disabled(model.batchProgress != nil)
    }
    @ViewBuilder private func batchButtons(_ rows: [Row]) -> some View {
        Button("Kiểm tra IP") { model.batch(.check, rows: rows) }
        Button("Đổi nhóm…") { model.sheet = .group(rows.map(\.id)) }
        Button("Đóng phiên…") { closing = rows.filter { $0.phase != .stopped } }.disabled(rows.allSatisfy { $0.phase == .stopped })
    }
    private func details(_ r: Row) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(r.profile.name).font(.headline).lineLimit(1)
                Spacer()
                Button("Sửa") { model.editor = r.profile }
                Button("Lịch sử") { model.sheet = .history(r.id) }
                Button("Kiểm tra IP") { model.run(.check, id: r.id) }.disabled(busy(r))
                if r.phase != .stopped {
                    Button("Mở lại") { restart = r }.disabled(busy(r))
                    Button(r.phase == .checking ? "Hủy kiểm tra" : "Đóng phiên") { closing = [r] }
                }
                Button("Xóa…", role: .destructive) { deleting = r }.disabled(busy(r))
            }
            Text([r.profile.proxy.endpointLabel, r.profile.tags, r.activeEngine.isEmpty ? r.profile.fingerprint.browser.title : r.activeEngine,
                  "Seed #\(r.profile.fingerprint.seed)", GeoCatalog.resolveEnvironment(for: r.profile).locale]
                .filter { !$0.isEmpty }.joined(separator: "  ·  ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if r.pending {
                Text("IP ghim phiên hiện tại \(r.activeIP.isEmpty ? "chưa có" : r.activeIP). Mở lại để áp dụng cấu hình mới.").foregroundStyle(.orange)
            }
            if !r.message.isEmpty { Text(r.message).lineLimit(3).textSelection(.enabled).foregroundStyle(r.phase == .blocked ? .orange : .secondary) }
            if !r.profile.note.isEmpty { Text(r.profile.note).foregroundStyle(.secondary).lineLimit(2) }
            HStack {
                if let date = r.profile.lastOpenedAt { Text("Mở gần nhất \(date.formatted(date: .numeric, time: .shortened))") }
                Spacer()
                if let usage = model.usages[r.id] {
                    Text("\(size(usage.total)) · Cache \(size(usage.cache))")
                    Button("Dọn cache…") { clear = r }.disabled(r.phase != .stopped || usage.cache == 0 || busy(r))
                }
                Button("Đo dung lượng") { model.run(.diskUsage, id: r.id) }.disabled(busy(r))
            }.font(.caption).foregroundStyle(.secondary)
        }.padding(16)
    }
    private func size(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
    private func primaryTitle(_ r: Row) -> String { r.phase == .awaitingPin ? "Lưu và mở" : r.phase == .blocked ? "Thử lại" : "Mở" }
    private func primary(_ r: Row) -> Action { r.phase == .awaitingPin ? .pin : r.phase == .blocked ? .retry : .open }
    private func busy(_ r: Row) -> Bool { model.working.contains(r.id) || [.checking, .closing].contains(r.phase) }
    private func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }
    @ViewBuilder private func actions(_ r: Row) -> some View {
        Button("Kiểm tra IP") { selection = [r.id]; model.run(.check, id: r.id) }.disabled(busy(r))
        if !r.activeIP.isEmpty { Button("Sao chép IP ghim phiên này (\(r.activeIP))") { copy(r.activeIP) } }
        if !r.profile.pinnedIP.isEmpty && r.activeIP != r.profile.pinnedIP {
            Button("Sao chép IP đã lưu (\(r.profile.pinnedIP))") { copy(r.profile.pinnedIP) }
        }
        if !r.latestMeasurement.isEmpty { Button("Sao chép IP đo được (\(r.latestMeasurement))") { copy(r.latestMeasurement) } }
        Button("Lịch sử kết nối…") { model.sheet = .history(r.id) }
        Divider()
        Button("Sửa profile…") { model.editor = r.profile }
        Button("Nhân bản cài đặt…") { model.editor = r.profile.duplicate() }
        if r.phase != .stopped {
            Button("Mở lại…") { restart = r }.disabled(busy(r))
            Button("Đóng phiên…") { closing = [r] }
        }
        Divider()
        Button("Xóa profile…", role: .destructive) { deleting = r }.disabled(busy(r))
    }
    private func color(_ phase: Phase) -> Color {
        switch phase { case .ready: return accent; case .blocked: return .red; case .checking, .awaitingPin: return .orange; default: return .secondary }
    }
}
