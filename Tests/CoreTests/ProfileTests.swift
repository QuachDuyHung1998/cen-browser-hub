import Foundation
import Core

final class ProfileTests {
    func testProxySchemeCompatibility() throws {
        let decoder = JSONDecoder()
        let legacy = Data(#"{"host":"proxy.example","port":6014,"username":"demo","remember":false}"#.utf8)
        var config = try decoder.decode(ProxyConfig.self, from: legacy)
        try expectEqual(config.scheme, .https)
        config.scheme = .http
        let saved = try JSONEncoder().encode(config)
        try expectEqual(try decoder.decode(ProxyConfig.self, from: saved), config)
        let olderWorker = try decoder.decode(Reply.self, from: Data(#"{"rows":[]}"#.utf8))
        try expectNil(olderWorker.supportsHTTPProxy)
        try expectEqual(try decoder.decode(Reply.self, from: JSONEncoder().encode(Reply())).supportsHTTPProxy, true)
    }
    func testIPAndHostValidation() throws {
        try expectEqual(canonicalIP("2001:0db8::0001"), "2001:db8::1")
        try expectEqual(canonicalIP("::ffff:192.0.2.3"), "192.0.2.3")
        try expectNil(canonicalIP("1.2.3.4\0junk"))
        var p = Profile()
        p.name = " A "; p.proxy.host = " GATEWAY.example "; p.pages = "https://example.com\nhttp://example.org"
        try p.validate()
        try expectEqual(p.name, "A")
        try expectEqual(p.proxy.host, "gateway.example")
        p.pages = "file:///etc/hosts"
        try expectThrows(try p.validate())
        p.pages = ""; p.proxy.host = "https://user:pass@proxy.example"
        try expectThrows(try p.validate())
    }
    func testDuplicateStartsWithoutIdentityOrSecrets() throws {
        var source = Profile()
        source.name = "A"; source.group = "Studio"; source.pages = "https://example.org"
        source.pinnedIP = "192.0.2.1"; source.proxy.username = "alice"; source.downloads = "/tmp/shared"
        source.channelID = "UC1234567890123456789012"; source.lastIP = source.pinnedIP
        let copy = source.duplicate()
        try expectDifferent(source.id, copy.id)
        try expectEqual(copy.pages, source.pages); try expectEqual(copy.group, source.group)
        try expect(copy.pinnedIP.isEmpty && copy.lastIP.isEmpty && copy.proxy.username.isEmpty && copy.downloads.isEmpty && copy.channelID.isEmpty)
    }
}
