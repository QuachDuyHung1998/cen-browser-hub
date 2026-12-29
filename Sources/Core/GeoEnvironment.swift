import Foundation

public enum BrowserKind: String, Sendable, Codable, CaseIterable {
    case auto, antidetect, chrome
    public var title: String {
        switch self {
        case .auto: return "Tự động (ưu tiên Antidetect)"
        case .antidetect: return "Antidetect Chromium (C++)"
        case .chrome: return "Google Chrome chuẩn"
        }
    }
}

public enum PlatformKind: String, Sendable, Codable, CaseIterable {
    case macos, windows, linux
    public var title: String {
        switch self {
        case .macos: return "macOS"
        case .windows: return "Windows"
        case .linux: return "Linux"
        }
    }
}

public struct FingerprintConfig: Sendable, Codable, Equatable {
    public static let supportedBrands = ["Chrome", "Edge", "Opera", "Vivaldi"]
    public static let coreChoices = [0, 4, 8, 10, 12, 16]
    public static let memoryChoices = [0, 4, 8, 16, 32]

    public var browser = BrowserKind.auto
    public var customBrowserPath = ""
    public var seed: UInt32 = FingerprintConfig.randomSeed()
    public var platform = PlatformKind.macos
    public var brand = "Chrome"
    public var hardwareConcurrency = 8
    public var deviceMemory = 0
    public var webrtcPolicy = WebRTCPolicy.disableNonProxiedUDP
    public var autoGeo = true
    public var manualTimezone = ""
    public var autoLanguage = true
    public var spoofGeolocation = true

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        browser = try c.decodeIfPresent(BrowserKind.self, forKey: .browser) ?? .auto
        customBrowserPath = try c.decodeIfPresent(String.self, forKey: .customBrowserPath) ?? ""
        seed = try c.decodeIfPresent(UInt32.self, forKey: .seed) ?? FingerprintConfig.randomSeed()
        platform = try c.decodeIfPresent(PlatformKind.self, forKey: .platform) ?? .macos
        brand = try c.decodeIfPresent(String.self, forKey: .brand) ?? "Chrome"
        hardwareConcurrency = try c.decodeIfPresent(Int.self, forKey: .hardwareConcurrency) ?? 8
        deviceMemory = try c.decodeIfPresent(Int.self, forKey: .deviceMemory) ?? 0
        webrtcPolicy = try c.decodeIfPresent(WebRTCPolicy.self, forKey: .webrtcPolicy) ?? .disableNonProxiedUDP
        autoGeo = try c.decodeIfPresent(Bool.self, forKey: .autoGeo) ?? true
        manualTimezone = try c.decodeIfPresent(String.self, forKey: .manualTimezone) ?? ""
        autoLanguage = try c.decodeIfPresent(Bool.self, forKey: .autoLanguage) ?? true
        spoofGeolocation = try c.decodeIfPresent(Bool.self, forKey: .spoofGeolocation) ?? true
    }

    public static func randomSeed() -> UInt32 {
        UInt32.random(in: 100_000...2_147_483_647)
    }

    public static func seedFromUUID(_ id: UUID) -> UInt32 {
        let u = id.uuid
        let raw = (UInt32(u.0) << 24) | (UInt32(u.1) << 16) | (UInt32(u.2) << 8) | UInt32(u.3)
        let bounded = raw & 0x7FFF_FFFF
        return bounded < 100_000 ? bounded + 100_000 : bounded
    }
}

public struct GeoSnapshot: Sendable, Codable, Equatable {
    public var sourceIP: String?
    public var timezone = ""
    public var countryCode = ""
    public var latitude: Double?
    public var longitude: Double?
    public init(timezone: String = "", countryCode: String = "", latitude: Double? = nil, longitude: Double? = nil) {
        self.timezone = timezone
        self.countryCode = countryCode
        self.latitude = latitude
        self.longitude = longitude
    }
}

public struct BrowserEnvironment: Sendable, Equatable {
    public var timezone: String
    public var locale: String
    public var acceptLanguage: String
    public var latitude: Double?
    public var longitude: Double?
    public var accuracy: Double
    public init(timezone: String = "", locale: String = "vi-VN", acceptLanguage: String = "vi-VN,vi", latitude: Double? = nil, longitude: Double? = nil, accuracy: Double = 45) {
        self.timezone = timezone
        self.locale = locale
        self.acceptLanguage = acceptLanguage
        self.latitude = latitude
        self.longitude = longitude
        self.accuracy = accuracy
    }
}

