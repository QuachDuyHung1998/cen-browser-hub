import Foundation
import Core

final class StorageTests {
    @MainActor func testPersistAndReserve() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try Storage(root: root)
        var a = Profile()
        a.name = "A"; a.proxy.host = "proxy.example"; a.proxy.username = "demo"
        let secret = UUID().uuidString
        try store.save(a, newPassword: secret, reserved: [:])
        try store.record(id: a.id, measured: "192.0.2.1", pin: true, geo: GeoSnapshot(timezone: "America/New_York", countryCode: "US"))
        a = try required(store.profiles.first)
        try expectEqual(a.geo.timezone, "America/New_York")
        try expectEqual(try store.password(a), secret)
        let stale = a
        a.name = "Renamed"
        try store.save(a, newPassword: nil, reserved: [:])
        try expectEqual(store.profiles.first?.geo.timezone, "America/New_York")
        try expectThrows(try store.save(stale, newPassword: nil, reserved: [:]))
        var b = a.duplicate(); b.proxy.host = "b.example"; b.pinnedIP = "192.0.2.1"
        try expectThrows(try store.save(b, newPassword: nil, reserved: [:]))
        b.pinnedIP = "192.0.2.2"
        try expectThrows(try store.save(b, newPassword: nil, reserved: [a.id: b.pinnedIP]))
        let disk = try Storage(root: root)
        try expectEqual(disk.profiles.first?.id, a.id)
        try expectEqual(disk.profiles.first?.name, "Renamed")
        try expectThrows(try disk.password(a))
        let text = try String(contentsOf: root.appendingPathComponent("profiles.json"), encoding: .utf8)
        try expectFalse(text.contains(secret))
    }

    @MainActor func testDeleteAndImportProfiles() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try Storage(root: root)
        var a = Profile()
        a.name = "Origin"; a.proxy.host = "a.example"; a.proxy.port = 8080; a.pinnedIP = "192.0.2.10"
        a.proxy.username = "alice"
        try store.save(a, newPassword: "pw", reserved: [:])

        let imported = try store.importProfiles([a], reserved: [:])
        try expectEqual(imported, 1)
        try expectEqual(store.profiles.count, 2)
        try expectDifferent(store.profiles[0].id, store.profiles[1].id)
        try expectDifferent(store.profiles[0].fingerprint.seed, store.profiles[1].fingerprint.seed)
        try expectEqual(store.profiles[0].pinnedIP, "192.0.2.10")
        try expectEqual(store.profiles[1].pinnedIP, "")

        try store.delete(id: a.id)
        try expectEqual(store.profiles.count, 1)
        try expectThrows(try store.password(a))
    }

    func testOnlyUpstreamReceivesConfiguredBasic() throws {
        let request = try ProxyRequest(Data("CONNECT api64.ipify.org:443 HTTP/1.1\r\nHost: api64.ipify.org:443\r\nProxy-Authorization: Basic WRONG".utf8), authorization: "RIGHT")
        let head = String(decoding: request.header, as: UTF8.self)
        try expect(request.tunnel); try expectEqual(request.host, "api64.ipify.org")
        try expectFalse(head.contains("WRONG")); try expect(head.contains("Basic RIGHT"))
        try expectThrows(try ProxyRequest(Data("CONNECT user:pw@foo:443 HTTP/1.1".utf8), authorization: nil))
    }

    func testNonTunnelResponseForcesClose() throws {
        let upstream = Data("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nConnection: keep-alive\r\nKeep-Alive: timeout=5".utf8)
        let rewritten = String(decoding: Relay.closingResponseHeader(upstream), as: UTF8.self)
        try expectFalse(rewritten.lowercased().contains("keep-alive"))
        try expect(rewritten.contains("Connection: close\r\n\r\n"))
    }

    func testRecheckCooldown() throws {
        var cfg = ProxyConfig(); cfg.host = "127.0.0.1"; cfg.port = 8080
        let cooled = Relay(config: cfg, password: nil, recheckCooldown: 60)
        var rechecked = 0
        cooled.onRecheck = { rechecked += 1 }
        cooled.allow()
        cooled.endedByPeer()
        var immediateAccepted = false
        cooled.admit(probe: false) { immediateAccepted = $0 }
        try expect(immediateAccepted)
        try expectEqual(rechecked, 0)

        let strict = Relay(config: cfg, password: nil, recheckCooldown: 0)
        strict.onRecheck = { rechecked += 1 }
        strict.allow()
        strict.endedByPeer()
        var delayedAccepted: Bool?
        strict.admit(probe: false) { delayedAccepted = $0 }
        try expectNil(delayedAccepted)
        try expectEqual(rechecked, 1)
        strict.allow()
        try expectEqual(delayedAccepted, true)
    }

    func testAntidetectArgumentsAndProbeParsing() throws {
        var p = Profile()
        p.fingerprint.seed = 777_888
        p.fingerprint.platform = .windows
        p.fingerprint.brand = "Edge"
        p.fingerprint.hardwareConcurrency = 12
        p.geo = GeoSnapshot(timezone: "America/Los_Angeles", countryCode: "US", latitude: 34.05, longitude: -118.24)
        let dir = URL(fileURLWithPath: "/tmp/p")

        let standardArgs = ChromeLaunch.arguments(profile: p, dir: dir, port: 9999, isAntidetect: false)
        try expectFalse(standardArgs.contains { $0.hasPrefix("--fingerprint=") })
        try expectFalse(standardArgs.contains { $0.hasPrefix("--disable-blink-features=") })
        try expectFalse(standardArgs.contains { $0.hasPrefix("--host-resolver-rules=") })
        try expect(standardArgs.contains("--lang=en-US"))

        let antiArgs = ChromeLaunch.arguments(profile: p, dir: dir, port: 9999, isAntidetect: true)
        try expect(antiArgs.contains("--disable-blink-features=AutomationControlled"))
        try expect(antiArgs.contains("--fingerprint=777888"))
        try expect(antiArgs.contains("--fingerprint-platform=windows"))
        try expect(antiArgs.contains("--fingerprint-brand=Edge"))
        try expect(antiArgs.contains("--fingerprint-hardware-concurrency=12"))
        try expect(antiArgs.contains("--timezone=America/Los_Angeles"))
        try expect(antiArgs.contains("--accept-lang=en-US,en"))

        let ipwhoJSON = #"{"ip":"203.0.113.9","success":true,"country_code":"DE","latitude":52.52,"longitude":13.405,"timezone":{"id":"Europe/Berlin"}}"#
        let parsed1 = try required(ProbeResult.parse(ipwhoJSON, json: true))
        try expectEqual(parsed1.ip, "203.0.113.9")
        try expectEqual(parsed1.geo.countryCode, "DE")
        try expectEqual(parsed1.geo.timezone, "Europe/Berlin")
        try expectEqual(parsed1.geo.latitude, 52.52)

        let ipinfoJSON = #"{"ip":"198.51.100.4","country":"JP","loc":"35.6895,139.6917","timezone":"Asia/Tokyo"}"#
        let parsed2 = try required(ProbeResult.parse(ipinfoJSON, json: true))
        try expectEqual(parsed2.ip, "198.51.100.4")
        try expectEqual(parsed2.geo.countryCode, "JP")
        try expectEqual(parsed2.geo.timezone, "Asia/Tokyo")
        try expectEqual(parsed2.geo.longitude, 139.6917)
    }
}
