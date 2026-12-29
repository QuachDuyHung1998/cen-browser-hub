import Foundation
import Security
import Core

@MainActor final class Storage {
    struct Image: Codable {
        var profiles = [Profile]()
        var secrets = [UUID: UUID]()
        var proxies: [ProxyEntry]?
    }
    private var image: Image
    private var temporary = [UUID: String]()
    private let file: URL
    var profiles: [Profile] { image.profiles }
    var proxies: [ProxyEntry] { image.proxies ?? [] }
    private(set) var recovery: String?
    private(set) var backups = [BackupInfo]()
    private var backupDirectory: URL { file.deletingLastPathComponent().appendingPathComponent("Backups") }
    private func backupFile(_ id: UUID) -> URL { backupDirectory.appendingPathComponent(id.uuidString + ".json") }

    init(root: URL = Paths.root) throws {
        try Paths.privateDirectory(root)
        file = root.appendingPathComponent("profiles.json")
        image = Image()
        if FileManager.default.fileExists(atPath: file.path) {
            do { image = try Self.decode(Data(contentsOf: file)) }
            catch { recovery = "Không đọc được profiles.json. Chọn bản tự lưu để khôi phục hoặc nhập bản sao lưu JSON. Tệp lỗi sẽ được giữ riêng." }
        }
        if let files = try? FileManager.default.contentsOfDirectory(at: backupDirectory, includingPropertiesForKeys: [.contentModificationDateKey]) {
            backups = files.compactMap { url -> BackupInfo? in
                guard url.pathExtension == "json", let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                      let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return nil }
                return BackupInfo(id: id, date: date)
            }.sorted { $0.date > $1.date }
        }
        if !FileManager.default.fileExists(atPath: file.path), !backups.isEmpty {
            recovery = "Thiếu profiles.json. Chọn bản tự lưu để khôi phục hoặc nhập bản sao lưu."
        }
    }
    private static func decode(_ data: Data) throws -> Image {
        let value = try JSONDecoder().decode(Image.self, from: data)
        var seen = Set<UUID>()
        for profile in value.profiles {
            guard seen.insert(profile.id).inserted,
                  profile.proxy.scheme == .openVPN || (1...65535).contains(profile.proxy.port)
            else { throw Problem("Cấu hình profile bị lỗi.") }
        }
        return value
    }

    private func snapshot(_ contents: Data) throws {
        try Paths.privateDirectory(backupDirectory)
        let info = BackupInfo(id: UUID(), date: Date())
        try contents.write(to: backupFile(info.id), options: .atomic)
        backups.insert(info, at: 0)
        while backups.count > 5 {
            let old = backups.removeLast()
            try? FileManager.default.removeItem(at: backupFile(old.id))
        }
    }

    // Only configuration edits rotate snapshots. IP polling must not evict a useful backup.
    private func commit(_ next: Image, editing: Bool = true, restoring: Bool = false) throws {
        let encoded = try JSONEncoder().encode(next)
        if let recovery {
            guard restoring else { throw Problem(recovery) }
            if FileManager.default.fileExists(atPath: file.path) {
                let copy = file.deletingLastPathComponent().appendingPathComponent("profiles-unreadable-\(UUID()).json")
                try FileManager.default.copyItem(at: file, to: copy)
            }
        } else if editing && backups.isEmpty && (!profiles.isEmpty || !proxies.isEmpty) {
            // Preserve the pre-upgrade configuration on the first edit.
            try snapshot(JSONEncoder().encode(image))
        }
        if editing { try snapshot(encoded) }
        do { try encoded.write(to: file, options: .atomic) }
        catch {
            if editing, let failed = backups.first {
                backups.removeFirst()
                try? FileManager.default.removeItem(at: backupFile(failed.id))
            }
            throw error
        }
        image = next
        recovery = nil
    }

    func restore(_ id: UUID) throws {
        guard backups.contains(where: { $0.id == id }) else { throw Problem("Bản tự lưu không còn tồn tại.") }
        var next = try Self.decode(Data(contentsOf: backupFile(id)))
        for i in next.profiles.indices { next.profiles[i].revision = UUID() }
        try commit(next, restoring: true)
        temporary.removeAll()
    }

    func setGroup(_ ids: [UUID], group: String) throws {
        guard group.utf8.count < 1024 else { throw Problem("Tên nhóm quá dài.") }
        let selected = Set(ids)
        var next = image
        guard !selected.isEmpty, selected.isSubset(of: Set(profiles.map(\.id))) else { throw Problem("Danh sách profile đã thay đổi.") }
        for i in next.profiles.indices where selected.contains(next.profiles[i].id) {
            next.profiles[i].group = group.trimmingCharacters(in: .whitespacesAndNewlines)
            next.profiles[i].revision = UUID()
        }
        try commit(next)
    }

    func update(_ id: UUID, editing: Bool = false, _ change: (inout Profile) -> Void) throws {
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { throw Problem("Profile không tồn tại.") }
        var next = image
        change(&next.profiles[i])
        if editing { next.profiles[i].revision = UUID() }
        try commit(next, editing: editing)
    }

    func manageProxy(_ entry: ProxyEntry, remove: Bool) throws {
        var next = image
        var list = proxies.filter { $0.id != entry.id }
        if !remove {
            var p = Profile()
            p.name = "Proxy"
            p.proxy = entry.config
            p.proxy.remember = false
            try p.validate()
            guard p.proxy.scheme != .openVPN, !list.contains(where: { $0.config.hasSameEndpoint(as: p.proxy) }) else {
                throw Problem("Máy chủ và tài khoản đã có trong thư viện hoặc không phải proxy HTTP/HTTPS.")
            }
            var saved = entry
            saved.config = p.proxy
            list.append(saved)
            for i in next.profiles.indices where next.profiles[i].proxy.hasSameEndpoint(as: p.proxy) {
                next.profiles[i].proxy.expiresAt = p.proxy.expiresAt
                next.profiles[i].revision = UUID()
            }
        }
        next.proxies = list
        guard try JSONEncoder().encode(list).count < LocalIPC.frameSize else { throw Problem("Thư viện proxy vượt 8 MiB.") }
        try commit(next)
    }
    private func key(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "vn.cenproxy.proxy",
         kSecAttrAccount as String: id.uuidString]
    }
    func password(_ profile: Profile) throws -> String? {
        guard !profile.proxy.username.isEmpty else { return nil }
        if let value = temporary[profile.id] { return value }
        guard let id = image.secrets[profile.id] else { throw Problem("Nhập lại mật khẩu trong phần Sửa profile → Proxy.") }
        var query = key(id)
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let bytes = result as? Data, let string = String(data: bytes, encoding: .utf8) else {
            throw Problem("Không đọc được mật khẩu trong Keychain (\(status)).")
        }
        return string
    }
    func save(_ incoming: Profile, newPassword: String?, reserved: [UUID: String], isNew: Bool? = nil) throws {
        var p = incoming
        try p.validate()
        let old = profiles.first { $0.id == p.id }
        if let isNew, isNew != (old == nil) { throw Problem("Profile đã thay đổi hoặc đã bị xóa. Hãy mở lại danh sách.") }
        p.history = old?.history ?? []
        p.lastOpenedAt = old?.lastOpenedAt
        if let shared = proxies.first(where: { $0.config.hasSameEndpoint(as: p.proxy) }) {
            p.proxy.expiresAt = shared.config.expiresAt
        }
        guard try JSONEncoder().encode(p).count <= LocalIPC.frameSize else { throw Problem("Một profile không được vượt quá 8 MiB.") }
        guard old == nil || old?.revision == p.revision else { throw Problem("Profile vừa được sửa. Mở lại biểu mẫu để dùng cấu hình mới.") }
        try checkUnique(p.pinnedIP, for: p.id, reserved: reserved)
        let sameEndpoint = old?.proxy.hasSameEndpoint(as: p.proxy) == true
        var next = image
        let oldKey = next.secrets[p.id]
        let reuse = sameEndpoint && newPassword == nil && p.proxy.remember && oldKey != nil && !p.proxy.username.isEmpty
        var created: UUID?
        var memory: String?
        if !reuse {
            next.secrets[p.id] = nil
            if !p.proxy.username.isEmpty {
                let value: String?
                if let newPassword { value = newPassword }
                else if sameEndpoint, let old { value = try password(old) }
                else { value = nil }
                guard let value else { throw Problem("Nhập mật khẩu cho kết nối này.") }
                if p.proxy.remember {
                    let id = UUID()
                    var item = key(id)
                    item[kSecValueData as String] = Data(value.utf8)
                    let status = SecItemAdd(item as CFDictionary, nil)
                    guard status == errSecSuccess else { throw Problem("Không ghi được vào Keychain (\(status)).") }
                    next.secrets[p.id] = id
                    created = id
                } else { memory = value }
            } else { p.proxy.remember = false }
        }
        p.geo = GeoSnapshot()
        let sameRoute = old?.proxy.hasSameRoute(as: p.proxy) == true
        if sameRoute, let previous = old?.geo, p.pinnedIP.isEmpty || previous.sourceIP == p.pinnedIP {
            p.geo = previous
        }
        p.lastIP = sameRoute ? (old?.lastIP ?? "") : ""
        p.checkedAt = sameRoute ? old?.checkedAt : nil
        p.revision = UUID()
        if let index = next.profiles.firstIndex(where: { $0.id == p.id }) { next.profiles[index] = p }
        else { next.profiles.append(p) }
        do { try commit(next) }
        catch {
            if let created { SecItemDelete(key(created) as CFDictionary) }
            throw error
        }
        temporary[p.id] = memory
        if let oldKey, !reuse { SecItemDelete(key(oldKey) as CFDictionary) }
    }
    func delete(id: UUID) throws {
        var next = image
        guard let index = next.profiles.firstIndex(where: { $0.id == id }) else {
            throw Problem("Profile không tồn tại.")
        }
        next.profiles.remove(at: index)
        let oldKey = next.secrets.removeValue(forKey: id)
        try commit(next)
        temporary[id] = nil
        if let oldKey { SecItemDelete(key(oldKey) as CFDictionary) }
    }
    func importProfiles(_ incoming: [Profile], reserved: [UUID: String], keepDownloads: Bool = false) throws -> Int {
        guard !incoming.isEmpty else { throw Problem("Tệp nhập không có profile nào.") }
        var next = image
        var takenIDs = Set(next.profiles.map(\.id))
        var takenIPs = Set(next.profiles.map(\.pinnedIP).filter { !$0.isEmpty })
        for ip in reserved.values where !ip.isEmpty { takenIPs.insert(ip) }

        var added = 0
        for raw in incoming {
            var p = raw
            if takenIDs.contains(p.id) {
                p.id = UUID()
                p.fingerprint.seed = FingerprintConfig.randomSeed()
            }
            p.proxy.remember = false
            p.proxy.ovpnPath = ""
            if !keepDownloads { p.downloads = "" }
            p.history = []
            p.lastOpenedAt = nil
            p.fingerprint.customBrowserPath = ""
            p.geo = GeoSnapshot()
            p.lastIP = ""
            p.checkedAt = nil
            p.revision = UUID()
            try p.validate(allowMissingVPNFile: true)
            if let shared = proxies.first(where: { $0.config.hasSameEndpoint(as: p.proxy) }) {
                p.proxy.expiresAt = shared.config.expiresAt
            }
            guard try JSONEncoder().encode(p).count <= LocalIPC.frameSize else { throw Problem("Một profile vượt 8 MiB.") }
            if !p.pinnedIP.isEmpty {
                if takenIPs.contains(p.pinnedIP) {
                    p.pinnedIP = ""
                } else {
                    takenIPs.insert(p.pinnedIP)
                }
            }
            takenIDs.insert(p.id)
            next.profiles.append(p)
            added += 1
        }
        try commit(next, restoring: recovery != nil)
        return added
    }
    func checkUnique(_ ip: String, for id: UUID, reserved: [UUID: String]) throws {
        guard !ip.isEmpty else { return }
        if let p = profiles.first(where: { $0.id != id && ($0.pinnedIP == ip || reserved[$0.id] == ip) }) {
            throw Problem("IP \(ip) đã thuộc profile “\(p.name)”.")
        }
    }
    @discardableResult
    func record(for profile: Profile, measured: String, expected: String, pin: Bool, geo: GeoSnapshot,
                reserved: [UUID: String], googleFallback: Bool = false) throws -> GeoSnapshot {
        var next = image
        guard let i = next.profiles.firstIndex(where: { $0.id == profile.id }) else { throw Problem("Profile không tồn tại.") }
        // A running browser can still use its old route after the user edits the saved profile.
        let saved = next.profiles[i]
        let sameRoute = saved.proxy.hasSameRoute(as: profile.proxy) && saved.pinnedIP == profile.pinnedIP
        guard !pin || sameRoute else { throw Problem("Cấu hình đã thay đổi. Đóng và mở lại phiên.") }
        next.profiles[i].lastIP = measured
        next.profiles[i].checkedAt = Date()
        do {
            try checkUnique(measured, for: profile.id, reserved: reserved)
            guard expected.isEmpty || expected == measured else {
                throw Problem("Sai IP. Dự kiến \(expected), đo được \(measured).")
            }
        } catch {
            next.profiles[i].log(ConnectionEvent(expected: expected, measured: measured, message: error.localizedDescription, failed: true))
            if !sameRoute {
                next.profiles[i].lastIP = saved.lastIP
                next.profiles[i].checkedAt = saved.checkedAt
            }
            try commit(next, editing: false)
            throw error
        }
        if pin {
            next.profiles[i].pinnedIP = measured
            next.profiles[i].revision = UUID()
        }
        let previous = sameRoute ? saved.geo : profile.geo
        var merged = previous.sourceIP == measured ? previous : GeoSnapshot()
        merged.sourceIP = measured
        if !geo.timezone.isEmpty { merged.timezone = geo.timezone }
        if !geo.countryCode.isEmpty { merged.countryCode = geo.countryCode }
        if let lat = geo.latitude, let lon = geo.longitude {
            merged.latitude = lat
            merged.longitude = lon
        }
        let message = pin ? "Đã ghim IP" : sameRoute ? "Đo IP thành công" : "Đo IP của phiên cũ"
        next.profiles[i].log(ConnectionEvent(expected: expected, measured: measured,
                                             message: googleFallback ? "\(message) · Google DNS dự phòng qua VPN" : message))
        guard sameRoute else {
            next.profiles[i].lastIP = saved.lastIP
            next.profiles[i].checkedAt = saved.checkedAt
            try commit(next, editing: false)
            return merged
        }
        if merged != saved.geo {
            next.profiles[i].geo = merged
            next.profiles[i].revision = UUID()
        }
        try commit(next, editing: pin)
        return merged
    }
}

extension Profile {
    mutating func log(_ event: ConnectionEvent) {
        history.insert(event, at: 0)
        history = Array(history.prefix(40))
    }
}