public enum GeoCatalog {
    public static let commonTimezones: [String] = [
        "Asia/Ho_Chi_Minh", "Asia/Bangkok", "Asia/Singapore", "Asia/Tokyo",
        "Asia/Seoul", "Asia/Taipei", "Asia/Hong_Kong", "Asia/Manila",
        "Asia/Jakarta", "Asia/Kolkata", "Asia/Dubai",
        "Europe/London", "Europe/Paris", "Europe/Berlin", "Europe/Amsterdam",
        "Europe/Madrid", "Europe/Rome", "Europe/Warsaw", "Europe/Zurich",
        "America/New_York", "America/Chicago", "America/Denver",
        "America/Los_Angeles", "America/Toronto", "America/Vancouver",
        "America/Sao_Paulo", "America/Mexico_City",
        "Australia/Sydney", "Australia/Melbourne", "Pacific/Auckland"
    ]

    private static let countryLocales: [String: (locale: String, accept: String)] = [
        "VN": ("vi-VN", "vi-VN,vi,en-US,en"),
        "US": ("en-US", "en-US,en"),
        "GB": ("en-GB", "en-GB,en-US,en"),
        "CA": ("en-CA", "en-CA,en-US,en"),
        "AU": ("en-AU", "en-AU,en-US,en"),
        "NZ": ("en-NZ", "en-NZ,en-US,en"),
        "IE": ("en-IE", "en-IE,en-GB,en"),
        "SG": ("en-SG", "en-SG,en-US,en"),
        "PH": ("en-PH", "en-PH,en-US,en"),
        "IN": ("en-IN", "en-IN,en-US,en"),
        "MY": ("ms-MY", "ms-MY,ms,en-US,en"),
        "JP": ("ja-JP", "ja-JP,ja,en-US,en"),
        "KR": ("ko-KR", "ko-KR,ko,en-US,en"),
        "TW": ("zh-TW", "zh-TW,zh,en-US,en"),
        "HK": ("zh-HK", "zh-HK,zh-TW,en-US,en"),
        "CN": ("zh-CN", "zh-CN,zh,en-US,en"),
        "TH": ("th-TH", "th-TH,th,en-US,en"),
        "ID": ("id-ID", "id-ID,id,en-US,en"),
        "DE": ("de-DE", "de-DE,de,en-US,en"),
        "AT": ("de-AT", "de-AT,de,en-US,en"),
        "CH": ("de-CH", "de-CH,de,fr-CH,en"),
        "FR": ("fr-FR", "fr-FR,fr,en-US,en"),
        "BE": ("nl-BE", "nl-BE,fr-BE,en-US,en"),
        "NL": ("nl-NL", "nl-NL,nl,en-US,en"),
        "ES": ("es-ES", "es-ES,es,en-US,en"),
        "MX": ("es-MX", "es-MX,es,en-US,en"),
        "AR": ("es-AR", "es-AR,es,en-US,en"),
        "CO": ("es-CO", "es-CO,es,en-US,en"),
        "CL": ("es-CL", "es-CL,es,en-US,en"),
        "PE": ("es-PE", "es-PE,es,en-US,en"),
        "PT": ("pt-PT", "pt-PT,pt,en-US,en"),
        "BR": ("pt-BR", "pt-BR,pt,en-US,en"),
        "IT": ("it-IT", "it-IT,it,en-US,en"),
        "PL": ("pl-PL", "pl-PL,pl,en-US,en"),
        "CZ": ("cs-CZ", "cs-CZ,cs,en-US,en"),
        "RO": ("ro-RO", "ro-RO,ro,en-US,en"),
        "HU": ("hu-HU", "hu-HU,hu,en-US,en"),
        "GR": ("el-GR", "el-GR,el,en-US,en"),
        "TR": ("tr-TR", "tr-TR,tr,en-US,en"),
        "RU": ("ru-RU", "ru-RU,ru,en-US,en"),
        "UA": ("uk-UA", "uk-UA,uk,en-US,en"),
        "SE": ("sv-SE", "sv-SE,sv,en-US,en"),
        "NO": ("nb-NO", "nb-NO,no,en-US,en"),
        "DK": ("da-DK", "da-DK,da,en-US,en"),
        "FI": ("fi-FI", "fi-FI,fi,en-US,en"),
        "IL": ("he-IL", "he-IL,he,en-US,en"),
        "AE": ("ar-AE", "ar-AE,ar,en-US,en"),
        "SA": ("ar-SA", "ar-SA,ar,en-US,en"),
        "ZA": ("en-ZA", "en-ZA,en-US,en")
    ]

