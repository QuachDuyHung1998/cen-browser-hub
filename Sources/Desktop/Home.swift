import SwiftUI
import AppKit
import Core

let accent = Color(red: 0.04, green: 0.52, blue: 0.47)

func countryFlag(_ code: String) -> String {
    let clean = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    guard clean.count == 2, clean.unicodeScalars.allSatisfy({ $0.value >= 65 && $0.value <= 90 }) else { return "" }
    let base: UInt32 = 127397
    var scalars = String.UnicodeScalarView()
    for s in clean.unicodeScalars {
        if let flagScalar = UnicodeScalar(base + s.value) { scalars.append(flagScalar) }
    }
    return String(scalars)
}

func schemeColor(_ scheme: ProxyScheme) -> Color {
    switch scheme {
    case .http: return .blue
    case .https: return .purple
    case .socks5: return .indigo
    case .openVPN: return accent
    }
}

private enum SidebarSection: Hashable {
    case all
    case active
    case favorites
    case attention
    case trash
    case group(String)

    var title: String {
        switch self {
        case .all: return "Tất cả profile"
        case .active: return "Đang mở"
        case .favorites: return "Yêu thích"
        case .attention: return "Cần chú ý"
        case .trash: return "Thùng rác"
        case .group(let name): return name
        }
    }
}

struct Home: View {
    @ObservedObject var model: Dashboard
    @State private var destination: SidebarSection = .all
    @State private var search = ""
    @State private var tag = ""
    @State private var schemeFilter: ProxyScheme?
    @State private var status: Phase?
    @State private var sort = 0
    @State private var selection = Set<UUID>()
    @State private var closing = [Row]()
    @State private var restart: Row?
    @State private var deleting: Row?
    @State private var clear: Row?
    @State private var permanentTrashDelete: Profile?
    @State private var confirmEmptyTrash = false

    private var groups: [String: Int] {
        model.rows.reduce(into: [:]) { counts, row in
            if !row.profile.group.isEmpty { counts[row.profile.group, default: 0] += 1 }
        }
    }
    private var tags: [String] { Set(model.rows.flatMap(\.profile.tagList)).sorted() }
    private var activeRowsCount: Int { model.rows.filter { $0.phase != .stopped }.count }
    private var blockedRowsCount: Int { model.rows.filter { $0.phase == .blocked }.count }
    private var expiringRowsCount: Int { model.rows.filter { $0.profile.proxy.expiryWarning() != nil }.count }
    private var attentionRowsCount: Int {
        model.rows.filter { $0.phase == .blocked || $0.profile.proxy.expiryWarning() != nil }.count
    }

    private var visible: [Row] {
        let filtered = model.rows.filter { r in
            let p = r.profile
            let matchesDest: Bool
            switch destination {
            case .all: matchesDest = true
            case .active: matchesDest = r.phase != .stopped
            case .favorites: matchesDest = p.favorite
            case .attention: matchesDest = r.phase == .blocked || p.proxy.expiryWarning() != nil
            case .trash: matchesDest = false
            case .group(let g): matchesDest = p.group == g
            }
            guard matchesDest else { return false }
            guard schemeFilter == nil || p.proxy.scheme == schemeFilter else { return false }
            guard tag.isEmpty || p.tagList.contains(tag) else { return false }
            guard status == nil || status == r.phase else { return false }
            guard !search.isEmpty else { return true }
            return [p.name, p.email, p.group, p.tags, p.note, p.proxy.endpointLabel, p.proxy.username,
                    p.pinnedIP, p.lastIP, r.activeIP, r.measured, p.geo.countryCode, p.geo.timezone, p.expectedCountry]
                .contains { $0.localizedStandardContains(search) }
        }
        switch sort {
        case 1: return filtered.sorted { ($0.profile.lastOpenedAt ?? .distantPast) > ($1.profile.lastOpenedAt ?? .distantPast) }
        case 2: return filtered.sorted { $0.profile.name.localizedStandardCompare($1.profile.name) == .orderedAscending }
        case 3: return filtered.sorted { ($0.profile.proxy.expiresAt ?? .distantFuture) < ($1.profile.proxy.expiresAt ?? .distantFuture) }
        case 4: return filtered.sorted { $0.profile.group.localizedStandardCompare($1.profile.group) == .orderedAscending }
        default: return filtered
        }
    }

    private var visibleTrash: [Profile] {
        guard !search.isEmpty else { return model.trashed }
        return model.trashed.filter { p in
            [p.name, p.email, p.group, p.tags, p.proxy.endpointLabel, p.pinnedIP]
                .contains { $0.localizedStandardContains(search) }
        }
    }

