import Foundation
import CryptoKit
import CommonCrypto

public enum IPVerificationMode: String, Sendable, Codable, CaseIterable {
    case strict
    case autoPin
    case rotating

    public var title: String {
        switch self {
        case .strict: return "Ghim IP cố định (Xác nhận thủ công)"
        case .autoPin: return "Tự động ghim IP cố định lần đầu"
        case .rotating: return "Proxy xoay IP (Động)"
        }
    }

    public var shortTitle: String {
        switch self {
        case .strict: return "Ghim IP"
        case .autoPin: return "Tự ghim"
        case .rotating: return "IP xoay"
        }
    }
}

public enum WebRTCPolicy: String, Sendable, Codable, CaseIterable {
    case disableNonProxiedUDP = "disable_non_proxied_udp"
    case publicOnly = "default_public_interface_only"
    case disabled = "disable_non_proxied_udp_strict"

    public var title: String {
        switch self {
        case .disableNonProxiedUDP: return "Qua Proxy · Chặn rò rỉ UDP (Khuyên dùng)"
        case .publicOnly: return "Chỉ dùng giao diện mạng công cộng"
        case .disabled: return "Khóa chặt đường truyền WebRTC phụ"
        }
    }

    public var chromiumPolicy: String {
        switch self {
        case .disableNonProxiedUDP, .disabled: return "disable_non_proxied_udp"
        case .publicOnly: return "default_public_interface_only"
        }
    }
}

public enum CookieExportFormat: String, Sendable, Codable, CaseIterable {
    case json
    case netscape
}

public struct BrowserCookie: Sendable, Codable, Equatable, Identifiable {
    public var name: String
    public var value: String
    public var domain: String
    public var path: String
    public var expires: Double?
    public var httpOnly: Bool
    public var secure: Bool
    public var sameSite: String?

    public var id: String { "\(domain)|\(path)|\(name)" }

    public init(name: String, value: String, domain: String, path: String = "/",
                expires: Double? = nil, httpOnly: Bool = false, secure: Bool = false, sameSite: String? = nil) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path.isEmpty ? "/" : path
        self.expires = expires
        self.httpOnly = httpOnly
        self.secure = secure
        self.sameSite = sameSite
    }
}

