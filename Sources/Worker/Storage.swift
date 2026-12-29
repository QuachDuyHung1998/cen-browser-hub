import Foundation
import Security
import Core

@MainActor final class Storage {
    struct Image: Codable {
        var profiles = [Profile]()
        var secrets = [UUID: UUID]()
        var proxies: [ProxyEntry]?
        var proxySecrets: [UUID: UUID]?
        var trashed: [Profile]?
        var globalExtensions: [ExtensionEntry]?
        var automation: AutomationConfig?
    }
    private var image: Image
    private var temporary = [UUID: String]()
    private var temporaryProxy = [UUID: String]()
    private let file: URL
    var profiles: [Profile] { image.profiles }
    var trashed: [Profile] { image.trashed ?? [] }
    var globalExtensions: [ExtensionEntry] { image.globalExtensions ?? [] }
    var automation: AutomationConfig { image.automation ?? AutomationConfig() }
    var proxies: [ProxyEntry] {
        (image.proxies ?? []).map { item in
            var copy = item
            copy.hasSavedPassword = image.proxySecrets?[item.id] != nil || temporaryProxy[item.id] != nil
            return copy
        }
    }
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
        for profile in value.profiles + (value.trashed ?? []) {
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
        temporaryProxy.removeAll()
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

    func setTags(_ ids: [UUID], tags: String) throws {
        guard tags.utf8.count < 2048 else { throw Problem("Danh sách thẻ quá dài.") }
        let selected = Set(ids)
        var next = image
        guard !selected.isEmpty, selected.isSubset(of: Set(profiles.map(\.id))) else { throw Problem("Danh sách profile đã thay đổi.") }
        let cleaned = tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: ", ")
        for i in next.profiles.indices where selected.contains(next.profiles[i].id) {
            next.profiles[i].tags = cleaned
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

    private func key(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "vn.cenproxy.proxy",
         kSecAttrAccount as String: id.uuidString]
    }

    private func readKeychain(_ id: UUID) throws -> String {
        var query = key(id)
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let bytes = result as? Data, let string = String(data: bytes, encoding: .utf8) else {
            throw Problem("Không đọc được mật khẩu trong Keychain (\(status)).")
        }
        return string
    }

    private func writeKeychain(_ value: String) throws -> UUID {
        let id = UUID()
        var item = key(id)
        item[kSecValueData as String] = Data(value.utf8)
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw Problem("Không ghi được vào Keychain (\(status)).") }
        return id
    }

    func proxyPassword(for entry: ProxyEntry) -> String? {
        guard !entry.config.username.isEmpty else { return nil }
        if let mem = temporaryProxy[entry.id] { return mem }
        guard let secretID = image.proxySecrets?[entry.id] else { return nil }
        return try? readKeychain(secretID)
    }

    func sharedLibraryPassword(for config: ProxyConfig) -> String? {
        guard !config.username.isEmpty,
              let match = (image.proxies ?? []).first(where: { $0.config.hasSameEndpoint(as: config) }) else { return nil }
        return proxyPassword(for: match)
    }

