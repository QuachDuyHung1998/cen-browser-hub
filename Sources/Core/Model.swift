import Foundation
import Darwin

public let currentWorkerVersion = 15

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

public enum ProxyScheme: String, Sendable, Codable, CaseIterable {
    case https, http, socks5, openVPN = "openvpn"
    public var title: String {
        switch self {
        case .http: return "HTTP"
        case .https: return "HTTPS"
        case .socks5: return "SOCKS5"
        case .openVPN: return "OpenVPN"
        }
    }
}

public struct ProxyConfig: Sendable, Codable, Equatable {
    public var scheme = ProxyScheme.http
    public var host = ""
    public var port = 8080
    public var username = ""
    public var remember = false
    public var ovpnPath = ""
    public var vpnDNS = ""
    public var useGoogleDNSFallback = true
    public var expiresAt: Date?
    public init() {}

    public func hasSameEndpoint(as other: ProxyConfig) -> Bool {
        guard scheme == other.scheme, username == other.username else { return false }
        if scheme == .openVPN { return ovpnPath == other.ovpnPath }
        return host == other.host && port == other.port
    }

    // DNS changes require a new tunnel but do not change the VPN credentials or expected IP.
    public func hasSameRoute(as other: ProxyConfig) -> Bool {
        guard hasSameEndpoint(as: other) else { return false }
        guard scheme == .openVPN else { return true }
        return vpnDNS == other.vpnDNS && (!vpnDNS.isEmpty || useGoogleDNSFallback == other.useGoogleDNSFallback)
    }

    public func vpnDNSServers() throws -> [String] {
        let parts = vpnDNS.split { $0 == "," || $0 == ";" || $0.isWhitespace }
        guard parts.count <= 3 else { throw Problem("Chỉ nhập tối đa 3 máy chủ DNS cho OpenVPN.") }
        var addresses = [String]()
        for part in parts {
            guard let ip = canonicalIP(String(part)), !["0.0.0.0", "::", "::1", "255.255.255.255"].contains(ip),
                  !ip.hasPrefix("127."), !(ip.contains(":") && ip.hasPrefix("ff")),
                  !(224...239).contains(Int(ip.prefix(while: { $0 != "." })) ?? -1) else {
                throw Problem("DNS của OpenVPN cần địa chỉ IP hợp lệ. Để trống nếu dùng DNS do VPN cấp.")
            }
            if !addresses.contains(ip) { addresses.append(ip) }
        }
        return addresses
    }

    public var endpointLabel: String {
        if scheme == .openVPN {
            return ovpnPath.isEmpty ? "OpenVPN · Chọn lại tệp .ovpn" : "OpenVPN · \(URL(fileURLWithPath: ovpnPath).lastPathComponent)"
        }
        return "\(scheme.rawValue.uppercased()) · \(host):\(port)"
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        // Profiles written before protocol selection always used TLS.
        scheme = try fields.decodeIfPresent(ProxyScheme.self, forKey: .scheme) ?? .https
        host = try fields.decode(String.self, forKey: .host)
        port = try fields.decode(Int.self, forKey: .port)
        username = try fields.decode(String.self, forKey: .username)
        remember = try fields.decode(Bool.self, forKey: .remember)
        ovpnPath = try fields.decodeIfPresent(String.self, forKey: .ovpnPath) ?? ""
        vpnDNS = try fields.decodeIfPresent(String.self, forKey: .vpnDNS) ?? ""
        useGoogleDNSFallback = try fields.decodeIfPresent(Bool.self, forKey: .useGoogleDNSFallback) ?? true
        expiresAt = try fields.decodeIfPresent(Date.self, forKey: .expiresAt)
    }

