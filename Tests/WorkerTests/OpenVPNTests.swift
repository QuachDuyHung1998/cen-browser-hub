import Foundation
import Network
import Core

enum OpenVPNTests {
    @MainActor static func configuration() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try Storage(root: dir)
        var p = Profile()
        p.name = "VPN"
        p.proxy.scheme = .openVPN
        p.proxy.ovpnPath = "/private/local/vpn.ovpn"
        p.proxy.username = "vpn-user"
        try store.save(p, newPassword: "vpn-password", reserved: [:])
        let saved = try required(store.profiles.first)
        try expectEqual(saved.proxy.ovpnPath, p.proxy.ovpnPath)
        try expectEqual(try store.password(saved), "vpn-password")
        let backup = try ProfileBackup(profiles: [saved]).encoded()
        let text = String(decoding: backup, as: UTF8.self)
        try expectFalse(text.contains(p.proxy.ovpnPath) || text.contains("vpn-password"))
        try expectEqual(try store.importProfiles([saved], reserved: [:]), 1)
        var imported = try required(store.profiles.last)
        try expectEqual(imported.proxy.scheme, .openVPN)
        try expectEqual(imported.proxy.ovpnPath, "")
        try expectThrows(try imported.validate())
        var changed = saved
        changed.proxy.ovpnPath = "/private/local/another.ovpn"
        try expectFalse(saved.proxy.hasSameEndpoint(as: changed.proxy))
        try expectThrows(try store.save(changed, newPassword: nil, reserved: [:]))
        try expectThrows(try ProxyConfig.parse("openvpn://example.org:1194"))
    }

    // Optional isolated server fixture: VPN DNS resolves all test domains to its HTTPS origin.
    @MainActor static func live(profilePath: String, spki: String) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try Storage(root: dir)
        var p = Profile()
        p.name = "OpenVPN integration"
        p.proxy.scheme = .openVPN
        p.proxy.username = "fixture-user"
        p.proxy.ovpnPath = profilePath
        p.pages = "https://web.cen.invalid/vpn"
        var running: ChromePipe?
        let c = Coordinator(storage: store, makeBrowser: { profile, port, scratch in
            let data = try scratch ?? ChromeLaunch.prepare(profile, root: dir, downloadsRoot: dir)
            let args = ["--headless=new", "--ignore-certificate-errors-spki-list=\(spki)"] +
                       ChromeLaunch.arguments(profile: profile, dir: data, port: port)
            let bin = try ChromeLaunch.binary()
            let pipe = try ChromePipe(binary: bin, arguments: args, timezone: GeoCatalog.resolveEnvironment(for: profile).timezone)
            if scratch == nil { running = pipe }
            return (pipe, ResolvedBrowser(executablePath: bin, displayName: "Chrome", isAntidetect: false))
        })
        do {
            try expectNil((await c.handle(Request(.save, profile: p, password: "fixture-pass!42"))).error)
            let candidate = await c.handle(Request(.open, id: p.id))
            if let error = candidate.error { throw Problem(error) }
            try expectEqual(candidate.rows.first?.phase, .awaitingPin)
            try expectEqual(candidate.rows.first?.measured, "192.0.2.18")
            let opened = await c.handle(Request(.pin, id: p.id))
            if let error = opened.error { throw Problem(error) }
            try expectEqual(opened.rows.first?.phase, .ready)
            let chrome = try required(running)
            let target = try required(try await chrome.targets().first { $0["url"] as? String == p.pages }?["targetId"] as? String)
            let session = try await chrome.session(for: target)
            func peer() async throws -> String? {
                let result = try await chrome.call("Runtime.evaluate", ["expression": "document.body.innerText.trim()", "returnByValue": true], session: session)
                return (result["result"] as? [String: Any])?["value"] as? String
            }
            try expect(try await peer()?.hasPrefix("vpn-peer 10.66.0.") == true)
            let upload = """
            window.testUpload = fetch('/slow-upload', {method:'POST', body:new Uint8Array(4194304)}).then(r => r.text());
            fetch('https://web.cen.invalid:19443/stall', {mode:'no-cors'}).catch(() => {});
            true
            """
            _ = try await chrome.call("Runtime.evaluate", ["expression": upload], session: session)
            let uploadResult = try await chrome.call("Runtime.evaluate", [
                "expression": "window.testUpload", "awaitPromise": true, "returnByValue": true
            ], session: session, timeout: 60)
            try expectEqual((uploadResult["result"] as? [String: Any])?["value"] as? String, "4194304")
            try expectEqual(c.rows().first?.phase, .ready)

            let fixture = URL(fileURLWithPath: profilePath).deletingLastPathComponent()
            let changedIP = fixture.appendingPathComponent("changed-ip")
            try Data().write(to: changedIP)
            try Data().write(to: fixture.appendingPathComponent("stop-helper"))
            for _ in 0..<150 where c.rows().first?.phase != .blocked {
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            try expectEqual(c.rows().first?.phase, .blocked)
            let mismatch = await c.handle(Request(.retry, id: p.id))
            try expect(mismatch.error?.contains("Sai IP") == true, mismatch.error ?? "Expected IP mismatch on retry")
            try expectEqual(mismatch.rows.first?.phase, .blocked)
            try expectEqual(mismatch.rows.first?.profile.pinnedIP, "192.0.2.18")
            try FileManager.default.removeItem(at: changedIP)
            let recovered = await c.handle(Request(.retry, id: p.id))
            try expectNil(recovered.error)
            try expectEqual(recovered.rows.first?.phase, .ready)
            try expect(running === chrome)
            try await chrome.navigate(target, to: "http://web.cen.invalid/http%20path?test=1")
            for _ in 0..<40 {
                if try await peer()?.contains("/http%20path?test=1") == true { break }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            try expect(try await peer()?.contains("/http%20path?test=1") == true)

            let loopback = NWParameters.tcp
            loopback.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            let route = try NWListener(using: loopback)
            var directConnections = 0
            route.newConnectionHandler = { connection in
                MainActor.assumeIsolated { directConnections += 1 }
                connection.cancel()
            }
            route.start(queue: .main)
            defer { route.cancel() }
            for _ in 0..<50 where route.port == nil { try await Task.sleep(nanoseconds: 50_000_000) }
            let localPort = try required(route.port).rawValue
            try Data().write(to: URL(fileURLWithPath: profilePath).deletingLastPathComponent().appendingPathComponent("disconnect"))
            for _ in 0..<160 where c.rows().first?.phase != .blocked {
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            try expectEqual(c.rows().first?.phase, .blocked)
            _ = try? await chrome.navigate(target, to: "http://127.0.0.1:\(localPort)/must-not-arrive")
            try await Task.sleep(nanoseconds: 300_000_000)
            try expectEqual(directConnections, 0)
        } catch {
            _ = await c.handle(Request(.close, id: p.id))
            throw error
        }
        _ = await c.handle(Request(.close, id: p.id))
        for _ in 0..<100 where running?.exited == false { try await Task.sleep(nanoseconds: 50_000_000) }
        try expectEqual(running?.exited, true)
    }
}