    func manageProxy(_ entry: ProxyEntry, password: String? = nil, remove: Bool) throws {
        var next = image
        var list = (next.proxies ?? []).filter { $0.id != entry.id }
        var secrets = next.proxySecrets ?? [:]
        let oldSecret = secrets[entry.id]
        var createdSecret: UUID?
        var memSecret: String?
        var shouldDeleteOldSecret = false

        if remove {
            secrets.removeValue(forKey: entry.id)
            shouldDeleteOldSecret = oldSecret != nil
        } else {
            var p = Profile()
            p.name = "Proxy"
            p.proxy = entry.config
            let wantKeychain = entry.config.remember
            p.proxy.remember = false
            try p.validate()
            guard p.proxy.scheme != .openVPN, !list.contains(where: { $0.config.hasSameEndpoint(as: p.proxy) }) else {
                throw Problem("Máy chủ và tài khoản đã có trong thư viện hoặc không phải proxy HTTP/HTTPS/SOCKS5.")
            }
            var saved = entry
            saved.config = p.proxy
            saved.note = entry.note.trimmingCharacters(in: .whitespacesAndNewlines)

            if saved.config.username.isEmpty {
                secrets.removeValue(forKey: saved.id)
                shouldDeleteOldSecret = oldSecret != nil
                saved.hasSavedPassword = false
            } else if let password, !password.isEmpty {
                if wantKeychain {
                    let newID = try writeKeychain(password)
                    secrets[saved.id] = newID
                    createdSecret = newID
                    shouldDeleteOldSecret = oldSecret != nil
                } else {
                    secrets.removeValue(forKey: saved.id)
                    shouldDeleteOldSecret = oldSecret != nil
                    memSecret = password
                }
                saved.hasSavedPassword = true
            } else {
                memSecret = temporaryProxy[saved.id]
                saved.hasSavedPassword = oldSecret != nil || memSecret != nil
            }

            list.append(saved)
            for i in next.profiles.indices where next.profiles[i].proxy.hasSameEndpoint(as: p.proxy) {
                next.profiles[i].proxy.expiresAt = p.proxy.expiresAt
                next.profiles[i].revision = UUID()
            }
        }
        next.proxies = list
        next.proxySecrets = secrets.isEmpty ? nil : secrets
        guard try JSONEncoder().encode(list).count < LocalIPC.frameSize else {
            if let createdSecret { SecItemDelete(key(createdSecret) as CFDictionary) }
            throw Problem("Thư viện proxy vượt 8 MiB.")
        }
        do {
            try commit(next)
        } catch {
            if let createdSecret { SecItemDelete(key(createdSecret) as CFDictionary) }
            throw error
        }
        if remove {
            temporaryProxy[entry.id] = nil
        } else {
            temporaryProxy[entry.id] = memSecret
        }
        if shouldDeleteOldSecret, let oldSecret { SecItemDelete(key(oldSecret) as CFDictionary) }
    }

    func importProxies(_ rawText: String, defaultScheme: ProxyScheme = .http, rememberInKeychain: Bool = true) throws -> Int {
        let parsedList = try ProxyConfig.parseBatch(rawText, defaultScheme: defaultScheme)
        var next = image
        var list = next.proxies ?? []
        var secrets = next.proxySecrets ?? [:]
        var createdSecrets = [UUID]()
        var obsoleteSecrets = [UUID]()
        var tempUpdates = [UUID: String?]()
        var count = 0

        do {
            for item in parsedList {
                var p = Profile()
                p.name = "Proxy"
                p.proxy = item.config
                p.proxy.remember = false
                try p.validate()
                guard p.proxy.scheme != .openVPN else { continue }

                if let idx = list.firstIndex(where: { $0.config.hasSameEndpoint(as: p.proxy) }) {
                    let id = list[idx].id
                    if let pw = item.password, !pw.isEmpty, !p.proxy.username.isEmpty {
                        if rememberInKeychain {
                            let newID = try writeKeychain(pw)
                            createdSecrets.append(newID)
                            if let old = secrets[id] { obsoleteSecrets.append(old) }
                            secrets[id] = newID
                            tempUpdates[id] = nil
                        } else {
                            if let old = secrets.removeValue(forKey: id) { obsoleteSecrets.append(old) }
                            tempUpdates[id] = pw
                        }
                        list[idx].hasSavedPassword = true
                    }
                    count += 1
                } else {
                    var entry = ProxyEntry(p.proxy)
                    if let pw = item.password, !pw.isEmpty, !p.proxy.username.isEmpty {
                        if rememberInKeychain {
                            let newID = try writeKeychain(pw)
                            createdSecrets.append(newID)
                            secrets[entry.id] = newID
                        } else {
                            tempUpdates[entry.id] = pw
                        }
                        entry.hasSavedPassword = true
                    }
                    list.append(entry)
                    count += 1
                }
            }
            guard count > 0 else { throw Problem("Không có proxy hợp lệ nào để thêm.") }
            next.proxies = list
            next.proxySecrets = secrets.isEmpty ? nil : secrets
            guard try JSONEncoder().encode(list).count < LocalIPC.frameSize else { throw Problem("Thư viện proxy vượt 8 MiB.") }
            try commit(next)
        } catch {
            for id in createdSecrets { SecItemDelete(key(id) as CFDictionary) }
            throw error
        }
        for (k, v) in tempUpdates { temporaryProxy[k] = v }
        for old in obsoleteSecrets { SecItemDelete(key(old) as CFDictionary) }
        return count
    }