    var body: some View {
        let rows = visible
        let chosen = rows.filter { selection.contains($0.id) }
        NavigationSplitView {
            sidebar
        } detail: {
            VStack(alignment: .leading, spacing: 0) {
                header(destination == .trash ? visibleTrash.count : rows.count)
                if destination != .trash {
                    summaryCards
                }
                filters
                messages
                Divider()
                if destination == .trash {
                    trashContent
                } else if rows.isEmpty {
                    emptyState
                } else {
                    table(rows)
                    if !chosen.isEmpty {
                        Divider()
                        if chosen.count == 1, let row = chosen.first { details(row) }
                        else { batchTools(chosen) }
                    }
                }
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .sheet(item: $model.editor) { profile in
            let existingRow = model.rows.first { $0.id == profile.id }
            Editor(model: model, initial: profile, isNew: existingRow == nil,
                   isRunning: existingRow != nil && existingRow?.phase != .stopped,
                   onSaved: {
                if destination == .trash || !visible.contains(where: { $0.id == profile.id }) { resetFilters() }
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
        .confirmationDialog("Đóng \(closing.count) phiên đang hoạt động?", isPresented: Binding(get: { !closing.isEmpty }, set: { if !$0 { closing = [] } }),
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
        } message: { Text("Các tab và lượt tải đang chạy của \($0.profile.name) sẽ đóng trước khi mở lại với cấu hình mới.") }
        .confirmationDialog("Dọn cache của profile?", isPresented: exists($clear), titleVisibility: .visible, presenting: clear) { row in
            Button("Dọn cache", role: .destructive) { model.run(.clearCache, id: row.id) }
            Button("Hủy", role: .cancel) {}
        } message: { Text("Chỉ xóa cache trình duyệt của \($0.profile.name). Giữ nguyên cookie, phiên đăng nhập và tệp tải xuống.") }
        .confirmationDialog("Xóa profile “\(deleting?.profile.name ?? "")”?", isPresented: exists($deleting), titleVisibility: .visible, presenting: deleting) { row in
            Button("Chuyển vào Thùng rác (Có thể khôi phục)") { model.moveToTrash(ids: [row.id]) }
            Button("Xóa vĩnh viễn kèm dữ liệu trình duyệt", role: .destructive) { model.delete(id: row.id, removeData: true) }
            Button("Chỉ xóa cấu hình (giữ dữ liệu trên ổ đĩa)") { model.delete(id: row.id, removeData: false) }
            Button("Hủy", role: .cancel) {}
        } message: { _ in Text("Chuyển vào Thùng rác giữ nguyên cookie, cấu hình và mật khẩu để khôi phục bất kỳ lúc nào. Xóa vĩnh viễn sẽ gỡ bỏ không thể hoàn tác.") }
        .confirmationDialog("Xóa vĩnh viễn “\(permanentTrashDelete?.name ?? "")”?", isPresented: exists($permanentTrashDelete),
                            titleVisibility: .visible, presenting: permanentTrashDelete) { item in
            Button("Xóa vĩnh viễn và dọn dữ liệu", role: .destructive) { model.run(.deleteTrash, id: item.id) }
            Button("Hủy", role: .cancel) {}
        } message: { _ in Text("Toàn bộ dữ liệu trình duyệt và mật khẩu Keychain của profile này sẽ bị xóa vĩnh viễn.") }
        .confirmationDialog("Dọn sạch \(model.trashed.count) profile trong Thùng rác?", isPresented: $confirmEmptyTrash, titleVisibility: .visible) {
            Button("Dọn sạch Thùng rác", role: .destructive) {
                Task {
                    do { try await model.perform(Request(.emptyTrash)) }
                    catch { model.alert = error.localizedDescription }
                }
            }
            Button("Hủy", role: .cancel) {}
        } message: { Text("Thao tác này xóa vĩnh viễn toàn bộ cấu hình, mật khẩu và dữ liệu trình duyệt trong Thùng rác.") }
    }

    private func exists<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    private func resetFilters() {
        if destination == .trash { destination = .all }
        tag = ""; schemeFilter = nil; status = nil; search = ""
    }

    private var sidebar: some View {
        let counts = groups
        let enabledExtCount = model.globalExtensions.filter(\.enabled).count
        return List {
            Section("Không gian làm việc") {
                sidebarNav(.all, "square.grid.2x2.fill", accent, model.rows.count)
                sidebarNav(.active, "bolt.circle.fill", activeRowsCount > 0 ? .green : .secondary, activeRowsCount)
                sidebarNav(.favorites, "star.fill", .orange, model.rows.filter(\.profile.favorite).count)
                sidebarNav(.attention, "exclamationmark.shield.fill", attentionRowsCount > 0 ? .red : .secondary, attentionRowsCount)
                sidebarNav(.trash, "trash", .secondary, model.trashed.count)
            }
            if !counts.isEmpty {
                Section("Nhóm Profile") {
                    ForEach(counts.keys.sorted(), id: \.self) { title in
                        sidebarNav(.group(title), "folder.fill", accent.opacity(0.85), counts[title] ?? 0)
                    }
                }
            }
            Section("Công cụ & Hệ thống") {
                sidebarAction("Thư viện Proxy", "network", badge: model.proxies.isEmpty ? nil : String(model.proxies.count)) {
                    model.sheet = .proxies
                }
                sidebarAction("Tiện ích mở rộng", "puzzlepiece.extension.fill", badge: enabledExtCount > 0 ? String(enabledExtCount) : nil) {
                    model.sheet = .extensions
                }
                sidebarAction("Tự động hóa API", "terminal.fill",
                              badge: model.automationStatus.listeningPort != nil ? "ON" : nil,
                              badgeColor: .green) {
                    model.sheet = .automation
                }
                sidebarAction("Sao lưu & Dọn dẹp", "externaldrive.fill.badge.checkmark") {
                    model.sheet = .backups
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("Cen Browser Hub")
        .navigationSplitViewColumnWidth(min: 220, ideal: 240, max: 290)
    }

    private func sidebarNav(_ target: SidebarSection, _ icon: String, _ tint: Color, _ count: Int) -> some View {
        let active = destination == target
        return Button {
            destination = target
            selection.removeAll()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: icon).foregroundStyle(active ? accent : tint).frame(width: 16)
                Text(target.title).fontWeight(active ? .semibold : .regular).lineLimit(1)
                Spacer(minLength: 4)
                if count > 0 || target == .all {
                    Text(verbatim: "\(count)")
                        .font(.caption.monospacedDigit().weight(.medium))
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(active ? accent.opacity(0.2) : Color.secondary.opacity(0.12), in: Capsule())
                        .foregroundStyle(active ? accent : .secondary)
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(active ? accent.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func sidebarAction(_ title: String, _ icon: String, badge: String? = nil, badgeColor: Color = .secondary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon).foregroundStyle(.secondary).frame(width: 16)
                Text(title).lineLimit(1)
                Spacer(minLength: 4)
                if let badge {
                    Text(verbatim: badge)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(badgeColor.opacity(0.16), in: Capsule())
                        .foregroundStyle(badgeColor)
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func header(_ count: Int) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 10) {
                    Text(destination.title).font(.title2.weight(.bold)).lineLimit(1)
                    Text(verbatim: "\(count)")
                        .font(.callout.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 9).padding(.vertical, 2)
                        .background(accent.opacity(0.14), in: Capsule())
                        .foregroundStyle(accent)
                }
                HStack(spacing: 8) {
                    HStack(spacing: 5) {
                        Image(systemName: model.antidetectAvailable ? "checkmark.shield.fill" : "globe")
                        Text(model.antidetectName ?? "Google Chrome (Đồng bộ IP)")
                            .lineLimit(1)
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(model.antidetectAvailable ? accent : .secondary)

                    if let apiPort = model.automationStatus.listeningPort {
                        Text("·").foregroundStyle(.tertiary)
                        Button { model.sheet = .automation } label: {
                            Label("Local API 127.0.0.1:\(String(apiPort))", systemImage: "bolt.horizontal.circle.fill")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.green)
                        }.buttonStyle(.plain)
                    }
                    if let progress = model.batchProgress {
                        Text("·").foregroundStyle(.tertiary)
                        ProgressView().controlSize(.small)
                        Text(verbatim: "Đang xử lý \(progress)").font(.caption.monospacedDigit()).foregroundStyle(.orange)
                    }
                }
            }
            Spacer()
            if destination == .trash {
                Button(role: .destructive) { confirmEmptyTrash = true } label: {
                    Label("Dọn sạch Thùng rác", systemImage: "trash.slash")
                }
                .controlSize(.large)
                .disabled(model.trashed.isEmpty)
            } else {
                Menu {
                    Button { model.arrangeWindows(.grid) } label: { Label("Chia lưới đều màn hình", systemImage: "square.grid.2x2") }
                        .disabled(activeRowsCount == 0)
                    Button { model.arrangeWindows(.cascade) } label: { Label("Xếp tầng các cửa sổ", systemImage: "macwindow.on.rectangle") }
                        .disabled(activeRowsCount == 0)
                    Divider()
                    Button(role: .destructive) { closing = model.rows.filter { $0.phase != .stopped } } label: {
                        Label("Đóng tất cả phiên (\(activeRowsCount))", systemImage: "xmark.circle")
                    }
                    .disabled(activeRowsCount == 0)
                } label: {
                    Label("Cửa sổ", systemImage: "uiwindow.split.2x1")
                }
                .controlSize(.large)
                .fixedSize()

                Menu {
                    Button("Nhập JSON hoặc CSV…") { model.importFromDisk() }
                    Button("Xuất cấu hình JSON…") { model.exportToDisk() }.disabled(model.rows.isEmpty)
                    Divider()
                    Button("Sao lưu mã hóa AES-256 & Dọn dữ liệu…") { model.sheet = .backups }
                    Divider()
                    Button("Cập nhật ứng dụng…") { model.sheet = .updates }
                } label: {
                    Label("Sao lưu", systemImage: "externaldrive.badge.shield")
                }
                .controlSize(.large)
                .fixedSize()

                Button { model.editor = model.newProfile() } label: {
                    Label("Tạo profile", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .tint(accent)
                .controlSize(.large)
                .disabled(model.recovery != nil)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 10)
    }

    private var summaryCards: some View {
        HStack(spacing: 10) {
            metricCard("Tổng hồ sơ", "\(model.rows.count)", "rectangle.stack.fill", accent,
                       selected: destination == .all && status == nil) {
                destination = .all; status = nil
            }
            metricCard("Đang mở", "\(activeRowsCount)", "bolt.fill", .green,
                       selected: destination == .active) {
                destination = destination == .active ? .all : .active; status = nil
            }
            metricCard("Cần kiểm tra", "\(blockedRowsCount)", "exclamationmark.triangle.fill",
                       blockedRowsCount > 0 ? .red : .secondary,
                       selected: status == .blocked) {
                status = status == .blocked ? nil : .blocked
            }
            metricCard("Hạn Proxy", "\(expiringRowsCount)", "calendar.badge.exclamationmark",
                       expiringRowsCount > 0 ? .orange : .secondary,
                       selected: destination == .attention) {
                destination = destination == .attention ? .all : .attention; status = nil
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
    }

    private func metricCard(_ title: String, _ value: String, _ icon: String, _ tint: Color,
                            selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 28, height: 28)
                    .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))
                VStack(alignment: .leading, spacing: 1) {
                    Text(value).font(.headline.monospacedDigit())
                    Text(title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(selected ? tint.opacity(0.1) : Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? tint.opacity(0.45) : Color.secondary.opacity(0.15), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var filters: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(destination == .trash ? "Tìm trong thùng rác…" : "Tìm tên, email, ghi chú, proxy, IP hoặc quốc gia…", text: $search)
                    .textFieldStyle(.plain)
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.18), lineWidth: 1))

            if destination != .trash {
                Picker("Giao thức", selection: $schemeFilter) {
                    Text("Mọi kết nối").tag(nil as ProxyScheme?)
                    ForEach([ProxyScheme.http, .https, .socks5, .openVPN], id: \.self) {
                        Text($0.title).tag(Optional($0))
                    }
                }.labelsHidden().fixedSize()

                Picker("Trạng thái", selection: $status) {
                    Text("Mọi trạng thái").tag(nil as Phase?)
                    ForEach([Phase.ready, .blocked, .awaitingPin, .checking, .closing, .stopped], id: \.self) {
                        Text($0.title).tag(Optional($0))
                    }
                }.labelsHidden().fixedSize()

                Picker("Thẻ", selection: $tag) {
                    Text("Mọi thẻ").tag("")
                    ForEach(tags, id: \.self) { Text($0).tag($0) }
                }.labelsHidden().frame(maxWidth: 130)

                Picker("Sắp xếp", selection: $sort) {
                    Text("Thứ tự lưu").tag(0)
                    Text("Mở gần đây").tag(1)
                    Text("Tên A → Z").tag(2)
                    Text("Hạn proxy").tag(3)
                    Text("Theo nhóm").tag(4)
                }.labelsHidden().fixedSize()
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }

    @ViewBuilder private var messages: some View {
        if let problem = model.serviceError {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(problem).font(.callout)
                Spacer()
                if model.outdatedWorker {
                    Button("Cập nhật tiến trình nền") { Task { await model.restartWorker() } }
                        .buttonStyle(.borderedProminent).tint(.orange)
                } else {
                    Button("Kết nối lại") { Task { await model.start() } }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 20).padding(.bottom, 10)
        }
        if let reason = model.recovery {
            HStack(spacing: 10) {
                Image(systemName: "wrench.and.screwdriver.fill").foregroundStyle(.orange)
                Text(reason).font(.callout)
                Spacer()
                Button("Khôi phục ngay…") { model.sheet = .backups }
                    .buttonStyle(.borderedProminent).tint(.orange)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 20).padding(.bottom, 10)
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(model.rows.isEmpty ? "Chưa có profile nào" : "Không khớp bộ lọc hiện tại", systemImage: "rectangle.stack.badge.person.crop")
        } description: {
            Text(model.rows.isEmpty
                 ? "Tạo profile trình duyệt đầu tiên với HTTP, HTTPS, SOCKS5 hoặc OpenVPN, hoặc nhập từ tệp JSON/CSV."
                 : "Thử xóa từ khóa tìm kiếm hoặc đặt lại bộ lọc trạng thái và thẻ.")
        } actions: {
            if model.rows.isEmpty {
                HStack(spacing: 10) {
                    Button("Tạo profile mới") { model.editor = model.newProfile() }
                        .buttonStyle(.borderedProminent).tint(accent)
                    Button("Nhập từ tệp…") { model.importFromDisk() }
                }
            } else {
                Button("Đặt lại bộ lọc") { resetFilters() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var trashContent: some View {
        let items = visibleTrash
        return Group {
            if items.isEmpty {
                ContentUnavailableView {
                    Label("Thùng rác trống", systemImage: "trash")
                } description: {
                    Text("Các profile được chuyển vào Thùng rác sẽ giữ nguyên cookie, mật khẩu và cấu hình để bạn khôi phục khi cần.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(items) { item in
                    HStack(spacing: 12) {
                        profileBadge(item)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text(item.name).font(.headline)
                                if !item.group.isEmpty {
                                    Text(item.group).font(.caption2.weight(.medium))
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(Color.secondary.opacity(0.14), in: Capsule())
                                }
                            }
                            Text([item.proxy.endpointLabel, item.pinnedIP.isEmpty ? nil : "IP \(item.pinnedIP)",
                                  item.deletedAt.map { "Xóa lúc \($0.formatted(date: .numeric, time: .shortened))" }]
                                .compactMap { $0 }.joined(separator: "  ·  "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Khôi phục") { model.run(.restoreTrash, id: item.id) }
                            .buttonStyle(.borderedProminent).tint(accent)
                        Button(role: .destructive) { permanentTrashDelete = item } label: {
                            Image(systemName: "trash")
                        }
                        .help("Xóa vĩnh viễn")
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func profileBadge(_ p: Profile) -> some View {
        let initial = String((p.name.trimmingCharacters(in: .whitespaces).first ?? "P")).uppercased()
        let hue = Double(abs((p.group.isEmpty ? p.name : p.group).hashValue) % 360) / 360.0
        let bg = Color(hue: hue, saturation: 0.55, brightness: 0.78)
        return Text(initial)
            .font(.system(size: 13, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(bg.gradient, in: RoundedRectangle(cornerRadius: 7))
    }

    private func table(_ rows: [Row]) -> some View {
        Table(rows, selection: $selection) {
            TableColumn("Profile") { r in
                HStack(spacing: 8) {
                    Button { model.run(.favorite, id: r.id) } label: {
                        Image(systemName: r.profile.favorite ? "star.fill" : "star")
                            .foregroundStyle(r.profile.favorite ? Color.orange : Color.secondary.opacity(0.6))
                    }
                    .buttonStyle(.plain)
                    .help("Đánh dấu yêu thích")

                    profileBadge(r.profile)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(r.profile.name).fontWeight(.semibold).lineLimit(1)
                            if !r.profile.group.isEmpty {
                                Text(r.profile.group)
                                    .font(.system(size: 10, weight: .medium))
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(accent.opacity(0.12), in: Capsule())
                                    .foregroundStyle(accent)
                            }
                        }
                        HStack(spacing: 4) {
                            if !r.profile.email.isEmpty {
                                Text(r.profile.email).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            } else if !r.profile.tagList.isEmpty {
                                ForEach(r.profile.tagList.prefix(3), id: \.self) { t in
                                    Text("#\(t)").font(.caption2).foregroundStyle(.secondary)
                                }
                            } else if !r.profile.note.isEmpty {
                                Text(r.profile.note).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                            } else {
                                Text(verbatim: "Seed #\(r.profile.fingerprint.seed)").font(.caption2).foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }.width(min: 185, ideal: 255)

            TableColumn("Kết nối") { r in
                let c = r.profile.proxy
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(c.scheme.title)
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 6).padding(.vertical, 1.5)
                            .background(schemeColor(c.scheme).opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                            .foregroundStyle(schemeColor(c.scheme))
                        Text(verbatim: c.scheme == .openVPN
                             ? (c.ovpnPath.isEmpty ? "Chọn lại .ovpn" : URL(fileURLWithPath: c.ovpnPath).lastPathComponent)
                             : "\(c.host):\(c.port)")
                            .font(.callout.monospacedDigit())
                            .truncationMode(.middle)
                            .lineLimit(1)
                    }
                    if let expiry = c.expiryWarning() {
                        Label(expiry, systemImage: "clock.badge.exclamationmark")
                            .font(.caption2).foregroundStyle(.orange)
                    } else if !c.username.isEmpty {
                        Text("Tài khoản: \(c.username)").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }.width(min: 135, ideal: 185)

            TableColumn("IP & Vị trí") { r in
                let p = r.profile
                let flag = countryFlag(p.geo.countryCode)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        if p.ipMode == .rotating {
                            Text(r.latestMeasurement.isEmpty ? "IP xoay" : r.latestMeasurement)
                                .font(.callout.monospacedDigit())
                            Text(p.expectedCountry.isEmpty ? "Xoay" : "Khóa \(p.expectedCountry)")
                                .font(.system(size: 9.5, weight: .semibold))
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Color.blue.opacity(0.14), in: Capsule())
                                .foregroundStyle(.blue)
                        } else {
                            Text(r.displayedPin.isEmpty ? (r.latestMeasurement.isEmpty ? "Chưa ghim" : r.latestMeasurement) : r.displayedPin)
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(r.displayedPin.isEmpty ? .secondary : .primary)
                            if p.ipMode == .autoPin && r.displayedPin.isEmpty {
                                Text("Tự ghim")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(accent.opacity(0.14), in: Capsule())
                                    .foregroundStyle(accent)
                            }
                        }
                    }
                    if r.pending {
                        Text("Chờ mở lại · " + (p.ipMode == .rotating ? "IP xoay" : (p.pinnedIP.isEmpty ? "Chưa ghim" : p.pinnedIP)))
                            .foregroundStyle(.orange).font(.caption2)
                    } else if !p.geo.countryCode.isEmpty || !p.geo.timezone.isEmpty {
                        Text([flag.isEmpty ? p.geo.countryCode : "\(flag) \(p.geo.countryCode)", p.geo.timezone]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    } else if let checked = p.checkedAt {
                        Text("Đo \(checked.formatted(date: .numeric, time: .shortened))")
                            .font(.caption2).foregroundStyle(.tertiary)
                    }
                }
            }.width(min: 135, ideal: 180)

            TableColumn("Trạng thái") { r in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Circle().fill(color(r.phase)).frame(width: 7, height: 7)
                        Text(r.phase.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(color(r.phase))
                        if r.pending {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.caption2).foregroundStyle(.orange)
                                .help("Cấu hình đã sửa — mở lại để áp dụng")
                        }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(color(r.phase).opacity(0.12), in: Capsule())

                    if let opened = r.profile.lastOpenedAt {
                        Text(opened.formatted(date: .numeric, time: .shortened))
                            .font(.caption2).foregroundStyle(.tertiary)
                    }
                }
            }.width(min: 112, ideal: 136)

            TableColumn("Thao tác") { r in
                HStack(spacing: 6) {
                    if r.phase == .ready {
                        Button("Hiện") { selection = [r.id]; model.run(.open, id: r.id) }
                            .controlSize(.small)
                            .disabled(busy(r))
                        Button {
                            closing = [r]
                        } label: {
                            Image(systemName: "stop.circle")
                                .foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
                        .help("Đóng phiên")
                    } else {
                        Button(primaryTitle(r)) { selection = [r.id]; model.run(primary(r), id: r.id) }
                            .buttonStyle(.borderedProminent)
                            .tint(r.phase == .blocked ? .orange : accent)
                            .controlSize(.small)
                            .disabled(busy(r))
                    }

                    Button {
                        selection = [r.id]
                        model.sheet = .cookies(r.id)
                    } label: {
                        Image(systemName: "birthday.cake")
                    }
                    .buttonStyle(.borderless)
                    .help("Quản lý Cookie")

                    Menu { actions(r) } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                }
            }.width(min: 136, ideal: 158)
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let r = rows.first(where: { ids.contains($0.id) }), ids.count == 1 { actions(r) }
            else if ids.count > 1 { batchButtons(rows.filter { ids.contains($0.id) }) }
        } primaryAction: { ids in
            if ids.count == 1, let r = rows.first(where: { ids.contains($0.id) }), !busy(r) {
                model.run(primary(r), id: r.id)
            }
        }
    }

    private func batchTools(_ rows: [Row]) -> some View {
        HStack(spacing: 10) {
            Label("Đã chọn \(rows.count) profile", systemImage: "checkmark.circle.fill")
                .font(.headline)
                .foregroundStyle(accent)
            Spacer()
            batchButtons(rows)
        }
        .padding(.horizontal, 20).padding(.vertical, 13)
        .background(Color(nsColor: .controlBackgroundColor))
        .disabled(model.batchProgress != nil)
    }

    @ViewBuilder private func batchButtons(_ rows: [Row]) -> some View {
        Button("Mở phiên") { model.batch(.open, rows: rows.filter { $0.phase != .ready }) }
            .buttonStyle(.borderedProminent).tint(accent)
            .disabled(rows.allSatisfy { $0.phase == .ready })
        Button("Kiểm tra IP") { model.batch(.check, rows: rows) }
        if rows.filter({ $0.phase == .ready }).count >= 2 {
            Button("Chia lưới cửa sổ") { model.arrangeWindows(.grid, ids: rows.map(\.id)) }
        }
        if !model.proxies.isEmpty {
            Button("Gán Proxy…") { model.sheet = .assignProxy(rows.map(\.id)) }
        }
        Button("Đổi nhóm…") { model.sheet = .group(rows.map(\.id)) }
        Button("Gắn thẻ…") { model.sheet = .tags(rows.map(\.id)) }
        Button("Đóng phiên…") { closing = rows.filter { $0.phase != .stopped } }
            .disabled(rows.allSatisfy { $0.phase == .stopped })
        Button("Thùng rác", role: .destructive) { model.moveToTrash(ids: rows.map(\.id)) }
    }

    private func details(_ r: Row) -> some View {
        let p = r.profile
        let env = GeoCatalog.resolveEnvironment(for: p)
        let extCount = p.extensions.count + model.globalExtensions.filter(\.enabled).count
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                profileBadge(p)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 8) {
                        Text(p.name).font(.headline).lineLimit(1)
                        Text(p.ipMode.shortTitle)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6).padding(.vertical, 1.5)
                            .background(accent.opacity(0.14), in: Capsule())
                            .foregroundStyle(accent)
                    }
                    if !p.note.isEmpty {
                        Text(p.note).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                Group {
                    Button { model.editor = p } label: { Label("Sửa", systemImage: "slider.horizontal.3") }
                    Button { model.sheet = .cookies(r.id) } label: { Label("Cookies", systemImage: "birthday.cake") }
                        .disabled(busy(r))
                    Button { model.run(.openDiagnostics, id: r.id) } label: { Label("Chẩn đoán", systemImage: "waveform.path.ecg.rectangle") }
                        .disabled(busy(r))
                    Button { model.run(.check, id: r.id) } label: { Label("Kiểm tra IP", systemImage: "location.magnifyingglass") }
                        .disabled(busy(r))
                    Button { model.sheet = .history(r.id) } label: { Label("Lịch sử", systemImage: "clock.arrow.circlepath") }
                    if r.phase != .stopped {
                        Button("Mở lại") { restart = r }.disabled(busy(r))
                        Button(r.phase == .checking ? "Hủy" : "Đóng") { closing = [r] }
                    }
                    Button(role: .destructive) { deleting = r } label: { Image(systemName: "trash") }
                        .disabled(busy(r))
                        .help("Xóa hoặc chuyển vào Thùng rác")
                }
                .controlSize(.small)
            }

            HStack(spacing: 10) {
                inspectorChip("network", p.proxy.endpointLabel)
                inspectorChip("cpu", "\(r.activeEngine.isEmpty ? p.fingerprint.browser.title : r.activeEngine) · Seed #\(String(p.fingerprint.seed))")
                inspectorChip("globe", "\(env.locale)\(env.timezone.isEmpty ? "" : " · \(env.timezone)")")
                if extCount > 0 {
                    inspectorChip("puzzlepiece.extension", "\(String(extCount)) tiện ích")
                }
                Spacer()
                if let usage = model.usages[r.id] {
                    Text("\(size(usage.total)) (Cache \(size(usage.cache)))")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Button("Dọn cache…") { clear = r }
                        .controlSize(.small)
                        .disabled(r.phase != .stopped || usage.cache == 0 || busy(r))
                }
                Button("Đo dung lượng") { model.run(.diskUsage, id: r.id) }
                    .controlSize(.small)
                    .disabled(busy(r))
            }

            if r.pending {
                Label("Phiên đang dùng cấu hình cũ (IP \(r.activeIP.isEmpty ? "chưa ghim" : r.activeIP)). Bấm Mở lại để áp dụng thay đổi mới.",
                      systemImage: "arrow.triangle.2.circlepath.circle")
                    .font(.caption).foregroundStyle(.orange)
            }
            if !r.message.isEmpty {
                Label(r.message, systemImage: r.phase == .blocked ? "exclamationmark.octagon.fill" : "info.circle")
                    .font(.caption)
                    .lineLimit(2)
                    .textSelection(.enabled)
                    .foregroundStyle(r.phase == .blocked ? .red : .secondary)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func inspectorChip(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).foregroundStyle(.secondary)
            Text(text).lineLimit(1)
        }
        .font(.caption)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
    }

    private func size(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
    private func primaryTitle(_ r: Row) -> String { r.phase == .awaitingPin ? "Lưu & Mở" : r.phase == .blocked ? "Thử lại" : "Mở" }
    private func primary(_ r: Row) -> Action { r.phase == .awaitingPin ? .pin : r.phase == .blocked ? .retry : .open }
    private func busy(_ r: Row) -> Bool { model.working.contains(r.id) || [.checking, .closing].contains(r.phase) }
    private func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    @ViewBuilder private func actions(_ r: Row) -> some View {
        Button(r.phase == .ready ? "Đưa cửa sổ lên trước" : primaryTitle(r)) {
            selection = [r.id]
            model.run(primary(r), id: r.id)
        }.disabled(busy(r))
        Button("Kiểm tra IP") { selection = [r.id]; model.run(.check, id: r.id) }.disabled(busy(r))
        Button("Chẩn đoán vân tay & Môi trường") { selection = [r.id]; model.run(.openDiagnostics, id: r.id) }.disabled(busy(r))
        Button("Quản lý Cookie (JSON / Netscape)…") { selection = [r.id]; model.sheet = .cookies(r.id) }.disabled(busy(r))
        Divider()
        if !r.activeIP.isEmpty { Button("Sao chép IP phiên này (\(r.activeIP))") { copy(r.activeIP) } }
        if !r.profile.pinnedIP.isEmpty && r.activeIP != r.profile.pinnedIP {
            Button("Sao chép IP đã ghim (\(r.profile.pinnedIP))") { copy(r.profile.pinnedIP) }
        }
        if !r.latestMeasurement.isEmpty { Button("Sao chép IP đo gần nhất (\(r.latestMeasurement))") { copy(r.latestMeasurement) } }
        Button("Lịch sử kết nối…") { model.sheet = .history(r.id) }
        Divider()
        Button("Sửa cấu hình profile…") { model.editor = r.profile }
        Button("Nhân bản profile…") {
            var dup = r.profile.duplicate()
            dup.proxy.remember = true
            model.editor = dup
        }
        if !model.proxies.isEmpty {
            Button("Gán Proxy từ thư viện…") { model.sheet = .assignProxy([r.id]) }
        }
        if r.phase != .stopped {
            Divider()
            Button("Mở lại để áp dụng cấu hình…") { restart = r }.disabled(busy(r))
            Button("Đóng phiên…") { closing = [r] }
        }
        Divider()
        Button("Chuyển vào Thùng rác") { model.moveToTrash(ids: [r.id]) }.disabled(busy(r))
        Button("Xóa tùy chọn…", role: .destructive) { deleting = r }.disabled(busy(r))
    }

    private func color(_ phase: Phase) -> Color {
        switch phase {
        case .ready: return accent
        case .blocked: return .red
        case .checking, .awaitingPin: return .orange
        default: return .secondary
        }
    }
}