    public static func parse(_ raw: String) throws -> (config: ProxyConfig, password: String?) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Problem("Nhập chuỗi proxy cần điền.") }
        let lower = text.lowercased()
        let hasScheme = lower.range(of: #"^[a-z][a-z0-9+.-]*://"#, options: .regularExpression) != nil
        if hasScheme && (lower.hasPrefix("socks4://") || lower.hasPrefix("socks4a://")) {
            throw Problem("Cen Browser Hub hỗ trợ giao thức HTTP, HTTPS và SOCKS5 (không hỗ trợ SOCKS4).")
        }
        var config = ProxyConfig()
        var password: String?

        // In host:port:user:password, everything after the third colon is literal.
        let colonForm = text.range(of: #"^(?:\[[^\]]+\]|[^:@]+):[0-9]+:[^:]*:"#, options: .regularExpression) != nil
        if hasScheme || (!colonForm && text.contains("@")) {
            var normalized = hasScheme ? text : "http://\(text)"
            if lower.hasPrefix("socks5h://") {
                normalized = "socks5://" + String(text.dropFirst("socks5h://".count))
            } else if lower.hasPrefix("socks://") {
                normalized = "socks5://" + String(text.dropFirst("socks://".count))
            }
            guard let comp = URLComponents(string: normalized),
                  let rawScheme = comp.scheme?.lowercased(),
                  let parsedScheme = ProxyScheme(rawValue: rawScheme), parsedScheme != .openVPN,
                  let rawHost = comp.host, !rawHost.isEmpty,
                  let parsedPort = comp.port, (1...65535).contains(parsedPort),
                  comp.path.isEmpty || comp.path == "/",
                  comp.query == nil, comp.fragment == nil else {
                throw Problem("Định dạng proxy không hợp lệ. Ví dụ: host:port:user:pass, http://user:pass@host:port hoặc socks5://user:pass@host:port")
            }
            config.scheme = parsedScheme
            config.host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
            config.port = parsedPort
            if let user = comp.user, !user.isEmpty {
                guard !user.contains(":"), !user.contains(where: \.isNewline) else {
                    throw Problem("Tên đăng nhập proxy không hợp lệ.")
                }
                config.username = user
                password = comp.password ?? ""
            }
        } else if text.hasPrefix("[") {
            guard let closeIdx = text.firstIndex(of: "]") else {
                throw Problem("Địa chỉ IPv6 proxy thiếu dấu đóng ngoặc vuông ].")
            }
            let rawHost = String(text[text.index(after: text.startIndex)..<closeIdx])
            let remainder = text[text.index(after: closeIdx)...]
            guard remainder.first == ":" else {
                throw Problem("Thiếu cổng sau địa chỉ IPv6. Ví dụ: [2001:db8::1]:8080")
            }
            let parts = remainder.dropFirst().split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard let parsedPort = Int(parts[0]), (1...65535).contains(parsedPort), parts.count == 1 || parts.count == 3 else {
                throw Problem("Định dạng proxy IPv6 không hợp lệ. Ví dụ: [2001:db8::1]:8080:user:pass")
            }
            config.scheme = .http
            config.host = rawHost.lowercased()
            config.port = parsedPort
            if parts.count == 3 {
                guard !parts[1].isEmpty else { throw Problem("Tên đăng nhập proxy không được để trống.") }
                config.username = parts[1]
                password = parts[2]
            }
        } else {
            let parts = text.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
            guard (parts.count == 2 || parts.count == 4),
                  !parts[0].isEmpty,
                  let parsedPort = Int(parts[1]), (1...65535).contains(parsedPort) else {
                throw Problem("Định dạng proxy không hợp lệ. Hỗ trợ host:port, host:port:user:pass hoặc http://user:pass@host:port")
            }
            config.scheme = .http
            config.host = parts[0].lowercased()
            config.port = parsedPort
            if parts.count == 4 {
                guard !parts[2].isEmpty, !parts[2].contains(where: \.isNewline) else {
                    throw Problem("Tên đăng nhập proxy không hợp lệ.")
                }
                config.username = parts[2]
                password = parts[3]
            }
        }

        let validHost = canonicalIP(config.host) != nil || config.host.range(
            of: #"^(?=.{1,253}$)([a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)*[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$"#,
            options: .regularExpression
        ) != nil
        guard validHost else { throw Problem("Tên máy chủ hoặc IP của proxy không hợp lệ.") }
        return (config, password)
    }

    public static func parseBatch(_ raw: String, defaultScheme: ProxyScheme = .http) throws -> [(config: ProxyConfig, password: String?)] {
        var results = [(config: ProxyConfig, password: String?)]()
        for (idx, rawLine) in raw.components(separatedBy: .newlines).enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("//") { continue }
            do {
                let hasExplicitScheme = line.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*://"#, options: .regularExpression) != nil
                var parsed = try parse(line)
                if !hasExplicitScheme && defaultScheme != .openVPN {
                    parsed.config.scheme = defaultScheme
                }
                results.append(parsed)
            } catch {
                throw Problem("Dòng \(idx + 1): \(error.localizedDescription)")
            }
        }
        guard !results.isEmpty else { throw Problem("Không tìm thấy dòng proxy nào để nhập.") }
        return results
    }
}