    func assignProxy(entryID: UUID, profileIDs: [UUID]) throws {
        guard let entry = proxies.first(where: { $0.id == entryID }) else {
            throw Problem("Không tìm thấy proxy đã chọn trong thư viện.")
        }
        let selected = Set(profileIDs)
        guard !selected.isEmpty, selected.isSubset(of: Set(profiles.map(\.id))) else {
            throw Problem("Danh sách profile cần gán proxy đã thay đổi.")
        }
        let libPassword = proxyPassword(for: entry)
        var next = image
        var createdSecrets = [UUID]()
        var obsoleteSecrets = [UUID]()
        var tempUpdates = [UUID: String?]()

        do {
            for i in next.profiles.indices where selected.contains(next.profiles[i].id) {
                let id = next.profiles[i].id
                let oldProxy = next.profiles[i].proxy
                let remember = next.profiles[i].proxy.remember
                var updatedProxy = entry.config
                updatedProxy.remember = updatedProxy.username.isEmpty ? false : remember
                if !updatedProxy.hasSameEndpoint(as: oldProxy) {
                    next.profiles[i].pinnedIP = ""
                    next.profiles[i].lastIP = ""
                    next.profiles[i].checkedAt = nil
                    next.profiles[i].geo = GeoSnapshot()
                    if let oldKey = next.secrets.removeValue(forKey: id) { obsoleteSecrets.append(oldKey) }
                    tempUpdates[id] = nil
                    if let libPassword, !updatedProxy.username.isEmpty {
                        if updatedProxy.remember {
                            let newKey = try writeKeychain(libPassword)
                            createdSecrets.append(newKey)
                            next.secrets[id] = newKey
                        } else {
                            tempUpdates[id] = libPassword
                        }
                    }
                } else {
                    next.profiles[i].proxy.expiresAt = entry.config.expiresAt
                }
                next.profiles[i].proxy = updatedProxy
                next.profiles[i].revision = UUID()
            }
            try commit(next)
        } catch {
            for id in createdSecrets { SecItemDelete(key(id) as CFDictionary) }
            throw error
        }
        for (k, v) in tempUpdates { temporary[k] = v }
        for old in obsoleteSecrets { SecItemDelete(key(old) as CFDictionary) }
    }

    func password(_ profile: Profile) throws -> String? {
        guard !profile.proxy.username.isEmpty else { return nil }
        if let value = temporary[profile.id] { return value }
        if let id = image.secrets[profile.id] {
            return try readKeychain(id)
        }
        if let shared = sharedLibraryPassword(for: profile.proxy) {
            return shared
        }
        throw Problem("Nhập lại mật khẩu trong phần Sửa profile → Proxy.")
    }

