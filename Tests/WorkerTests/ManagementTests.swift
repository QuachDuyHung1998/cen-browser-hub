import Foundation
import Network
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
        try await newFeatureSuite(root: root)
    }

    @MainActor private static func newFeatureSuite(root: URL) async throws {
        let work = root.appendingPathComponent("features")
        try Paths.privateDirectory(work)
        let db = try Storage(root: work)

        // 1. Batch proxy import (memory mode), shared password fallback & bulk assign
        let addedProxies = try db.importProxies("198.51.100.10:1080:socksuser:sockspw\n198.51.100.11:8080:httpuser:httppw",
                                                defaultScheme: .socks5, rememberInKeychain: false)
        try expectEqual(addedProxies, 2)
        try expectEqual(db.proxies.count, 2)
        try expect(db.proxies.allSatisfy(\.hasSavedPassword))

        var p1 = Profile()
        p1.name = "Rotating US"
        p1.proxy = db.proxies[0].config
        p1.ipMode = .rotating
        p1.expectedCountry = "US"
        // Saves cleanly without explicit password because the library already holds it
        try db.save(p1, newPassword: nil, reserved: [:])
        try expectEqual(try db.password(p1), "sockspw")

        // 2. Rotating IP mode: allows IP rotation in locked country, blocks wrong country, does not collide
        try db.record(for: p1, measured: "203.0.113.50", expected: "", pin: false,
                      geo: GeoSnapshot(timezone: "America/New_York", countryCode: "US"), reserved: [:])
        try db.record(for: p1, measured: "203.0.113.51", expected: "", pin: false,
                      geo: GeoSnapshot(timezone: "America/Chicago", countryCode: "US"), reserved: [:])
        try expectEqual(db.profiles.first?.lastIP, "203.0.113.51")
        try expectThrows(try db.record(for: p1, measured: "203.0.113.99", expected: "", pin: false,
                                       geo: GeoSnapshot(timezone: "Europe/Berlin", countryCode: "DE"), reserved: [:]))

        // 3. Extension inspection & launch argument wiring
        let extDir = work.appendingPathComponent("TestExtension")
        try Paths.privateDirectory(extDir)
        try Data(#"{"manifest_version":3,"name":"Cen Helper","version":"1.0.0"}"#.utf8)
            .write(to: extDir.appendingPathComponent("manifest.json"))
        let inspectedExt = ExtensionEntry.inspect(at: extDir.path)
        try expect(inspectedExt.valid && inspectedExt.name == "Cen Helper")
        try db.saveGlobalExtensions([inspectedExt])
        let launchArgs = ChromeLaunch.arguments(profile: p1, dir: work, port: 8888, isAntidetect: true,
                                                supportsDeviceMemory: true, globalExtensions: db.globalExtensions)
        try expect(launchArgs.contains("--load-extension=\(extDir.resolvingSymlinksInPath().path)"))

        // 4. Trash, Restore & Orphaned profile directory scanning/recovery
        let coordinator = Coordinator(storage: db, root: work)
        _ = try ChromeLaunch.prepare(p1, root: work, downloadsRoot: work)
        try expectNil((await coordinator.handle(Request(.trash, id: p1.id))).error)
        try expect(db.profiles.isEmpty && db.trashed.count == 1)
        try expectNil((await coordinator.handle(Request(.restoreTrash, id: p1.id))).error)
        try expect(db.profiles.count == 1 && db.trashed.isEmpty)

        let orphanID = UUID()
        let orphanDir = work.appendingPathComponent("Profiles/\(orphanID.uuidString)/Default")
        try Paths.privateDirectory(orphanDir)
        try Data("cookie-bytes".utf8).write(to: orphanDir.appendingPathComponent("Cookies"))
        let scanned = await coordinator.handle(Request(.scanOrphans))
        try expectEqual(scanned.orphans?.map(\.id), [orphanID])
        try expectNil((await coordinator.handle(Request(.recoverOrphan, id: orphanID))).error)
        try expectEqual(db.profiles.count, 2)
        try expectNil((await coordinator.handle(Request(.delete, id: orphanID, removeData: true))).error)

        // 5. Encrypted backup round-trip with session files
        let archive = try db.exportEncrypted(passphrase: "vault-key-2026",
                                             sessionFiles: ChromeLaunch.exportSessionFiles(for: p1.id, root: work).isEmpty
                                                ? nil : [p1.id: ChromeLaunch.exportSessionFiles(for: p1.id, root: work)])
        let destWork = root.appendingPathComponent("restored-encrypted")
        let destDB = try Storage(root: destWork)
        let importedEnc = try destDB.importEncrypted(archive, passphrase: "vault-key-2026", reserved: [:],
                                                     keepDownloads: false, rememberInKeychain: false)
        try expectEqual(importedEnc.count, 1)
        try expectEqual(try destDB.password(try required(destDB.profiles.first)), "sockspw")

        // 6. Local Automation REST API authentication & profile listing
        let token = AutomationConfig.generateToken()
        var autoReq = Request(.configureAutomation)
        autoReq.automation = AutomationConfig(enabled: true, port: 45891, token: token)
        let autoReply = await coordinator.handle(autoReq)
        try expectNil(autoReply.error)
        if let port = autoReply.automationStatus?.listeningPort {
            let url = URL(string: "http://127.0.0.1:\(port)/api/v1/profiles")!
            var unauth = URLRequest(url: url)
            unauth.timeoutInterval = 4
            let (_, r401) = try await URLSession.shared.data(for: unauth)
            try expectEqual((r401 as? HTTPURLResponse)?.statusCode, 401)

            var corsBlocked = URLRequest(url: url)
            corsBlocked.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            corsBlocked.setValue("https://evil.example", forHTTPHeaderField: "Origin")
            let (_, r403) = try await URLSession.shared.data(for: corsBlocked)
            try expectEqual((r403 as? HTTPURLResponse)?.statusCode, 403)

            var validReq = URLRequest(url: url)
            validReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (body, r200) = try await URLSession.shared.data(for: validReq)
            try expectEqual((r200 as? HTTPURLResponse)?.statusCode, 200)
            let json = try required(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            try expectEqual(json["ok"] as? Bool, true)
        }
        var disableAuto = Request(.configureAutomation)
        disableAuto.automation = AutomationConfig(enabled: false, port: 45891, token: token)
        _ = await coordinator.handle(disableAuto)

        // 7. Live SOCKS5 RFC 1929 authentication & HTTP forwarding through Relay
        try await verifySOCKS5Relay()
    }

    @MainActor private static func verifySOCKS5Relay() async throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let mockSOCKS = try NWListener(using: params)
        mockSOCKS.newConnectionHandler = { conn in
            conn.start(queue: .global())
            conn.receive(minimumIncompleteLength: 2, maximumLength: 16) { greeting, _, _, _ in
                guard let greeting, greeting.first == 5 else { conn.cancel(); return }
                // Require RFC 1929 username/password method (0x02)
                guard greeting.dropFirst(2).contains(2) else {
                    conn.send(content: Data([5, 0xFF]), completion: .contentProcessed { _ in conn.cancel() })
                    return
                }
                conn.send(content: Data([5, 2]), completion: .contentProcessed { _ in
                    conn.receive(minimumIncompleteLength: 4, maximumLength: 128) { auth, _, _, _ in
                        guard let auth, auth.first == 1 else { conn.cancel(); return }
                        let uLen = Int(auth[1])
                        let user = String(decoding: auth[2..<(2 + uLen)], as: UTF8.self)
                        let pLen = Int(auth[2 + uLen])
                        let pass = String(decoding: auth[(3 + uLen)..<(3 + uLen + pLen)], as: UTF8.self)
                        guard user == "vip" && pass == "s3cret" else {
                            conn.send(content: Data([1, 1]), completion: .contentProcessed { _ in conn.cancel() })
                            return
                        }
                        conn.send(content: Data([1, 0]), completion: .contentProcessed { _ in
                            conn.receive(minimumIncompleteLength: 7, maximumLength: 264) { req, _, _, _ in
                                guard let req, req.count >= 7, req[0] == 5, req[1] == 1 else { conn.cancel(); return }
                                conn.send(content: Data([5, 0, 0, 1, 127, 0, 0, 1, 0, 80]), completion: .contentProcessed { _ in
                                    conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { httpReq, _, _, _ in
                                        let text = String(decoding: httpReq ?? Data(), as: UTF8.self)
                                        let payload = text.hasPrefix("GET /hello ") ? "socks5-ok" : "bad-origin-form"
                                        let resp = "HTTP/1.1 200 OK\r\nContent-Length: \(payload.utf8.count)\r\nConnection: close\r\n\r\n\(payload)"
                                        conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
                                    }
                                })
                            }
                        })
                    }
                })
            }
        }
        let socksPort: UInt16 = try await withCheckedThrowingContinuation { cont in
            mockSOCKS.stateUpdateHandler = { [weak mockSOCKS] state in
                MainActor.assumeIsolated {
                    if case .ready = state, let p = mockSOCKS?.port?.rawValue {
                        mockSOCKS?.stateUpdateHandler = nil
                        cont.resume(returning: p)
                    }
                }
            }
            mockSOCKS.start(queue: .main)
        }
        defer { mockSOCKS.cancel() }

        var goodCfg = ProxyConfig()
        goodCfg.scheme = .socks5
        goodCfg.host = "127.0.0.1"
        goodCfg.port = Int(socksPort)
        goodCfg.username = "vip"
        let relay = Relay(config: goodCfg, password: "s3cret")
        let relayPort = try await relay.start()
        relay.allow()
        defer { relay.stop() }

        let sessionCfg = URLSessionConfiguration.ephemeral
        sessionCfg.connectionProxyDictionary = [
            "HTTPEnable": 1,
            "HTTPProxy": "127.0.0.1",
            "HTTPPort": Int(relayPort)
        ]
        let session = URLSession(configuration: sessionCfg)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(from: URL(string: "http://echo.cen.invalid/hello")!)
        try expectEqual((response as? HTTPURLResponse)?.statusCode, 200)
        try expectEqual(String(decoding: data, as: UTF8.self), "socks5-ok")

        // Wrong password triggers Relay fault immediately
        var faulted = false
        let badRelay = Relay(config: goodCfg, password: "wrong")
        badRelay.onFault = { _ in faulted = true }
        let badPort = try await badRelay.start()
        badRelay.allow()
        defer { badRelay.stop() }
        let badSessionCfg = URLSessionConfiguration.ephemeral
        badSessionCfg.timeoutIntervalForRequest = 3
        badSessionCfg.connectionProxyDictionary = [
            "HTTPEnable": 1,
            "HTTPProxy": "127.0.0.1",
            "HTTPPort": Int(badPort)
        ]
        let badSession = URLSession(configuration: badSessionCfg)
        defer { badSession.invalidateAndCancel() }
        _ = try? await badSession.data(from: URL(string: "http://echo.cen.invalid/hello")!)
        try expect(faulted, "Relay must enter faulted state on SOCKS5 authentication failure")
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
