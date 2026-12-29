import Foundation
import Core

enum ManagementTests {
    @MainActor static func run() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cen-management-\(UUID())")
        try Paths.privateDirectory(root)
        defer { try? FileManager.default.removeItem(at: root) }
        for host in ["host.example", "socks.example.org", "[2001:db8::1]"] {
            for password in ["p@ss", "p@ss:2000", "p://a@ss", "pa:ss"] {
                let result = try ProxyConfig.parse("\(host):8080:demo:\(password)")
                try expectEqual(result.config.host, host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")))
                try expectEqual(result.config.port, 8080)
                try expectEqual(result.password, password)
            }
        }
        try expectEqual(try ProxyConfig.parse("http://u:p%40ss@host.example:1234").password, "p@ss")
        try expectEqual(try ProxyConfig.parse("u:pass@host.example:1234").config.host, "host.example")
        let csv = "\u{feff}name,email,proxy,tags,note\r\n\"One, A\",one@example.com,https://proxy.example:8080,\"a,b\",\"A \"\"quote\"\"\nnext\"\r\n"
        let entries = try ProfileCSV.decode(Data(csv.utf8))
        try expectEqual(entries.count, 1)
        var p = entries[0]
        try expectEqual(p.note, "A \"quote\"\nnext")
        try expectEqual(p.name, "One, A")
        try expectEqual(p.email, "one@example.com")
        try expect(p.duplicate().email.isEmpty)
        try expectThrows(try ProfileCSV.decode(Data("name,proxy\nA,proxy.example:31:user:pw".utf8)))
        try expectThrows(try ProfileCSV.decode(Data("name,proxy\nA,\"bad".utf8)))
        // The retired browser overlay settings must not affect saved profile data.
        var legacy = try required(JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as? [String: Any])
        legacy["showLabel"] = true
        legacy["detectEmail"] = true
        let migrated = try JSONDecoder().decode(Profile.self, from: JSONSerialization.data(withJSONObject: legacy))
        try expectEqual(migrated, p)
        let savedProfile = try required(JSONSerialization.jsonObject(with: JSONEncoder().encode(migrated)) as? [String: Any])
        try expectNil(savedProfile["showLabel"])
        try expectNil(savedProfile["detectEmail"])

        p.downloads = "/old-machine/path"
        p.pinnedIP = "192.0.2.1"
        p.history = [ConnectionEvent(expected: "", measured: "192.0.2.1", message: "temporary")]
        let imported = try ProfileBackup.decode(ProfileBackup(profiles: [p]).encoded())
        try expect(imported[0].history.isEmpty)
        let db = try Storage(root: root)
        _ = try db.importProfiles(imported, reserved: [:])
        try expect(db.profiles[0].downloads.isEmpty)
        try expectEqual(db.profiles[0].email, p.email)
        var vpn = p
        vpn.proxy.scheme = .openVPN
        vpn.proxy.ovpnPath = ""
        var linked = vpn
        linked.proxy.ovpnPath = "/tmp/example.ovpn"
        linked.updatePin(afterEditing: vpn)
        try expectEqual(linked.pinnedIP, vpn.pinnedIP)
        let c = Coordinator(storage: db)
        var req = Request(.list)
        req.snapshot = await c.handle(req).snapshot
        let same = await c.handle(req)
        try expect(same.unchanged == true && same.rows.isEmpty)
        try expectNil(await c.handle(Request(.favorite, id: p.id)).error)
        try expect(db.profiles[0].favorite)
        var change = Request(.setGroup)
        change.ids = [p.id]
        change.group = "Team"
        try expectNil(await c.handle(change).error)
        try expectEqual(db.profiles[0].group, "Team")
        var entry = ProxyEntry(p.proxy)
        entry.config.expiresAt = Date()
        try db.manageProxy(entry, remove: false)
        try expectEqual(db.profiles[0].proxy.expiryWarning(), "Hết hạn hôm nay")
        try db.manageProxy(entry, remove: true)
        try expect(db.proxies.isEmpty)
        let stored = db.profiles[0]
        try expectThrows(try db.record(for: stored, measured: "192.0.2.2", expected: stored.pinnedIP, pin: false, geo: GeoSnapshot(), reserved: [:]))
        try expect(db.profiles[0].history.first?.failed == true)
        try expectNil(await c.handle(Request(.clearHistory, id: p.id)).error)
        try expect(db.profiles[0].history.isEmpty)
        try expect(db.backups.count <= 5)
        let bad = Data("{broken".utf8)
        try bad.write(to: root.appendingPathComponent("profiles.json"))
        let recovery = try Storage(root: root)
        try expectPresent(recovery.recovery)
        try expectThrows(try recovery.save(p, newPassword: nil, reserved: [:]))
        try recovery.restore(try required(recovery.backups.first?.id))
        try expectNil(recovery.recovery)
        try expectEqual(try Storage(root: root).profiles.first?.id, p.id)
        let saved = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        try expect(try Data(contentsOf: required(saved.first { $0.lastPathComponent.hasPrefix("profiles-unreadable") })) == bad)

        let data = root.appendingPathComponent("Profiles/\(p.id.uuidString)/Default")
        let cache = data.appendingPathComponent("Cache")
        try Paths.privateDirectory(cache)
        try Data(repeating: 42, count: 23).write(to: cache.appendingPathComponent("entry"))
        try Data(repeating: 43, count: 30).write(to: data.appendingPathComponent("Cookies"))
        let before = try ChromeLaunch.diskUsage(for: p.id, clear: false, root: root)
        try expectEqual(before.cache, 23)
        let after = try ChromeLaunch.diskUsage(for: p.id, clear: true, root: root)
        try expectEqual(after.total, 30)
        try expectEqual(after.cache, 0)

        try await largeList(root: root)
    }

    @MainActor private static func largeList(root: URL) async throws {
        let profiles = (0..<1000).map { n in
            var p = Profile()
            p.name = "P\(n)"
            p.proxy.host = "proxy.example"
            p.note = String(repeating: "a", count: 8000)
            return p
        }
        let path = root.appendingPathComponent("ipc").path
        let fd = Darwin.open(path, O_RDWR | O_CREAT, 0o600)
        defer { Darwin.close(fd) }
        let request = Request(.importProfiles, profiles: profiles)
        try LocalIPC.send(request, fd: fd)
        try expect(lseek(fd, 0, SEEK_CUR) > LocalIPC.frameSize)
        lseek(fd, 0, SEEK_SET)
        let received = try LocalIPC.receive(Request.self, fd: fd)
        let store = root.appendingPathComponent("large")
        let controller = Coordinator(storage: try Storage(root: store))
        let reply = await controller.handle(received)
        try expectNil(reply.error)
        try expectEqual(reply.importedCount, 1000)
        let reopened = Coordinator(storage: try Storage(root: store))
        let listed = await reopened.handle(Request(.list))
        lseek(fd, 0, SEEK_SET)
        try LocalIPC.sendReply(listed, fd: fd, paged: true)
        lseek(fd, 0, SEEK_SET)
        let first = try LocalIPC.receive(Reply.self, fd: fd)
        try expect(first.moreRows == true && first.rows.count <= 128)
        lseek(fd, 0, SEEK_SET)
        let returned = try LocalIPC.receiveReply(fd: fd)
        try expectEqual(returned.rows.map(\.id), profiles.map(\.id))
        try expectEqual(returned.rows.last?.profile.note, profiles.last?.note)
    }
}