    func save(_ incoming: Profile, newPassword: String?, reserved: [UUID: String], isNew: Bool? = nil) throws {
        var p = incoming
        p.deletedAt = nil
        try p.validate()
        let old = profiles.first { $0.id == p.id }
        if let isNew, isNew != (old == nil) { throw Problem("Profile đã thay đổi hoặc đã bị xóa. Hãy mở lại danh sách.") }
        p.history = old?.history ?? []
        p.lastOpenedAt = old?.lastOpenedAt
        if let shared = (image.proxies ?? []).first(where: { $0.config.hasSameEndpoint(as: p.proxy) }) {
            p.proxy.expiresAt = shared.config.expiresAt
        }
        guard try JSONEncoder().encode(p).count <= LocalIPC.frameSize else { throw Problem("Một profile không được vượt quá 8 MiB.") }
        guard old == nil || old?.revision == p.revision else { throw Problem("Profile vừa được sửa. Mở lại biểu mẫu để dùng cấu hình mới.") }
        if p.ipMode == .rotating {
            p.pinnedIP = ""
        } else {
            try checkUnique(p.pinnedIP, for: p.id, reserved: reserved)
        }
        let sameEndpoint = old?.proxy.hasSameEndpoint(as: p.proxy) == true
        var next = image
        let oldKey = next.secrets[p.id]
        let reuse = sameEndpoint && newPassword == nil && p.proxy.remember && oldKey != nil && !p.proxy.username.isEmpty
        var created: UUID?
        var memory: String?
        var deleteOldKey = !reuse
        if !reuse {
            next.secrets[p.id] = nil
            if !p.proxy.username.isEmpty {
                let value: String?
                if let newPassword {
                    value = newPassword
                } else if sameEndpoint, let old, let existing = try? password(old) {
                    value = existing
                } else if let libPw = sharedLibraryPassword(for: p.proxy) {
                    value = libPw
                } else {
                    value = nil
                }
                if let value {
                    if p.proxy.remember {
                        let id = try writeKeychain(value)
                        next.secrets[p.id] = id
                        created = id
                    } else {
                        memory = value
                    }
                } else if old != nil && sameEndpoint {
                    // Preserve metadata edits (name, tags, notes, pages) on imported or restarted profiles
                    // whose credentials have not been entered yet; opening the session will prompt for the password.
                    next.secrets[p.id] = oldKey
                    deleteOldKey = false
                } else {
                    throw Problem("Nhập mật khẩu cho kết nối này.")
                }
            } else {
                p.proxy.remember = false
            }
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
        if let oldKey, deleteOldKey { SecItemDelete(key(oldKey) as CFDictionary) }
    }

    func trash(id: UUID) throws {
        var next = image
        guard let index = next.profiles.firstIndex(where: { $0.id == id }) else {
            throw Problem("Profile không tồn tại.")
        }
        var removed = next.profiles.remove(at: index)
        removed.deletedAt = Date()
        removed.revision = UUID()
        var bin = next.trashed ?? []
        bin.insert(removed, at: 0)
        next.trashed = bin
        try commit(next)
    }

    func restoreFromTrash(id: UUID, reserved: [UUID: String]) throws {
        var next = image
        var bin = next.trashed ?? []
        guard let index = bin.firstIndex(where: { $0.id == id }) else {
            throw Problem("Profile không còn trong thùng rác.")
        }
        var restored = bin.remove(at: index)
        restored.deletedAt = nil
        restored.revision = UUID()
        if restored.ipMode != .rotating, !restored.pinnedIP.isEmpty {
            let conflict = next.profiles.contains { $0.ipMode != .rotating && ($0.pinnedIP == restored.pinnedIP || reserved[$0.id] == restored.pinnedIP) }
            if conflict { restored.pinnedIP = "" }
        }
        next.trashed = bin.isEmpty ? nil : bin
        next.profiles.append(restored)
        try commit(next)
    }

    func deleteFromTrash(id: UUID) throws {
        var next = image
        var bin = next.trashed ?? []
        guard let index = bin.firstIndex(where: { $0.id == id }) else {
            throw Problem("Profile không còn trong thùng rác.")
        }
        bin.remove(at: index)
        next.trashed = bin.isEmpty ? nil : bin
        let oldKey = next.secrets.removeValue(forKey: id)
        try commit(next)
        temporary[id] = nil
        if let oldKey { SecItemDelete(key(oldKey) as CFDictionary) }
    }

    func emptyTrash() throws -> [UUID] {
        var next = image
        let removed = next.trashed ?? []
        guard !removed.isEmpty else { return [] }
        let ids = removed.map(\.id)
        var oldKeys = [UUID]()
        for id in ids {
            if let k = next.secrets.removeValue(forKey: id) { oldKeys.append(k) }
        }
        next.trashed = nil
        try commit(next)
        for id in ids { temporary[id] = nil }
        for k in oldKeys { SecItemDelete(key(k) as CFDictionary) }
        return ids
    }

    func delete(id: UUID) throws {
        var next = image
        if let index = next.profiles.firstIndex(where: { $0.id == id }) {
            next.profiles.remove(at: index)
        } else if var bin = next.trashed, let tIdx = bin.firstIndex(where: { $0.id == id }) {
            bin.remove(at: tIdx)
            next.trashed = bin.isEmpty ? nil : bin
        } else {
            throw Problem("Profile không tồn tại.")
        }
        let oldKey = next.secrets.removeValue(forKey: id)
        try commit(next)
        temporary[id] = nil
        if let oldKey { SecItemDelete(key(oldKey) as CFDictionary) }
    }

    func recoverOrphanProfile(id: UUID) throws {
        guard !profiles.contains(where: { $0.id == id }), !trashed.contains(where: { $0.id == id }) else {
            throw Problem("Thư mục này đã được gắn với một profile hiện có.")
        }
        var next = image
        var recovered = Profile.makeInteractive(existingCount: next.profiles.count)
        recovered.id = id
        recovered.name = "Khôi phục · \(id.uuidString.prefix(8))"
        recovered.proxy.host = "127.0.0.1"
        recovered.proxy.port = 8080
        recovered.proxy.remember = false
        recovered.note = "Khôi phục từ thư mục dữ liệu trình duyệt còn lưu trên ổ đĩa. Hãy cập nhật lại cấu hình Proxy trước khi mở."
        next.profiles.append(recovered)
        try commit(next)
    }

    func saveGlobalExtensions(_ entries: [ExtensionEntry]) throws {
        var seen = Set<String>()
        var validated = [ExtensionEntry]()
        for item in entries {
            let inspected = ExtensionEntry.inspect(at: item.path, enabled: item.enabled)
            guard seen.insert(inspected.path).inserted else { continue }
            guard inspected.valid else {
                throw Problem("Thư mục tiện ích không chứa manifest.json hợp lệ: \(item.path)")
            }
            validated.append(inspected)
        }
        var next = image
        next.globalExtensions = validated.isEmpty ? nil : validated
        try commit(next)
    }

    func saveAutomation(_ config: AutomationConfig) throws {
        guard (1024...65535).contains(config.port) else {
            throw Problem("Cổng Local API phải nằm trong khoảng 1024 đến 65535.")
        }
        let trimmedToken = config.token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedToken.count >= 12 else {
            throw Problem("Mã xác thực API Token cần ít nhất 12 ký tự.")
        }
        var next = image
        var clean = config
        clean.token = trimmedToken
        next.automation = clean
        try commit(next)
    }

    func exportEncrypted(passphrase: String, sessionFiles: [UUID: [String: Data]]?) throws -> Data {
        var profPw = [UUID: String]()
        for p in profiles where !p.proxy.username.isEmpty {
            if let pw = try? password(p) { profPw[p.id] = pw }
        }
        var prxPw = [UUID: String]()
        for entry in proxies where !entry.config.username.isEmpty {
            if let pw = proxyPassword(for: entry) { prxPw[entry.id] = pw }
        }
        let payload = EncryptedBackupPayload(
            profiles: profiles,
            profilePasswords: profPw,
            proxies: proxies,
            proxyPasswords: prxPw,
            globalExtensions: globalExtensions,
            sessionFiles: sessionFiles
        )
        return try EncryptedBackup.seal(payload, passphrase: passphrase)
    }

    func importEncrypted(_ data: Data, passphrase: String, reserved: [UUID: String],
                         keepDownloads: Bool = false, rememberInKeychain: Bool = true) throws -> (count: Int, sessions: [UUID: [String: Data]]) {
        let payload = try EncryptedBackup.open(data, passphrase: passphrase)
        guard !payload.profiles.isEmpty || !payload.proxies.isEmpty else {
            throw Problem("Gói sao lưu mã hóa không chứa profile hay proxy nào.")
        }
        var next = image
        var proxyList = next.proxies ?? []
        var proxySecrets = next.proxySecrets ?? [:]
        var createdSecrets = [UUID]()
        var tempProfileUpdates = [UUID: String]()
        var tempProxyUpdates = [UUID: String]()
        var restoredSessions = [UUID: [String: Data]]()

        do {
            for incomingEntry in payload.proxies where incomingEntry.config.scheme != .openVPN {
                if !proxyList.contains(where: { $0.config.hasSameEndpoint(as: incomingEntry.config) }) {
                    var entry = incomingEntry
                    entry.id = UUID()
                    if let pw = payload.proxyPasswords[incomingEntry.id], !pw.isEmpty, !entry.config.username.isEmpty {
                        if rememberInKeychain {
                            let sid = try writeKeychain(pw)
                            createdSecrets.append(sid)
                            proxySecrets[entry.id] = sid
                        } else {
                            tempProxyUpdates[entry.id] = pw
                        }
                        entry.hasSavedPassword = true
                    } else {
                        entry.hasSavedPassword = false
                    }
                    proxyList.append(entry)
                }
            }
            next.proxies = proxyList.isEmpty ? nil : proxyList
            next.proxySecrets = proxySecrets.isEmpty ? nil : proxySecrets

            var extList = next.globalExtensions ?? []
            for ext in payload.globalExtensions {
                let checked = ExtensionEntry.inspect(at: ext.path, enabled: ext.enabled)
                if checked.valid && !extList.contains(where: { $0.path == checked.path }) {
                    extList.append(checked)
                }
            }
            next.globalExtensions = extList.isEmpty ? nil : extList

            var takenIDs = Set((next.profiles + (next.trashed ?? [])).map(\.id))
            var takenIPs = Set(next.profiles.filter { $0.ipMode != .rotating }.map(\.pinnedIP).filter { !$0.isEmpty })
            for ip in reserved.values where !ip.isEmpty { takenIPs.insert(ip) }

            var added = 0
            for raw in payload.profiles {
                let originalID = raw.id
                var p = raw
                if takenIDs.contains(p.id) {
                    p.id = UUID()
                    p.fingerprint.seed = FingerprintConfig.randomSeed()
                }
                if !FileManager.default.fileExists(atPath: p.proxy.ovpnPath) { p.proxy.ovpnPath = "" }
                if !FileManager.default.fileExists(atPath: p.fingerprint.customBrowserPath) { p.fingerprint.customBrowserPath = "" }
                p.extensions = p.extensions.filter { ExtensionEntry.inspect(at: $0).valid }
                if !keepDownloads { p.downloads = "" }
                p.deletedAt = nil
                p.revision = UUID()
                let suppliedPw = payload.profilePasswords[originalID]
                p.proxy.remember = (suppliedPw != nil && !p.proxy.username.isEmpty && rememberInKeychain)
                try p.validate(allowMissingVPNFile: true)
                if let shared = proxyList.first(where: { $0.config.hasSameEndpoint(as: p.proxy) }) {
                    p.proxy.expiresAt = shared.config.expiresAt
                }
                guard try JSONEncoder().encode(p).count <= LocalIPC.frameSize else { throw Problem("Một profile vượt 8 MiB.") }
                if p.ipMode == .rotating {
                    p.pinnedIP = ""
                } else if !p.pinnedIP.isEmpty {
                    if takenIPs.contains(p.pinnedIP) { p.pinnedIP = "" }
                    else { takenIPs.insert(p.pinnedIP) }
                }
                if let pw = suppliedPw, !pw.isEmpty, !p.proxy.username.isEmpty {
                    if rememberInKeychain {
                        let sid = try writeKeychain(pw)
                        createdSecrets.append(sid)
                        next.secrets[p.id] = sid
                    } else {
                        tempProfileUpdates[p.id] = pw
                    }
                }
                if let files = payload.sessionFiles?[originalID] {
                    restoredSessions[p.id] = files
                }
                takenIDs.insert(p.id)
                next.profiles.append(p)
                added += 1
            }
            try commit(next, restoring: recovery != nil)
            for (k, v) in tempProfileUpdates { temporary[k] = v }
            for (k, v) in tempProxyUpdates { temporaryProxy[k] = v }
            return (added, restoredSessions)
        } catch {
            for sid in createdSecrets { SecItemDelete(key(sid) as CFDictionary) }
            throw error
        }
    }

    func importProfiles(_ incoming: [Profile], reserved: [UUID: String], keepDownloads: Bool = false) throws -> Int {
        guard !incoming.isEmpty else { throw Problem("Tệp nhập không có profile nào.") }
        var next = image
        var takenIDs = Set((next.profiles + (next.trashed ?? [])).map(\.id))
        var takenIPs = Set(next.profiles.filter { $0.ipMode != .rotating }.map(\.pinnedIP).filter { !$0.isEmpty })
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
            p.deletedAt = nil
            p.fingerprint.customBrowserPath = ""
            p.extensions = []
            p.geo = GeoSnapshot()
            p.lastIP = ""
            p.checkedAt = nil
            p.revision = UUID()
            try p.validate(allowMissingVPNFile: true)
            if let shared = proxies.first(where: { $0.config.hasSameEndpoint(as: p.proxy) }) {
                p.proxy.expiresAt = shared.config.expiresAt
            }
            guard try JSONEncoder().encode(p).count <= LocalIPC.frameSize else { throw Problem("Một profile vượt 8 MiB.") }
            if p.ipMode == .rotating {
                p.pinnedIP = ""
            } else if !p.pinnedIP.isEmpty {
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
        if let p = profiles.first(where: { $0.id != id && $0.ipMode != .rotating && ($0.pinnedIP == ip || reserved[$0.id] == ip) }) {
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
        let isRotating = saved.ipMode == .rotating
        let sameRoute = saved.proxy.hasSameRoute(as: profile.proxy) && (isRotating || saved.pinnedIP == profile.pinnedIP)
        guard !pin || sameRoute else { throw Problem("Cấu hình đã thay đổi. Đóng và mở lại phiên.") }
        next.profiles[i].lastIP = measured
        next.profiles[i].checkedAt = Date()

        let previous = sameRoute ? saved.geo : profile.geo
        var merged = previous.sourceIP == measured ? previous : GeoSnapshot()
        merged.sourceIP = measured
        if !geo.timezone.isEmpty { merged.timezone = geo.timezone }
        if !geo.countryCode.isEmpty { merged.countryCode = geo.countryCode }
        if let lat = geo.latitude, let lon = geo.longitude {
            merged.latitude = lat
            merged.longitude = lon
        }

        do {
            if isRotating {
                let lockedCountry = saved.expectedCountry.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                if !lockedCountry.isEmpty {
                    let actual = merged.countryCode.uppercased()
                    guard !actual.isEmpty else {
                        throw Problem("Không xác định được quốc gia của IP \(measured) để đối chiếu khóa quốc gia \(lockedCountry).")
                    }
                    guard actual == lockedCountry else {
                        throw Problem("Sai quốc gia IP. Yêu cầu \(lockedCountry), đo được \(actual) (\(measured)).")
                    }
                }
            } else {
                try checkUnique(measured, for: profile.id, reserved: reserved)
                guard expected.isEmpty || expected == measured else {
                    throw Problem("Sai IP. Dự kiến \(expected), đo được \(measured).")
                }
            }
        } catch {
            next.profiles[i].log(ConnectionEvent(expected: isRotating ? saved.expectedCountry : expected,
                                                 measured: measured, message: error.localizedDescription, failed: true))
            if !sameRoute {
                next.profiles[i].lastIP = saved.lastIP
                next.profiles[i].checkedAt = saved.checkedAt
            }
            try commit(next, editing: false)
            throw error
        }

        if pin && !isRotating {
            next.profiles[i].pinnedIP = measured
            next.profiles[i].revision = UUID()
        }
        let message: String
        if isRotating {
            let tag = merged.countryCode.isEmpty ? "" : " (\(merged.countryCode))"
            message = sameRoute ? "Đo IP xoay thành công\(tag)" : "Đo IP của phiên cũ"
        } else {
            message = pin ? "Đã ghim IP" : sameRoute ? "Đo IP thành công" : "Đo IP của phiên cũ"
        }
        next.profiles[i].log(ConnectionEvent(expected: isRotating ? saved.expectedCountry : expected, measured: measured,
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
        try commit(next, editing: pin && !isRotating)
        return merged
    }
}

extension Profile {
    mutating func log(_ event: ConnectionEvent) {
        history.insert(event, at: 0)
        history = Array(history.prefix(40))
    }
}