public enum CookieCodec {
    public static func decode(_ raw: String) throws -> [BrowserCookie] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw Problem("Nội dung cookie đang để trống.") }
        if trimmed.first == "[" || trimmed.first == "{" {
            return try decodeJSON(Data(trimmed.utf8))
        }
        return try decodeNetscape(trimmed)
    }

    public static func decodeJSON(_ data: Data) throws -> [BrowserCookie] {
        let root = try JSONSerialization.jsonObject(with: data)
        let items: [[String: Any]]
        if let list = root as? [[String: Any]] {
            items = list
        } else if let obj = root as? [String: Any], let list = obj["cookies"] as? [[String: Any]] {
            items = list
        } else {
            throw Problem("JSON cookie cần là một mảng các đối tượng cookie.")
        }
        var cookies = [BrowserCookie]()
        for (idx, item) in items.enumerated() {
            guard let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                  let domain = (item["domain"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !domain.isEmpty else {
                throw Problem("Cookie thứ \(idx + 1) thiếu trường name hoặc domain.")
            }
            let value = (item["value"] as? String) ?? ""
            let path = (item["path"] as? String) ?? "/"
            let httpOnly = (item["httpOnly"] as? Bool) ?? false
            let secure = (item["secure"] as? Bool) ?? false
            let isSession = (item["session"] as? Bool) == true
            var expires: Double?
            if !isSession {
                if let exp = (item["expirationDate"] as? NSNumber)?.doubleValue ?? (item["expires"] as? NSNumber)?.doubleValue, exp > 0 {
                    expires = exp
                }
            }
            let rawSameSite = ((item["sameSite"] as? String) ?? "").lowercased()
            let sameSite: String?
            switch rawSameSite {
            case "strict": sameSite = "Strict"
            case "lax": sameSite = "Lax"
            case "no_restriction", "none": sameSite = "None"
            default: sameSite = nil
            }
            cookies.append(BrowserCookie(name: name, value: value, domain: domain, path: path,
                                         expires: expires, httpOnly: httpOnly, secure: secure || sameSite == "None", sameSite: sameSite))
        }
        guard !cookies.isEmpty else { throw Problem("Không tìm thấy cookie nào trong dữ liệu JSON.") }
        return cookies
    }

    public static func decodeNetscape(_ text: String) throws -> [BrowserCookie] {
        var cookies = [BrowserCookie]()
        for (idx, rawLine) in text.components(separatedBy: .newlines).enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            var httpOnly = false
            var working = line
            if working.hasPrefix("#HttpOnly_") {
                httpOnly = true
                working = String(working.dropFirst("#HttpOnly_".count))
            } else if working.hasPrefix("#") {
                continue
            }
            let parts = working.components(separatedBy: "\t")
            guard parts.count >= 7 else {
                throw Problem("Dòng \(idx + 1) không đúng định dạng Netscape (cần 7 cột ngăn cách bằng phím Tab).")
            }
            let domain = parts[0].trimmingCharacters(in: .whitespaces)
            let path = parts[2].trimmingCharacters(in: .whitespaces)
            let secure = parts[3].trimmingCharacters(in: .whitespaces).uppercased() == "TRUE"
            let rawExp = Double(parts[4].trimmingCharacters(in: .whitespaces)) ?? 0
            let name = parts[5].trimmingCharacters(in: .whitespaces)
            let value = parts[6...].joined(separator: "\t")
            guard !domain.isEmpty, !name.isEmpty else {
                throw Problem("Dòng \(idx + 1) thiếu domain hoặc tên cookie.")
            }
            cookies.append(BrowserCookie(name: name, value: value, domain: domain, path: path.isEmpty ? "/" : path,
                                         expires: rawExp > 0 ? rawExp : nil, httpOnly: httpOnly, secure: secure))
        }
        guard !cookies.isEmpty else { throw Problem("Không tìm thấy cookie hợp lệ nào ở định dạng Netscape.") }
        return cookies
    }

    public static func encodeJSON(_ cookies: [BrowserCookie]) throws -> String {
        let objects: [[String: Any]] = cookies.map { c in
            var dict: [String: Any] = [
                "name": c.name,
                "value": c.value,
                "domain": c.domain,
                "hostOnly": !c.domain.hasPrefix("."),
                "path": c.path,
                "secure": c.secure,
                "httpOnly": c.httpOnly,
                "session": c.expires == nil
            ]
            if let exp = c.expires, exp > 0 { dict["expirationDate"] = exp }
            if let sameSite = c.sameSite { dict["sameSite"] = sameSite }
            return dict
        }
        let data = try JSONSerialization.data(withJSONObject: objects, options: [.prettyPrinted, .sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    public static func encodeNetscape(_ cookies: [BrowserCookie]) -> String {
        var lines = ["# Netscape HTTP Cookie File", "# Generated by Cen Browser Hub"]
        for c in cookies {
            let prefix = c.httpOnly ? "#HttpOnly_" : ""
            let includeSubdomains = c.domain.hasPrefix(".") ? "TRUE" : "FALSE"
            let secure = c.secure ? "TRUE" : "FALSE"
            let exp = c.expires.map { String(Int64($0.rounded())) } ?? "0"
            let cleanValue = c.value.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
            lines.append("\(prefix)\(c.domain)\t\(includeSubdomains)\t\(c.path)\t\(secure)\t\(exp)\t\(c.name)\t\(cleanValue)")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

public struct ProxyHealth: Sendable, Codable, Equatable {
    public var reachable: Bool
    public var ip: String
    public var countryCode: String
    public var timezone: String
    public var latencyMs: Int
    public var error: String?
    public var checkedAt: Date

    public init(reachable: Bool, ip: String = "", countryCode: String = "", timezone: String = "",
                latencyMs: Int = 0, error: String? = nil, checkedAt: Date = Date()) {
        self.reachable = reachable
        self.ip = ip
        self.countryCode = countryCode
        self.timezone = timezone
        self.latencyMs = latencyMs
        self.error = error
        self.checkedAt = checkedAt
    }
}

public struct OrphanedDataInfo: Sendable, Codable, Equatable, Identifiable {
    public var id: UUID
    public var size: Int64
    public var modifiedAt: Date

    public init(id: UUID, size: Int64, modifiedAt: Date) {
        self.id = id
        self.size = size
        self.modifiedAt = modifiedAt
    }
}

public struct ExtensionEntry: Sendable, Codable, Equatable, Identifiable {
    public var path: String
    public var name: String
    public var version: String
    public var enabled: Bool
    public var valid: Bool

    public var id: String { path }

    public init(path: String, name: String = "", version: String = "", enabled: Bool = true, valid: Bool = true) {
        self.path = path
        self.name = name
        self.version = version
        self.enabled = enabled
        self.valid = valid
    }

    public static func inspect(at rawPath: String, enabled: Bool = true) -> ExtensionEntry {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let dir = URL(fileURLWithPath: trimmed).standardizedFileURL
        let manifest = dir.appendingPathComponent("manifest.json")
        guard trimmed.hasPrefix("/"),
              let data = try? Data(contentsOf: manifest),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return ExtensionEntry(path: dir.path, name: dir.lastPathComponent, version: "", enabled: enabled, valid: false)
        }
        let rawName = (obj["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? dir.lastPathComponent
        let displayName = rawName.hasPrefix("__MSG_") ? dir.lastPathComponent : rawName
        let version = (obj["version"] as? String) ?? ""
        return ExtensionEntry(path: dir.path, name: displayName, version: version, enabled: enabled, valid: true)
    }
}

public struct AutomationConfig: Sendable, Codable, Equatable {
    public var enabled = false
    public var port = 45678
    public var token = AutomationConfig.generateToken()

    public init(enabled: Bool = false, port: Int = 45678, token: String = AutomationConfig.generateToken()) {
        self.enabled = enabled
        self.port = port
        self.token = token
    }

    public static func generateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

public struct AutomationStatus: Sendable, Codable, Equatable {
    public var config: AutomationConfig
    public var listeningPort: Int?
    public var lastError: String?

    public init(config: AutomationConfig = AutomationConfig(), listeningPort: Int? = nil, lastError: String? = nil) {
        self.config = config
        self.listeningPort = listeningPort
        self.lastError = lastError
    }
}

public enum WindowLayout: String, Sendable, Codable, CaseIterable {
    case grid
    case cascade
}

public struct ScreenBounds: Sendable, Codable, Equatable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int

    public init(x: Int = 0, y: Int = 25, width: Int = 1440, height: Int = 875) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public struct EncryptedBackupPayload: Sendable, Codable {
    public var version = 1
    public var exportedAt = Date()
    public var profiles: [Profile]
    public var profilePasswords: [UUID: String]
    public var proxies: [ProxyEntry]
    public var proxyPasswords: [UUID: String]
    public var globalExtensions: [ExtensionEntry]
    public var sessionFiles: [UUID: [String: Data]]?

    public init(profiles: [Profile], profilePasswords: [UUID: String], proxies: [ProxyEntry],
                proxyPasswords: [UUID: String], globalExtensions: [ExtensionEntry],
                sessionFiles: [UUID: [String: Data]]? = nil) {
        self.profiles = profiles
        self.profilePasswords = profilePasswords
        self.proxies = proxies
        self.proxyPasswords = proxyPasswords
        self.globalExtensions = globalExtensions
        self.sessionFiles = sessionFiles
    }
}

public enum EncryptedBackup {
    private struct Envelope: Codable {
        var format = "cenbrowserhub-encrypted-v1"
        var iterations = 200_000
        var salt: Data
        var nonce: Data
        var ciphertext: Data
        var tag: Data
    }

    private static func deriveKey(passphrase: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        let passwordBytes = Array(passphrase.utf8)
        guard passwordBytes.count >= 4 else {
            throw Problem("Mật khẩu bảo vệ bản sao lưu cần ít nhất 4 ký tự.")
        }
        var derived = [UInt8](repeating: 0, count: 32)
        let status = salt.withUnsafeBytes { saltBuf -> Int32 in
            guard let saltPtr = saltBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return -1 }
            return CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2),
                passphrase,
                passwordBytes.count,
                saltPtr,
                salt.count,
                CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                UInt32(iterations),
                &derived,
                derived.count
            )
        }
        guard status == kCCSuccess else { throw Problem("Không tạo được khóa mã hóa cho bản sao lưu.") }
        return SymmetricKey(data: Data(derived))
    }

    public static func seal(_ payload: EncryptedBackupPayload, passphrase: String) throws -> Data {
        var saltBytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, saltBytes.count, &saltBytes) == errSecSuccess else {
            throw Problem("Không khởi tạo được muối ngẫu nhiên cho bản sao lưu.")
        }
        let salt = Data(saltBytes)
        let iterations = 200_000
        let key = try deriveKey(passphrase: passphrase, salt: salt, iterations: iterations)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let plaintext = try encoder.encode(payload)
        let sealed = try AES.GCM.seal(plaintext, using: key)
        let envelope = Envelope(iterations: iterations, salt: salt, nonce: Data(sealed.nonce),
                                ciphertext: sealed.ciphertext, tag: sealed.tag)
        let out = JSONEncoder()
        out.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try out.encode(envelope)
    }

    public static func open(_ data: Data, passphrase: String) throws -> EncryptedBackupPayload {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              envelope.format == "cenbrowserhub-encrypted-v1",
              (50_000...2_000_000).contains(envelope.iterations),
              envelope.salt.count >= 16 else {
            throw Problem("Tệp không phải bản sao lưu mã hóa hợp lệ của Cen Browser Hub.")
        }
        let key = try deriveKey(passphrase: passphrase, salt: envelope.salt, iterations: envelope.iterations)
        do {
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: envelope.nonce),
                                            ciphertext: envelope.ciphertext, tag: envelope.tag)
            let plaintext = try AES.GCM.open(box, using: key)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(EncryptedBackupPayload.self, from: plaintext)
        } catch {
            throw Problem("Mật khẩu giải mã không đúng hoặc tệp sao lưu đã bị hỏng.")
        }
    }
}

public enum DiagnosticsHTML {
    private static func esc(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    public static func render(profile: Profile, activeIP: String, engineName: String) -> String {
        let env = GeoCatalog.resolveEnvironment(for: profile)
        let ipText = activeIP.isEmpty ? (profile.lastIP.isEmpty ? "Chưa xác định" : profile.lastIP) : activeIP
        let locationText = [profile.geo.countryCode, profile.geo.timezone].filter { !$0.isEmpty }.joined(separator: " · ")
        let modeText = profile.ipMode.title + (profile.ipMode == .rotating && !profile.expectedCountry.isEmpty ? " (Khóa \(profile.expectedCountry))" : "")
        return """
        <!DOCTYPE html>
        <html lang="vi">
        <head>
        <meta charset="utf-8">
        <title>Chẩn đoán vân tay · \(esc(profile.name))</title>
        <style>
        :root { color-scheme: light dark; --accent: #087a70; --bg: #f5f7f8; --card: #ffffff; --text: #152026; --muted: #5f6f78; --border: #dce3e6; }
        @media (prefers-color-scheme: dark) {
          :root { --accent: #22b8aa; --bg: #0f1417; --card: #172025; --text: #ecf2f5; --muted: #93a4ae; --border: #27353d; }
        }
        * { box-sizing: border-box; }
        body { margin: 0; font: 14px/1.5 -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif; background: var(--bg); color: var(--text); padding: 28px; }
        .wrap { max-width: 980px; margin: 0 auto; }
        .hero { background: var(--card); border: 1px solid var(--border); border-radius: 14px; padding: 20px 24px; display: flex; justify-content: space-between; align-items: center; gap: 16px; margin-bottom: 18px; }
        h1 { margin: 0 0 4px; font-size: 21px; }
        .sub { color: var(--muted); font-size: 13px; }
        .pill { background: color-mix(in srgb, var(--accent) 16%, transparent); color: var(--accent); padding: 6px 12px; border-radius: 999px; font-weight: 600; font-size: 13px; white-space: nowrap; }
        .grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(300px, 1fr)); gap: 16px; }
        .card { background: var(--card); border: 1px solid var(--border); border-radius: 12px; padding: 16px 18px; }
        .card h2 { margin: 0 0 12px; font-size: 14px; text-transform: uppercase; letter-spacing: .04em; color: var(--muted); }
        dl { margin: 0; display: grid; grid-template-columns: 135px 1fr; row-gap: 8px; column-gap: 10px; }
        dt { color: var(--muted); }
        dd { margin: 0; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 12.5px; word-break: break-word; }
        .ok { color: #16a34a; font-weight: 600; }
        .warn { color: #d97706; font-weight: 600; }
        </style>
        </head>
        <body>
        <div class="wrap">
          <div class="hero">
            <div>
              <h1>\(esc(profile.name))</h1>
              <div class="sub">\(esc(profile.proxy.endpointLabel)) · \(esc(modeText)) · Seed #\(profile.fingerprint.seed)</div>
            </div>
            <div class="pill">\(esc(engineName.isEmpty ? "Trình duyệt đang hoạt động" : engineName))</div>
          </div>
          <div class="grid">
            <div class="card">
              <h2>Đường truyền &amp; Vị trí IP</h2>
              <dl>
                <dt>IP phiên hiện tại</dt><dd>\(esc(ipText))</dd>
                <dt>Vị trí đã xác minh</dt><dd>\(esc(locationText.isEmpty ? "—" : locationText))</dd>
                <dt>Múi giờ mục tiêu</dt><dd>\(esc(env.timezone.isEmpty ? "Theo hệ thống" : env.timezone))</dd>
                <dt>Locale mục tiêu</dt><dd>\(esc(env.locale)) (\(esc(env.acceptLanguage)))</dd>
                <dt>WebRTC ICE</dt><dd id="webrtc">Đang kiểm tra…</dd>
              </dl>
            </div>
            <div class="card">
              <h2>Môi trường JavaScript</h2>
              <dl>
                <dt>Múi giờ Intl</dt><dd id="tz">…</dd>
                <dt>Giờ cục bộ Date</dt><dd id="date">…</dd>
                <dt>Ngôn ngữ</dt><dd id="lang">…</dd>
                <dt>Hệ điều hành</dt><dd id="plat">…</dd>
                <dt>CPU / Bộ nhớ</dt><dd id="hw">…</dd>
                <dt>Webdriver</dt><dd id="wd">…</dd>
              </dl>
            </div>
            <div class="card">
              <h2>Mã băm Vân tay phần cứng</h2>
              <dl>
                <dt>Canvas 2D</dt><dd id="canvas">…</dd>
                <dt>WebGL Pixels</dt><dd id="webgl">…</dd>
                <dt>WebGL Renderer</dt><dd id="renderer">…</dd>
                <dt>AudioContext</dt><dd id="audio">…</dd>
                <dt>DOM ClientRects</dt><dd id="rects">…</dd>
                <dt>Font Metrics</dt><dd id="fonts">…</dd>
              </dl>
            </div>
            <div class="card">
              <h2>Định danh Trình duyệt</h2>
              <dl>
                <dt>User-Agent</dt><dd id="ua">…</dd>
                <dt>Client Hints</dt><dd id="ch">…</dd>
                <dt>Màn hình / Cửa sổ</dt><dd id="scr">…</dd>
              </dl>
            </div>
          </div>
        </div>
        <script>
        (async () => {
          const set = (id, v, cls) => { const el = document.getElementById(id); el.textContent = v; if (cls) el.className = cls; };
          const hash = bytes => { let r = 2166136261; for (const b of bytes) r = Math.imul(r ^ b, 16777619); return (r >>> 0).toString(16).padStart(8, '0'); };
          const hashText = s => hash(new TextEncoder().encode(s));
          set('tz', Intl.DateTimeFormat().resolvedOptions().timeZone);
          set('date', new Date().toString());
          set('lang', navigator.language + ' [' + (navigator.languages || []).join(', ') + ']');
          set('plat', navigator.platform);
          set('hw', (navigator.hardwareConcurrency || '?') + ' nhân · ' + (navigator.deviceMemory ? navigator.deviceMemory + ' GB RAM' : 'RAM mặc định'));
          set('wd', navigator.webdriver ? 'true (Lộ cờ tự động hóa)' : 'false (An toàn)', navigator.webdriver ? 'warn' : 'ok');
          set('ua', navigator.userAgent);
          set('ch', navigator.userAgentData ? navigator.userAgentData.brands.map(b => b.brand + ' ' + b.version).join(', ') + ' · ' + navigator.userAgentData.platform : 'Không có');
          set('scr', screen.width + '×' + screen.height + ' (Cửa sổ ' + innerWidth + '×' + innerHeight + ', DPR ' + devicePixelRatio + ')');

          try {
            const c = document.createElement('canvas'); c.width = 320; c.height = 80;
            const ctx = c.getContext('2d');
            const g = ctx.createLinearGradient(0, 0, 320, 80); g.addColorStop(0, '#129abc'); g.addColorStop(1, '#f07a21');
            ctx.fillStyle = g; ctx.fillRect(0, 0, 320, 80);
            ctx.font = '19px Arial'; ctx.fillStyle = '#314159'; ctx.fillText('Cen Browser Hub fingerprint 0123456789', 7, 37);
            set('canvas', hashText(c.toDataURL()));
            const f = ['Arial', 'Times New Roman', 'Courier New', 'Helvetica', 'Verdana'].map(n => { ctx.font = '20px "' + n + '"'; return [n, ctx.measureText('mmmmmmmmmmlli0123').width]; });
            set('fonts', hashText(JSON.stringify(f)));
          } catch (e) { set('canvas', 'Lỗi: ' + e.message); }

          try {
            const g = document.createElement('canvas'); g.width = 64; g.height = 64;
            const gl = g.getContext('webgl');
            const sh = (k, s) => { const o = gl.createShader(k); gl.shaderSource(o, s); gl.compileShader(o); return o; };
            const p = gl.createProgram();
            gl.attachShader(p, sh(gl.VERTEX_SHADER, 'attribute vec2 p; void main(){gl_Position=vec4(p,0.,1.);}'));
            gl.attachShader(p, sh(gl.FRAGMENT_SHADER, 'precision mediump float; void main(){gl_FragColor=vec4(gl_FragCoord.xy/64.,.37,1.);}'));
            gl.linkProgram(p); gl.useProgram(p);
            gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
            gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1,-1,1,-1,0,1]), gl.STATIC_DRAW);
            const loc = gl.getAttribLocation(p, 'p'); gl.vertexAttribPointer(loc, 2, gl.FLOAT, false, 0, 0); gl.enableVertexAttribArray(loc);
            gl.drawArrays(gl.TRIANGLES, 0, 3);
            const px = new Uint8Array(64 * 64 * 4); gl.readPixels(0, 0, 64, 64, gl.RGBA, gl.UNSIGNED_BYTE, px);
            const dbg = gl.getExtension('WEBGL_debug_renderer_info');
            set('webgl', hash(px));
            set('renderer', dbg ? gl.getParameter(dbg.UNMASKED_RENDERER_WEBGL) : gl.getParameter(gl.RENDERER));
          } catch (e) { set('webgl', 'Không khả dụng'); }

          try {
            const ac = new OfflineAudioContext(1, 44100, 44100);
            const osc = ac.createOscillator(); osc.type = 'triangle'; osc.frequency.value = 10000;
            const cmp = ac.createDynamicsCompressor(); osc.connect(cmp); cmp.connect(ac.destination); osc.start(0);
            const buf = await ac.startRendering();
            set('audio', hash(new Uint8Array(buf.getChannelData(0).buffer)));
          } catch (e) { set('audio', 'Không khả dụng'); }

          try {
            const sp = document.createElement('span');
            sp.textContent = 'Cen Browser Hub deterministic measurement 0123456789';
            sp.style.cssText = 'position:absolute;left:17.25px;top:23.5px;font:17px Arial;transform:rotate(3deg);white-space:nowrap';
            document.body.append(sp);
            const r = sp.getBoundingClientRect();
            set('rects', hashText(JSON.stringify([r.x, r.y, r.width, r.height])));
            sp.remove();
          } catch (e) { set('rects', 'Lỗi'); }

          try {
            const ips = new Set();
            const pc = new RTCPeerConnection({iceServers: []});
            pc.createDataChannel('check');
            pc.onicecandidate = ev => {
              if (!ev.candidate || !ev.candidate.candidate) return;
              const m = ev.candidate.candidate.match(/([0-9]{1,3}(?:\\.[0-9]{1,3}){3}|[a-f0-9:]+\\.local)/i);
              if (m) ips.add(m[1]);
            };
            await pc.setLocalDescription(await pc.createOffer());
            await new Promise(r => setTimeout(r, 600));
            pc.close();
            const found = [...ips].filter(x => !x.endsWith('.local'));
            set('webrtc', found.length ? 'Lộ IP cục bộ: ' + found.join(', ') : 'Không lộ IP LAN/UDP trực tiếp (An toàn)', found.length ? 'warn' : 'ok');
          } catch (e) { set('webrtc', 'Đã chặn hoàn toàn', 'ok'); }
        })();
        </script>
        </body>
        </html>
        """
    }
}
