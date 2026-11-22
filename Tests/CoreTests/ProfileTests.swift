import Foundation
import Core

final class ProfileTests {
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

        try expectThrows(try ProxyConfig.parse("socks5://127.0.0.1:1080"))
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
        let copy = source.duplicate()
        try expectDifferent(source.id, copy.id)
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
        try expectFalse(decoded[0].proxy.remember)
    }
}
