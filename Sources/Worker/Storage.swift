import Foundation
import Security
import Core

@MainActor final class Storage {
    struct Image: Codable {
        var profiles = [Profile]()
        var secrets = [UUID: UUID]()
    }
    private var image: Image
    private var temporary = [UUID: String]()
    private let file: URL
    var profiles: [Profile] { image.profiles }

    init(root: URL = Paths.root) throws {
        try Paths.privateDirectory(root)
        file = root.appendingPathComponent("profiles.json")
        image = FileManager.default.fileExists(atPath: file.path) ? try JSONDecoder().decode(Image.self, from: Data(contentsOf: file)) : Image()
    }
    private func commit(_ next: Image) throws {
        try JSONEncoder().encode(next).write(to: file, options: .atomic)
        image = next
    }
    private func key(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "vn.cenproxy.proxy",
         kSecAttrAccount as String: id.uuidString]
    }
    func password(_ profile: Profile) throws -> String? {
        guard !profile.proxy.username.isEmpty else { return nil }
        if let value = temporary[profile.id] { return value }
        guard let id = image.secrets[profile.id] else { throw Problem("Nhập mật khẩu proxy trong phần sửa profile.") }
        var query = key(id)
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let bytes = result as? Data, let string = String(data: bytes, encoding: .utf8) else {
            throw Problem("Không đọc được mật khẩu trong Keychain (\(status)).")
        }
        return string
    }
    func save(_ incoming: Profile, newPassword: String?, reserved: [UUID: String]) throws {
        var p = incoming
        try p.validate()
        let old = profiles.first { $0.id == p.id }
        guard old == nil || old?.revision == p.revision else { throw Problem("Profile vừa được sửa. Mở lại biểu mẫu để dùng cấu hình mới.") }
        try checkUnique(p.pinnedIP, for: p.id, reserved: reserved)
        // Only keep credentials and cached geo snapshot for the same server and username.
        let sameIdentity = old.map { $0.proxy.host == p.proxy.host && $0.proxy.port == p.proxy.port && $0.proxy.username == p.proxy.username } ?? false
        var next = image
        let oldKey = next.secrets[p.id]
        let reuse = sameIdentity && newPassword == nil && p.proxy.remember && oldKey != nil && !p.proxy.username.isEmpty
        var created: UUID?
        var memory: String?
        if !reuse {
            next.secrets[p.id] = nil
            if !p.proxy.username.isEmpty {
                let value: String?
                if let newPassword { value = newPassword }
                else if sameIdentity, let old { value = try password(old) }
                else { value = nil }
                guard let value else { throw Problem("Nhập mật khẩu cho proxy này.") }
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
        p.geo = sameIdentity ? (old?.geo ?? p.geo) : GeoSnapshot()
        p.lastIP = sameIdentity ? (old?.lastIP ?? "") : ""
        p.checkedAt = sameIdentity ? old?.checkedAt : nil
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
    func importProfiles(_ incoming: [Profile], reserved: [UUID: String]) throws -> Int {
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
            p.lastIP = ""
            p.checkedAt = nil
            p.revision = UUID()
            try p.validate()
            if !p.pinnedIP.isEmpty {
                if takenIPs.contains(p.pinnedIP) {
                    p.pinnedIP = ""
                    p.geo = GeoSnapshot()
                } else {
                    takenIPs.insert(p.pinnedIP)
                }
            }
            takenIDs.insert(p.id)
            next.profiles.append(p)
            added += 1
        }
        try commit(next)
        return added
    }
    func checkUnique(_ ip: String, for id: UUID, reserved: [UUID: String]) throws {
        guard !ip.isEmpty else { return }
        if let p = profiles.first(where: { $0.id != id && ($0.pinnedIP == ip || reserved[$0.id] == ip) }) {
            throw Problem("IP \(ip) đã thuộc profile “\(p.name)”.")
        }
    }
    @discardableResult
    func record(id: UUID, measured: String, pin: Bool, geo: GeoSnapshot? = nil) throws -> GeoSnapshot {
        var next = image
        guard let i = next.profiles.firstIndex(where: { $0.id == id }) else { throw Problem("Profile không tồn tại.") }
        if pin {
            next.profiles[i].pinnedIP = measured
            next.profiles[i].revision = UUID()
        }
        if let geo {
            var merged = next.profiles[i].geo
            if !geo.timezone.isEmpty { merged.timezone = geo.timezone }
            if !geo.countryCode.isEmpty { merged.countryCode = geo.countryCode }
            if let lat = geo.latitude, let lon = geo.longitude {
                merged.latitude = lat
                merged.longitude = lon
            }
            if merged != next.profiles[i].geo {
                next.profiles[i].geo = merged
                next.profiles[i].revision = UUID()
            }
        }
        next.profiles[i].lastIP = measured
        next.profiles[i].checkedAt = Date()
        try commit(next)
        return next.profiles[i].geo
    }
}
