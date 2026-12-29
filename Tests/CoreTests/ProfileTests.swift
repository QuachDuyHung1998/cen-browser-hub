import Foundation
import Core

final class ProfileTests {
    func testProductDirectoryAfterRename() throws {
        let fm = FileManager.default
        let parent = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: parent) }
        let current = parent.appendingPathComponent("CenBrowserHub", isDirectory: true)
        let previous = parent.appendingPathComponent("CenProxy", isDirectory: true)
        try expectEqual(Paths.productDirectory(in: parent), current)
        try fm.createDirectory(at: previous, withIntermediateDirectories: true)
        try expectEqual(Paths.productDirectory(in: parent), previous)
        try fm.createDirectory(at: current, withIntermediateDirectories: false)
        try expectEqual(Paths.productDirectory(in: parent), current)
    }

    func testProxySchemeCompatibility() throws {
        let decoder = JSONDecoder()
        let legacy = Data(#"{"host":"proxy.example","port":6014,"username":"demo","remember":false}"#.utf8)
        var config = try decoder.decode(ProxyConfig.self, from: legacy)
        try expectEqual(config.scheme, .https)
        try expectEqual(ProxyConfig().scheme, .http)
        config.scheme = .http
        let saved = try JSONEncoder().encode(config)
        try expectEqual(try decoder.decode(ProxyConfig.self, from: saved), config)
        let olderWorker = try decoder.decode(Reply.self, from: Data(#"{"rows":[]}"#.utf8))
        try expectNil(olderWorker.supportsHTTPProxy)
        try expectNil(olderWorker.workerVersion)
        let current = try decoder.decode(Reply.self, from: JSONEncoder().encode(Reply()))
        try expectEqual(current.supportsHTTPProxy, true)
        try expectEqual(current.workerVersion, currentWorkerVersion)

        // Legacy profile JSON without fingerprint/geo decodes cleanly with a deterministic seed.
        let legacyProfileJSON = Data(#"{"id":"11111111-2222-3333-4444-555555555555","name":"Old","proxy":{"host":"p.example","port":443,"username":"","remember":false}}"#.utf8)
        let decoded1 = try decoder.decode(Profile.self, from: legacyProfileJSON)
        let decoded2 = try decoder.decode(Profile.self, from: legacyProfileJSON)
        try expectEqual(decoded1.fingerprint.seed, decoded2.fingerprint.seed)
        try expect(decoded1.fingerprint.seed >= 100_000)
        var old = try required(try JSONSerialization.jsonObject(with: legacyProfileJSON) as? [String: Any])
        old["pinnedIP"] = "192.0.2.1"
        old["geo"] = ["countryCode": "DE", "timezone": "Europe/Berlin"]
        let migrated = try decoder.decode(Profile.self, from: JSONSerialization.data(withJSONObject: old))
        try expectEqual(migrated.geo, GeoSnapshot())
        try expectEqual(migrated.pinnedIP, "192.0.2.1")
    }

    func testQuickProxyParsing() throws {
        let colon = try ProxyConfig.parse(" Proxy.Example.COM:10000:alice:pa:ss:word ")
        try expectEqual(colon.config.scheme, .http)
        try expectEqual(colon.config.host, "proxy.example.com")
        try expectEqual(colon.config.port, 10000)
        try expectEqual(colon.config.username, "alice")
        try expectEqual(colon.password, "pa:ss:word")

        let urlForm = try ProxyConfig.parse("https://bob:secret@192.0.2.10:8443")
        try expectEqual(urlForm.config.scheme, .https)
        try expectEqual(urlForm.config.host, "192.0.2.10")
        try expectEqual(urlForm.config.port, 8443)
        try expectEqual(urlForm.config.username, "bob")
        try expectEqual(urlForm.password, "secret")

        let ipv6Form = try ProxyConfig.parse("[2001:db8::1]:3128:user6:pw6")
        try expectEqual(ipv6Form.config.host, "2001:db8::1")
        try expectEqual(ipv6Form.config.port, 3128)
        try expectEqual(ipv6Form.config.username, "user6")
        try expectEqual(ipv6Form.password, "pw6")

        let noAuth = try ProxyConfig.parse("203.0.113.5:8080")
        try expectEqual(noAuth.config.host, "203.0.113.5")
        try expectEqual(noAuth.config.port, 8080)
        try expect(noAuth.config.username.isEmpty)
        try expectNil(noAuth.password)

        let socksAuth = try ProxyConfig.parse("socks5://user5:pass5@198.51.100.8:1080")
        try expectEqual(socksAuth.config.scheme, .socks5)
        try expectEqual(socksAuth.config.host, "198.51.100.8")
        try expectEqual(socksAuth.config.port, 1080)
        try expectEqual(socksAuth.config.username, "user5")
        try expectEqual(socksAuth.password, "pass5")

        let socksAlias = try ProxyConfig.parse("socks5h://127.0.0.1:9050")
        try expectEqual(socksAlias.config.scheme, .socks5)
        try expectEqual(socksAlias.config.port, 9050)

        let batch = try ProxyConfig.parseBatch("# comment\n192.0.2.1:8080:u1:p1\nsocks5://u2:p2@192.0.2.2:1080\n", defaultScheme: .https)
        try expectEqual(batch.count, 2)
        try expectEqual(batch[0].config.scheme, .https)
        try expectEqual(batch[1].config.scheme, .socks5)

        try expectThrows(try ProxyConfig.parse("socks4://127.0.0.1:1080"))
        try expectThrows(try ProxyConfig.parse("bad-host-only"))
    }

    func testIPAndHostValidation() throws {
        try expectEqual(canonicalIP("2001:0db8::0001"), "2001:db8::1")
        try expectEqual(canonicalIP("::ffff:192.0.2.3"), "192.0.2.3")
        try expectNil(canonicalIP("1.2.3.4\0junk"))
        var p = Profile()
        p.name = " A "; p.proxy.host = " GATEWAY.example "; p.pages = "https://example.com\nhttp://example.org"
        p.tags = "work, , alpha,"
        try p.validate()
        try expectEqual(p.name, "A")
        try expectEqual(p.proxy.host, "gateway.example")
        try expectEqual(p.tagList, ["work", "alpha"])
        p.pages = "file:///etc/hosts"
        try expectThrows(try p.validate())
        p.pages = ""; p.proxy.host = "https://user:pass@proxy.example"
        try expectThrows(try p.validate())
    }

    func testDuplicateStartsWithoutIdentityOrSecrets() throws {
        var source = Profile()
        source.name = "A"; source.group = "Nhóm 1"; source.pages = "https://example.org"
        source.pinnedIP = "192.0.2.1"; source.proxy.username = "alice"; source.downloads = "/tmp/shared"
        source.lastIP = source.pinnedIP
        source.fingerprint.seed = 424_242
        source.fingerprint.platform = .windows
        source.geo = GeoSnapshot(timezone: "America/New_York", countryCode: "US", latitude: 40.7, longitude: -74.0)
        let copy = source.duplicate()
        try expectDifferent(source.id, copy.id)
        try expectDifferent(source.fingerprint.seed, copy.fingerprint.seed)
        try expectEqual(copy.fingerprint.platform, .windows)
        try expect(copy.geo.timezone.isEmpty && copy.geo.countryCode.isEmpty)
        try expectEqual(copy.pages, source.pages); try expectEqual(copy.group, source.group)
        try expect(copy.pinnedIP.isEmpty && copy.lastIP.isEmpty && copy.proxy.username.isEmpty && copy.downloads.isEmpty)
    }

    func testBackupEncodeDecode() throws {
        var p = Profile()
        p.name = "Backup A"
        p.proxy.host = "proxy.example"
        p.proxy.port = 8080
        p.proxy.username = "user"
        p.proxy.remember = true
        p.checkedAt = Date()
        let encoded = try ProfileBackup(profiles: [p]).encoded()
        let decoded = try ProfileBackup.decode(encoded)
        try expectEqual(decoded.count, 1)
        try expectEqual(decoded[0].name, "Backup A")
        try expectEqual(decoded[0].fingerprint.seed, p.fingerprint.seed)
        try expectFalse(decoded[0].proxy.remember)
    }

    func testGeoEnvironmentAndAntidetectValidation() throws {
        var p = Profile()
        p.name = "GeoTest"
        p.proxy.host = "proxy.example"
        p.geo = GeoSnapshot(timezone: "Asia/Tokyo", countryCode: "JP", latitude: 35.6762, longitude: 139.6503)
        let env = GeoCatalog.resolveEnvironment(for: p)
        try expectEqual(env.timezone, "Asia/Tokyo")
        try expectEqual(env.locale, "ja-JP")
        try expect(env.acceptLanguage.hasPrefix("ja-JP"))
        try expectPresent(env.latitude)
        try expectPresent(env.longitude)

        // Deterministic coordinate jitter differs across distinct profile seeds.
        var p2 = p
        p2.fingerprint.seed = p.fingerprint.seed &+ 999
        let env2 = GeoCatalog.resolveEnvironment(for: p2)
        try expectDifferent(env.latitude, env2.latitude)

        p.fingerprint.autoGeo = false
        p.fingerprint.manualTimezone = "Invalid/Zone"
        try expectThrows(try p.validate())
        p.fingerprint.manualTimezone = "Europe/London"
        try p.validate()
        try expectEqual(GeoCatalog.resolveEnvironment(for: p).timezone, "Europe/London")

        // Cookies (JSON & Netscape), Encrypted AES-256 Backup, IP Modes & Diagnostics HTML
        let sampleCookies = [
            BrowserCookie(name: "SID", value: "abc123", domain: ".youtube.com", path: "/", expires: 1_900_000_000, httpOnly: true, secure: true, sameSite: "Lax"),
            BrowserCookie(name: "PREF", value: "tz=Asia.Ho_Chi_Minh", domain: "www.youtube.com", path: "/", expires: nil, httpOnly: false, secure: true)
        ]
        let jsonCookies = try CookieCodec.encodeJSON(sampleCookies)
        let fromJSON = try CookieCodec.decode(jsonCookies)
        try expectEqual(fromJSON.count, 2)
        try expectEqual(fromJSON[0].name, "SID")
        try expect(fromJSON[0].httpOnly && fromJSON[0].secure)
        try expectNil(fromJSON[1].expires)

        let netscapeCookies = CookieCodec.encodeNetscape(sampleCookies)
        try expect(netscapeCookies.contains("#HttpOnly_.youtube.com"))
        let fromNetscape = try CookieCodec.decode(netscapeCookies)
        try expectEqual(fromNetscape.count, 2)
        try expectEqual(fromNetscape[0].value, "abc123")
        try expect(fromNetscape[0].httpOnly)

        let payload = EncryptedBackupPayload(
            profiles: [p],
            profilePasswords: [p.id: "top-secret-pw"],
            proxies: [ProxyEntry(p.proxy, note: "Main US", hasSavedPassword: true)],
            proxyPasswords: [:],
            globalExtensions: [],
            sessionFiles: [p.id: ["Default/Cookies": Data("sqlite".utf8)]]
        )
        let sealed = try EncryptedBackup.seal(payload, passphrase: "correct-horse-battery")
        try expectFalse(String(decoding: sealed, as: UTF8.self).contains("top-secret-pw"))
        try expectThrows(try EncryptedBackup.open(sealed, passphrase: "wrong-password"))
        let opened = try EncryptedBackup.open(sealed, passphrase: "correct-horse-battery")
        try expectEqual(opened.profilePasswords[p.id], "top-secret-pw")
        try expectEqual(opened.sessionFiles?[p.id]?["Default/Cookies"], Data("sqlite".utf8))

        p.ipMode = .rotating
        p.expectedCountry = "invalid"
        try expectThrows(try p.validate())
        p.expectedCountry = "us"
        try p.validate()
        try expectEqual(p.expectedCountry, "US")
        let html = DiagnosticsHTML.render(profile: p, activeIP: "198.51.100.10", engineName: "Fingerprint Chromium")
        try expect(html.contains("198.51.100.10") && html.contains("Fingerprint Chromium"))
    }
}
