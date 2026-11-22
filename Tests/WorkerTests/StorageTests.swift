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
        try store.record(id: a.id, measured: "192.0.2.1", pin: true)
        a = try required(store.profiles.first)
        try expectEqual(try store.password(a), secret)
        let stale = a
        a.name = "Renamed"
        try store.save(a, newPassword: nil, reserved: [:])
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

    func testOnlyUpstreamReceivesConfiguredBasic() throws {
        let request = try ProxyRequest(Data("CONNECT api64.ipify.org:443 HTTP/1.1\r\nHost: api64.ipify.org:443\r\nProxy-Authorization: Basic WRONG".utf8), authorization: "RIGHT")
        let head = String(decoding: request.header, as: UTF8.self)
        try expect(request.tunnel); try expectEqual(request.host, "api64.ipify.org")
        try expectFalse(head.contains("WRONG")); try expect(head.contains("Basic RIGHT"))
        try expectThrows(try ProxyRequest(Data("CONNECT user:pw@foo:443 HTTP/1.1".utf8), authorization: nil))
    }
}
