import Foundation
import Darwin

public struct Problem: LocalizedError {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

public enum Phase: String, Sendable, Codable {
    case stopped, checking, awaitingPin, ready, blocked, closing
    public var title: String {
        switch self {
        case .stopped: return "Đã đóng"
        case .checking: return "Đang kiểm tra"
        case .awaitingPin: return "Chờ lưu IP"
        case .ready: return "Đang mở"
        case .blocked: return "Cần kiểm tra"
        case .closing: return "Đang đóng"
        }
    }
}

public enum ProxyScheme: String, Sendable, Codable { case https, http }

public struct ProxyConfig: Sendable, Codable, Equatable {
    public var scheme = ProxyScheme.https
    public var host = ""
    public var port = 443
    public var username = ""
    public var remember = false
    public init() {}

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        // Profiles written before protocol selection always used TLS.
        scheme = try fields.decodeIfPresent(ProxyScheme.self, forKey: .scheme) ?? .https
        host = try fields.decode(String.self, forKey: .host)
        port = try fields.decode(Int.self, forKey: .port)
        username = try fields.decode(String.self, forKey: .username)
        remember = try fields.decode(Bool.self, forKey: .remember)
    }
}

public struct Profile: Sendable, Codable, Identifiable, Equatable {
    public var id = UUID()
    public var name = ""
    public var group = ""
    public var tags = ""
    public var note = ""
    public var proxy = ProxyConfig()
    public var pinnedIP = ""
    public var lastIP = ""
    public var checkedAt: Date?
    public var language = "vi"
    public var pages = ""
    public var downloads = ""
    public var width = 1200
    public var height = 800
    public var x = 40
    public var y = 48
    public var email = ""
    public var channelID = ""
    public var mediaFolder = ""
    public var revision = UUID()
    public init() {}

    public var studio: String? { channelID.isEmpty ? nil : "https://studio.youtube.com/channel/\(channelID)" }
    public var urls: [String] {
        pages.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    public var tagList: [String] { tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
    public func duplicate() -> Profile {
        var copy = Profile()
        copy.name = "\(name) · bản sao"
        copy.group = group
        copy.tags = tags
        copy.language = language
        copy.pages = pages
        copy.width = width
        copy.height = height
        copy.x = x
        copy.y = y
        return copy
    }

    public mutating func validate() throws {
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Problem("Nhập tên profile.") }
        proxy.host = proxy.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if proxy.host.hasPrefix("["), proxy.host.hasSuffix("]") {
            proxy.host = String(proxy.host.dropFirst().dropLast())
        }
        let validHost = canonicalIP(proxy.host) != nil || proxy.host.range(of: #"^(?=.{1,253}$)([a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)*[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$"#, options: .regularExpression) != nil
        guard validHost, (1...65535).contains(proxy.port) else { throw Problem("Nhập tên máy chủ hoặc IP của proxy và cổng hợp lệ.") }
        guard !proxy.username.contains(":"), !proxy.username.contains(where: \.isNewline) else { throw Problem("Tên đăng nhập proxy không hợp lệ.") }
        pinnedIP = pinnedIP.trimmingCharacters(in: .whitespacesAndNewlines)
        if !pinnedIP.isEmpty {
            guard let ip = canonicalIP(pinnedIP) else { throw Problem("IP cố định không hợp lệ.") }
            pinnedIP = ip
        }
        guard language.range(of: #"^[A-Za-z]{2,8}(-[A-Za-z0-9]{1,8})*$"#, options: .regularExpression) != nil else { throw Problem("Mã ngôn ngữ không hợp lệ, ví dụ vi hoặc en-US.") }
        guard urls.allSatisfy({ raw in
            guard let u = URLComponents(string: raw), let host = u.host else { return false }
            return ["http", "https"].contains(u.scheme?.lowercased() ?? "") && !host.isEmpty && u.user == nil && u.password == nil
        }) else { throw Problem("Mỗi trang mở đầu cần một URL http hoặc https hợp lệ trên một dòng.") }
        guard (320...16000).contains(width), (240...16000).contains(height) else { throw Problem("Kiểm tra lại kích thước cửa sổ.") }
        guard downloads.isEmpty || downloads.hasPrefix("/"), mediaFolder.isEmpty || mediaFolder.hasPrefix("/") else { throw Problem("Hãy chọn thư mục bằng đường dẫn tuyệt đối.") }
        guard channelID.isEmpty || channelID.range(of: #"^UC[A-Za-z0-9_-]{22}$"#, options: .regularExpression) != nil else { throw Problem("Channel ID cần bắt đầu bằng UC và có 24 ký tự.") }
    }
}

public func canonicalIP(_ string: String) -> String? {
    var binary = in6_addr()
    var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
    guard !string.utf8.contains(0) else { return nil }
    for family in [AF_INET, AF_INET6] where inet_pton(family, string, &binary) == 1 {
        guard inet_ntop(family, &binary, &buf, socklen_t(buf.count)) != nil else { continue }
        let result = String(cString: buf)
        if result.hasPrefix("::ffff:"), result.contains(".") { return String(result.dropFirst(7)) }
        return result
    }
    return nil
}

public struct Row: Sendable, Codable, Identifiable {
    public var profile: Profile
    public var phase: Phase
    public var message: String
    public var pending: Bool
    public var measured: String
    public var activeIP: String
    public var id: UUID { profile.id }
    public init(_ profile: Profile, _ phase: Phase, _ message: String, _ pending: Bool, _ measured: String, _ activeIP: String) {
        self.profile = profile; self.phase = phase; self.message = message
        self.pending = pending; self.measured = measured; self.activeIP = activeIP
    }
}

public enum Action: String, Sendable, Codable { case list, save, open, check, studio, pin, retry, close }
public struct Request: Sendable, Codable {
    public var action: Action
    public var id: UUID?
    public var profile: Profile?
    public var password: String?
    public init(_ action: Action, id: UUID? = nil, profile: Profile? = nil, password: String? = nil) {
        self.action = action; self.id = id; self.profile = profile; self.password = password
    }
}
public struct Reply: Sendable, Codable {
    public var supportsHTTPProxy: Bool? = true
    public var rows: [Row]
    public var error: String?
    public init(_ rows: [Row] = [], error: String? = nil) { self.rows = rows; self.error = error }
}