    private static let shortLanguageDefaults: [String: (locale: String, accept: String)] = [
        "vi": ("vi-VN", "vi-VN,vi"),
        "en": ("en-US", "en-US,en"),
        "ja": ("ja-JP", "ja-JP,ja"),
        "ko": ("ko-KR", "ko-KR,ko"),
        "fr": ("fr-FR", "fr-FR,fr"),
        "de": ("de-DE", "de-DE,de"),
        "es": ("es-ES", "es-ES,es"),
        "pt": ("pt-BR", "pt-BR,pt"),
        "it": ("it-IT", "it-IT,it"),
        "nl": ("nl-NL", "nl-NL,nl"),
        "pl": ("pl-PL", "pl-PL,pl"),
        "th": ("th-TH", "th-TH,th"),
        "id": ("id-ID", "id-ID,id"),
        "zh": ("zh-CN", "zh-CN,zh"),
        "ru": ("ru-RU", "ru-RU,ru")
    ]

    public static func isValidTimezone(_ identifier: String) -> Bool {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && TimeZone(identifier: trimmed) != nil
    }

    public static func languageForCountry(_ countryCode: String) -> (locale: String, acceptLanguage: String)? {
        let key = countryCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !key.isEmpty else { return nil }
        if let hit = countryLocales[key] { return (hit.locale, hit.accept) }
        return ("en-US", "en-US,en")
    }

    public static func normalizeLanguage(_ raw: String) -> (locale: String, acceptLanguage: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if let mapped = shortLanguageDefaults[lower] {
            return (mapped.locale, mapped.accept)
        }
        if let dash = trimmed.firstIndex(of: "-") {
            let lang = String(trimmed[..<dash]).lowercased()
            let region = String(trimmed[trimmed.index(after: dash)...])
            let normalizedRegion = region.count == 2 ? region.uppercased() : region
            let locale = "\(lang)-\(normalizedRegion)"
            return (locale, "\(locale),\(lang)")
        }
        return (trimmed.isEmpty ? "en-US" : trimmed, trimmed.isEmpty ? "en-US,en" : trimmed)
    }

    public static func jitteredCoordinates(latitude: Double, longitude: Double, seed: UInt32) -> (lat: Double, lon: Double, accuracy: Double) {
        var x = UInt64(seed) &+ 0x9E37_79B9_7F4A_7C15
        func nextUnit() -> Double {
            x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
            x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
            x = x ^ (x >> 31)
            return Double(x & 0xFF_FFFF) / Double(0xFF_FFFF)
        }
        let dLat = (nextUnit() - 0.5) * 0.01
        let dLon = (nextUnit() - 0.5) * 0.01
        let acc = 25.0 + nextUnit() * 55.0
        let clampedLat = min(89.99, max(-89.99, latitude + dLat))
        var wrappedLon = longitude + dLon
        if wrappedLon > 180 { wrappedLon -= 360 }
        if wrappedLon < -180 { wrappedLon += 360 }
        return ((clampedLat * 1_000_000).rounded() / 1_000_000,
                (wrappedLon * 1_000_000).rounded() / 1_000_000,
                (acc * 10).rounded() / 10)
    }

    public static func resolveEnvironment(for profile: Profile) -> BrowserEnvironment {
        let fp = profile.fingerprint
        let rawTimezone = fp.autoGeo ? profile.geo.timezone : fp.manualTimezone
        let timezone = isValidTimezone(rawTimezone) ? rawTimezone.trimmingCharacters(in: .whitespacesAndNewlines) : ""

        let langPair: (locale: String, acceptLanguage: String)
        if fp.autoLanguage, let byCountry = languageForCountry(profile.geo.countryCode) {
            langPair = byCountry
        } else {
            langPair = normalizeLanguage(profile.language)
        }

        if fp.spoofGeolocation, let lat = profile.geo.latitude, let lon = profile.geo.longitude,
           (-90.0...90.0).contains(lat), (-180.0...180.0).contains(lon) {
            let jittered = jitteredCoordinates(latitude: lat, longitude: lon, seed: fp.seed)
            return BrowserEnvironment(timezone: timezone, locale: langPair.locale, acceptLanguage: langPair.acceptLanguage,
                                      latitude: jittered.lat, longitude: jittered.lon, accuracy: jittered.accuracy)
        }
        return BrowserEnvironment(timezone: timezone, locale: langPair.locale, acceptLanguage: langPair.acceptLanguage)
    }
}
