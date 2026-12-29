import Foundation

public struct ConnectionEvent: Sendable, Codable, Equatable, Identifiable {
    public var id = UUID()
    public var date = Date()
    public var expected: String
    public var measured: String
    public var message: String
    public var failed: Bool
    public init(expected: String, measured: String, message: String, failed: Bool = false) {
        self.expected = expected
        self.measured = measured
        self.message = String(message.prefix(350))
        self.failed = failed
    }
}

public struct DiskUsage: Sendable, Codable {
    public var total: Int64
    public var cache: Int64
    public init(total: Int64, cache: Int64) { self.total = total; self.cache = cache }
}

public struct BackupInfo: Sendable, Codable, Identifiable, Equatable {
    public var id: UUID
    public var date: Date
    public init(id: UUID, date: Date) { self.id = id; self.date = date }
}

public struct ProxyEntry: Sendable, Codable, Equatable, Identifiable {
    public var id = UUID()
    public var config: ProxyConfig
    public var note = ""
    public var hasSavedPassword = false

    public init(_ config: ProxyConfig, note: String = "", hasSavedPassword: Bool = false) {
        self.config = config
        self.note = note
        self.hasSavedPassword = hasSavedPassword
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        config = try c.decode(ProxyConfig.self, forKey: .config)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        hasSavedPassword = try c.decodeIfPresent(Bool.self, forKey: .hasSavedPassword) ?? false
    }
}

public extension ProxyConfig {
    func expiryWarning(on date: Date = Date(), calendar: Calendar = .current) -> String? {
        guard let expiresAt,
              let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                                 to: calendar.startOfDay(for: expiresAt)).day, days <= 7 else { return nil }
        if days < 0 { return "Đã hết hạn" }
        return days == 0 ? "Hết hạn hôm nay" : "Còn \(days) ngày"
    }
}

public extension Profile {
    // A restored VPN has a verified pin, but no local file association yet.
    mutating func updatePin(afterEditing original: Profile) {
        var endpoint = proxy
        endpoint.host = endpoint.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if endpoint.scheme == .openVPN, original.proxy.scheme == .openVPN,
           original.proxy.ovpnPath.isEmpty, endpoint.username == original.proxy.username { return }
        if endpoint.hasSameEndpoint(as: original.proxy) {
            if pinnedIP.isEmpty { pinnedIP = original.pinnedIP }
        } else if pinnedIP == original.pinnedIP { pinnedIP = "" }
    }
}

public extension Row {
    var displayedPin: String { activeIP.isEmpty ? profile.pinnedIP : activeIP }
    var latestMeasurement: String { measured.isEmpty ? profile.lastIP : measured }
}

public enum ProfileCSV {
    // Passwords are intentionally excluded. Enter them in the editor after import.
    public static let header = "name,email,proxy,username,group,tags,ip,pages,note"
    public static func decode(_ data: Data) throws -> [Profile] {
        guard var text = String(data: data, encoding: .utf8) else { throw Problem("Tệp CSV cần dùng UTF-8.") }
        if text.first == "\u{feff}" { text.removeFirst() }
        var records = [[String]](), row = [String](), field = ""
        var quoted = false, closed = false
        var i = text.startIndex
        while i < text.endIndex {
            let c = text[i]
            i = text.index(after: i)
            if quoted {
                if c != "\"" { field.append(c) }
                else if i < text.endIndex, text[i] == "\"" { field.append("\""); i = text.index(after: i) }
                else { quoted = false; closed = true }
            } else if c == "," || c.isNewline {
                row.append(field); field = ""; closed = false
                if c.isNewline { records.append(row); row = [] }
            } else if c == "\"" && field.isEmpty && !closed { quoted = true }
            else if closed || c == "\"" { throw Problem("Dấu ngoặc kép CSV không hợp lệ ở bản ghi \(records.count + 1).") }
            else { field.append(c) }
        }
        guard !quoted else { throw Problem("Tệp CSV thiếu dấu ngoặc kép đóng.") }
        if !row.isEmpty || !field.isEmpty || closed { records.append(row + [field]) }
        let columns = (records.first ?? []).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        let valid = Set(header.components(separatedBy: ","))
        guard columns.contains("name"), columns.contains("proxy"), Set(columns).count == columns.count,
              Set(columns).isSubset(of: valid) else { throw Problem("CSV cần cột name và proxy. Các cột hỗ trợ gồm \(header).") }
        return try records.enumerated().dropFirst().compactMap { index, cells in
            if cells.allSatisfy(\.isEmpty) { return nil }
            guard cells.count == columns.count else { throw Problem("CSV, bản ghi \(index + 1) sai số cột.") }
            let fields = Dictionary(uniqueKeysWithValues: zip(columns, cells))
            do {
                var p = Profile()
                p.name = fields["name"] ?? ""
                p.email = fields["email"] ?? ""
                p.group = fields["group"] ?? ""
                p.tags = fields["tags"] ?? ""
                p.pinnedIP = fields["ip"] ?? ""
                p.pages = fields["pages"] ?? ""
                p.note = fields["note"] ?? ""
                let parsed = try ProxyConfig.parse(fields["proxy"] ?? "")
                guard parsed.password == nil || parsed.password == "" else { throw Problem("Hãy bỏ mật khẩu khỏi CSV và nhập trong Sửa profile.") }
                p.proxy = parsed.config
                if let user = fields["username"], !user.isEmpty { p.proxy.username = user }
                try p.validate()
                return p
            } catch { throw Problem("CSV, bản ghi \(index + 1). \(error.localizedDescription)") }
        }
    }
}