public struct Profile: Sendable, Codable, Identifiable, Equatable {
    public var id = UUID()
    public var name = ""
    public var email = ""
    public var favorite = false
    public var lastOpenedAt: Date?
    public var history = [ConnectionEvent]()
    public var group = ""
    public var tags = ""
    public var note = ""
    public var proxy = ProxyConfig()
    public var fingerprint = FingerprintConfig()
    public var geo = GeoSnapshot()
    public var ipMode = IPVerificationMode.strict
    public var expectedCountry = ""
    public var extensions = [String]()
    public var deletedAt: Date?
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
    public var revision = UUID()
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedID = try c.decode(UUID.self, forKey: .id)
        id = decodedID
        name = try c.decode(String.self, forKey: .name)
        email = try c.decodeIfPresent(String.self, forKey: .email) ?? ""
        favorite = try c.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
        lastOpenedAt = try c.decodeIfPresent(Date.self, forKey: .lastOpenedAt)
        history = try c.decodeIfPresent([ConnectionEvent].self, forKey: .history) ?? []
        group = try c.decodeIfPresent(String.self, forKey: .group) ?? ""
        tags = try c.decodeIfPresent(String.self, forKey: .tags) ?? ""
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        proxy = try c.decode(ProxyConfig.self, forKey: .proxy)
        if let fp = try c.decodeIfPresent(FingerprintConfig.self, forKey: .fingerprint) {
            fingerprint = fp
        } else {
            var fp = FingerprintConfig()
            fp.seed = FingerprintConfig.seedFromUUID(decodedID)
            fingerprint = fp
        }
        geo = try c.decodeIfPresent(GeoSnapshot.self, forKey: .geo) ?? GeoSnapshot()
        // Earlier workers merged data from different exit IPs into the same snapshot.
        if geo.sourceIP == nil { geo = GeoSnapshot() }
        ipMode = try c.decodeIfPresent(IPVerificationMode.self, forKey: .ipMode) ?? .strict
        expectedCountry = try c.decodeIfPresent(String.self, forKey: .expectedCountry) ?? ""
        extensions = try c.decodeIfPresent([String].self, forKey: .extensions) ?? []
        deletedAt = try c.decodeIfPresent(Date.self, forKey: .deletedAt)
        pinnedIP = try c.decodeIfPresent(String.self, forKey: .pinnedIP) ?? ""
        lastIP = try c.decodeIfPresent(String.self, forKey: .lastIP) ?? ""
        checkedAt = try c.decodeIfPresent(Date.self, forKey: .checkedAt)
        language = try c.decodeIfPresent(String.self, forKey: .language) ?? "vi"
        pages = try c.decodeIfPresent(String.self, forKey: .pages) ?? ""
        downloads = try c.decodeIfPresent(String.self, forKey: .downloads) ?? ""
        width = try c.decodeIfPresent(Int.self, forKey: .width) ?? 1200
        height = try c.decodeIfPresent(Int.self, forKey: .height) ?? 800
        x = try c.decodeIfPresent(Int.self, forKey: .x) ?? 40
        y = try c.decodeIfPresent(Int.self, forKey: .y) ?? 48
        revision = try c.decodeIfPresent(UUID.self, forKey: .revision) ?? UUID()
    }

    public var urls: [String] {
        pages.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    public var tagList: [String] {
        tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    public static func cascadePosition(index: Int) -> (x: Int, y: Int) {
        let slot = max(0, index) % 10
        return (40 + slot * 34, 48 + slot * 28)
    }

    public static func makeInteractive(existingCount: Int) -> Profile {
        var p = Profile()
        p.proxy.remember = true
        let pos = cascadePosition(index: existingCount)
        p.x = pos.x
        p.y = pos.y
        return p
    }

    public func duplicate() -> Profile {
        var copy = Profile()
        copy.name = "\(name) · bản sao"
        copy.group = group
        copy.tags = tags
        copy.language = language
        copy.pages = pages
        copy.width = width
        copy.height = height
        copy.x = x > 480 ? 40 : x + 34
        copy.y = y > 360 ? 48 : y + 28
        copy.ipMode = ipMode
        copy.expectedCountry = expectedCountry
        copy.extensions = extensions
        copy.fingerprint = fingerprint
        copy.fingerprint.seed = FingerprintConfig.randomSeed()
        return copy
    }

    public mutating func validate(allowMissingVPNFile: Bool = false) throws {
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Problem("Nhập tên profile.") }
        email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard email.isEmpty || (email.utf8.count <= 320 && email.range(of: #"^[^\s@]+@[^\s@]+$"#, options: .regularExpression) != nil)
        else { throw Problem("Email của profile không hợp lệ.") }
        proxy.host = proxy.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if proxy.host.hasPrefix("["), proxy.host.hasSuffix("]") {
            proxy.host = String(proxy.host.dropFirst().dropLast())
        }
        let validHost = canonicalIP(proxy.host) != nil || proxy.host.range(of: #"^(?=.{1,253}$)([a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)*[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$"#, options: .regularExpression) != nil
        if proxy.scheme == .openVPN {
            guard (allowMissingVPNFile && proxy.ovpnPath.isEmpty) ||
                    (proxy.ovpnPath.hasPrefix("/") && !proxy.ovpnPath.utf8.contains(0) &&
                     URL(fileURLWithPath: proxy.ovpnPath).pathExtension.lowercased() == "ovpn") else {
                throw Problem("Chọn tệp cấu hình OpenVPN (.ovpn) trên máy này.")
            }
            proxy.host = ""
            proxy.port = 0
            proxy.vpnDNS = try proxy.vpnDNSServers().joined(separator: ", ")
        } else {
            guard validHost, (1...65535).contains(proxy.port) else { throw Problem("Nhập tên máy chủ hoặc IP của proxy và cổng hợp lệ.") }
            proxy.ovpnPath = ""
            proxy.vpnDNS = ""
        }
        guard (proxy.scheme == .openVPN || !proxy.username.contains(":")),
              !proxy.username.utf8.contains(0), !proxy.username.contains(where: \.isNewline) else { throw Problem("Tên đăng nhập không hợp lệ.") }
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
        guard downloads.isEmpty || downloads.hasPrefix("/") else { throw Problem("Hãy chọn thư mục bằng đường dẫn tuyệt đối.") }
        fingerprint.customBrowserPath = fingerprint.customBrowserPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard fingerprint.customBrowserPath.isEmpty || fingerprint.customBrowserPath.hasPrefix("/") else {
            throw Problem("Đường dẫn ứng dụng trình duyệt phải là đường dẫn tuyệt đối.")
        }
        guard FingerprintConfig.supportedBrands.contains(fingerprint.brand) else {
            throw Problem("Thương hiệu trình duyệt không hợp lệ.")
        }
        guard fingerprint.hardwareConcurrency == 0 || (2...64).contains(fingerprint.hardwareConcurrency) else {
            throw Problem("Số nhân CPU giả lập không hợp lệ.")
        }
        guard fingerprint.deviceMemory == 0 || (2...128).contains(fingerprint.deviceMemory) else {
            throw Problem("Dung lượng RAM giả lập không hợp lệ.")
        }
        expectedCountry = expectedCountry.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if !expectedCountry.isEmpty {
            guard expectedCountry.range(of: #"^[A-Z]{2}$"#, options: .regularExpression) != nil else {
                throw Problem("Mã quốc gia khóa IP cần gồm 2 chữ cái (ví dụ US, VN, JP).")
            }
        }
        extensions = extensions.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard extensions.allSatisfy({ $0.hasPrefix("/") && !$0.utf8.contains(0) }) else {
            throw Problem("Đường dẫn tiện ích mở rộng phải là đường dẫn tuyệt đối hợp lệ.")
        }
        fingerprint.manualTimezone = fingerprint.manualTimezone.trimmingCharacters(in: .whitespacesAndNewlines)
        if !fingerprint.autoGeo && !fingerprint.manualTimezone.isEmpty {
            guard GeoCatalog.isValidTimezone(fingerprint.manualTimezone) else {
                throw Problem("Múi giờ không hợp lệ, ví dụ America/New_York hoặc Asia/Tokyo.")
            }
        }
    }
}

public struct ProfileBackup: Sendable, Codable {
    public var version = 3
    public var exportedAt = Date()
    public var profiles: [Profile]
    public init(profiles: [Profile]) {
        self.profiles = profiles.map { p in
            var clean = p
            clean.proxy.remember = false
            clean.proxy.ovpnPath = ""
            clean.fingerprint.customBrowserPath = ""
            clean.extensions = []
            clean.deletedAt = nil
            clean.history = []
            return clean
        }
    }
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }
    public static func decode(_ data: Data) throws -> [Profile] {
        let iso = JSONDecoder()
        iso.dateDecodingStrategy = .iso8601
        if let wrapped = try? iso.decode(ProfileBackup.self, from: data) { return wrapped.profiles }
        if let list = try? iso.decode([Profile].self, from: data) { return list }
        let standard = JSONDecoder()
        if let wrapped = try? standard.decode(ProfileBackup.self, from: data) { return wrapped.profiles }
        return try standard.decode([Profile].self, from: data)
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

public struct Row: Sendable, Codable, Identifiable, Equatable {
    public var profile: Profile
    public var phase: Phase
    public var message: String
    public var pending: Bool
    public var measured: String
    public var activeIP: String
    public var activeEngine: String
    public var id: UUID { profile.id }
    public init(_ profile: Profile, _ phase: Phase, _ message: String, _ pending: Bool, _ measured: String, _ activeIP: String, _ activeEngine: String = "") {
        self.profile = profile; self.phase = phase; self.message = message
        self.pending = pending; self.measured = measured; self.activeIP = activeIP
        self.activeEngine = activeEngine
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        profile = try c.decode(Profile.self, forKey: .profile)
        phase = try c.decode(Phase.self, forKey: .phase)
        message = try c.decode(String.self, forKey: .message)
        pending = try c.decode(Bool.self, forKey: .pending)
        measured = try c.decode(String.self, forKey: .measured)
        activeIP = try c.decode(String.self, forKey: .activeIP)
        activeEngine = try c.decodeIfPresent(String.self, forKey: .activeEngine) ?? ""
    }
}

public enum Action: String, Sendable, Codable {
    case list, save, delete, importProfiles, open, check, pin, retry, close, shutdown
    case restart, setGroup, setTags, favorite, clearHistory, diskUsage, clearCache, restore, saveProxy, removeProxy
    case trash, restoreTrash, deleteTrash, emptyTrash
    case scanOrphans, cleanOrphan, recoverOrphan
    case importProxies, checkProxy, assignProxy
    case exportCookies, importCookies, clearCookies
    case saveExtensions
    case exportEncrypted, importEncrypted
    case arrangeWindows, openDiagnostics
    case configureAutomation
}

public struct Request: Sendable, Codable {
    public var action: Action
    public var id: UUID?
    public var profile: Profile?
    public var profiles: [Profile]?
    public var password: String?
    public var removeData: Bool?
    public var ids: [UUID]?
    public var group: String?
    public var tags: String?
    public var proxyEntry: ProxyEntry?
    public var batchText: String?
    public var defaultScheme: ProxyScheme?
    public var cookieText: String?
    public var cookieFormat: CookieExportFormat?
    public var globalExtensions: [ExtensionEntry]?
    public var encryptedData: Data?
    public var includeSessions: Bool?
    public var windowLayout: WindowLayout?
    public var screenBounds: ScreenBounds?
    public var automation: AutomationConfig?
    public var snapshot: UUID?
    public var keepDownloads: Bool?
    public var isNew: Bool?
    public var supportsPages: Bool? = true
    public init(_ action: Action, id: UUID? = nil, profile: Profile? = nil, profiles: [Profile]? = nil, password: String? = nil, removeData: Bool? = nil) {
        self.action = action; self.id = id; self.profile = profile
        self.profiles = profiles; self.password = password; self.removeData = removeData
    }
}

public struct Reply: Sendable, Codable {
    public var supportsHTTPProxy: Bool? = true
    public var workerVersion: Int? = currentWorkerVersion
    public var antidetectAvailable: Bool?
    public var antidetectName: String?
    public var rows: [Row]
    public var trashed: [Profile]?
    public var orphans: [OrphanedDataInfo]?
    public var proxyHealth: [UUID: ProxyHealth]?
    public var cookieText: String?
    public var cookieCount: Int?
    public var globalExtensions: [ExtensionEntry]?
    public var encryptedData: Data?
    public var automationStatus: AutomationStatus?
    public var importedCount: Int?
    public var error: String?
    public var snapshot: UUID?
    public var unchanged: Bool?
    public var sequence: UInt64?
    public var workerID: UUID?
    public var usage: DiskUsage?
    public var proxies: [ProxyEntry]?
    public var recovery: String?
    public var backups: [BackupInfo]?
    public var moreRows: Bool?
    public init(_ rows: [Row] = [], importedCount: Int? = nil, antidetectAvailable: Bool? = nil, antidetectName: String? = nil, error: String? = nil) {
        self.rows = rows; self.importedCount = importedCount
        self.antidetectAvailable = antidetectAvailable; self.antidetectName = antidetectName
        self.error = error
    }
}
