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
        let oldConfig = Data(#"{"scheme":"openvpn","host":"","port":0,"username":"","remember":false}"#.utf8)
        let decoded = try JSONDecoder().decode(ProxyConfig.self, from: oldConfig)
        try expectEqual(try decoded.vpnDNSServers(), [])
        try expect(decoded.useGoogleDNSFallback)
        var manualOnly = decoded
        manualOnly.useGoogleDNSFallback = false
        try expectFalse(manualOnly.hasSameRoute(as: decoded))
        for invalid in ["bad.example", "127.0.0.1", "::", "::1", "::ffff:127.0.0.1", "224.1.2.3", "ff02::1", "1.1.1.1 --help", "1.1.1.1 8.8.8.8 9.9.9.9 1.0.0.1"] {
            changed.proxy.vpnDNS = invalid
            try expectThrows(try changed.validate())
        }
        try store.record(for: saved, measured: "192.0.2.9", expected: "", pin: true, geo: GeoSnapshot(), reserved: [:])
        let pinned = try required(store.profiles.first)
        changed = pinned
        changed.proxy.vpnDNS = "10.8.0.1; 2001:db8:0::1, 10.8.0.1"
        try expect(pinned.proxy.hasSameEndpoint(as: changed.proxy))
        try expectFalse(pinned.proxy.hasSameRoute(as: changed.proxy))
        try store.save(changed, newPassword: nil, reserved: [:])
        let edited = try required(store.profiles.first)
        try expectEqual(edited.proxy.vpnDNS, "10.8.0.1, 2001:db8::1")
        try expectEqual(edited.pinnedIP, "192.0.2.9")
        try expectEqual(try store.password(edited), "vpn-password")
        try expectEqual(edited.lastIP, "")
        try expectNil(edited.checkedAt)
        try store.record(for: pinned, measured: "192.0.2.9", expected: pinned.pinnedIP, pin: false, geo: GeoSnapshot(), reserved: [:])
        try expectEqual(store.profiles.first?.lastIP, "")
        let exported = try ProfileBackup(profiles: [edited]).encoded()
        try expectEqual(try ProfileBackup.decode(exported).first?.proxy.vpnDNS, edited.proxy.vpnDNS)
        changed.proxy.scheme = .http
        changed.proxy.host = "proxy.test"
        changed.proxy.port = 8000
        try changed.validate()
        try expectEqual(changed.proxy.vpnDNS, "")
    }

    @MainActor static func measurements(root: URL, spki: String, antidetect: Bool) async throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("vpn_fixture.py")
        let helper = root.appendingPathComponent("vpn-fixture")
        try FileManager.default.copyItem(at: source, to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let config = root.appendingPathComponent("test profile.ovpn")
        let attempts = root.appendingPathComponent("vpn-attempts")
        let store = try Storage(root: root.appendingPathComponent("vpn-db"))
        let coordinator = Coordinator(storage: store, makeBrowser: { profile, port, scratch in
            let data = try required(scratch) // .check must never launch a regular profile
            let browser = try ChromeLaunch.resolveBrowser(for: profile)
            let args = ["--headless=new", "--ignore-certificate-errors-spki-list=\(spki)"] +
                ChromeLaunch.arguments(profile: profile, dir: data, port: port, isAntidetect: browser.isAntidetect)
            return (try ChromePipe(binary: browser.executablePath, arguments: args, timezone: "UTC"), browser)
        }, makeRelay: { Relay(config: $0, password: $1, vpnExecutable: helper) })
        var profile = Profile()
        profile.name = "VPN DNS"
        profile.fingerprint.browser = antidetect ? .antidetect : .chrome
        profile.proxy.scheme = .openVPN
        profile.proxy.ovpnPath = config.path
        try store.save(profile, newPassword: nil, reserved: [:])
        func check(_ mode: String, dns: String = "", fallback: Bool = true, launches: String = "auto") async throws -> Reply {
            try Data(mode.utf8).write(to: config)
            try Data().write(to: attempts)
            var update = try required(store.profiles.first)
            update.proxy.vpnDNS = dns
            update.proxy.useGoogleDNSFallback = fallback
            try store.save(update, newPassword: nil, reserved: [:])
            let reply = await coordinator.handle(Request(.check, id: profile.id))
            let actual = try String(contentsOf: attempts, encoding: .utf8)
            try expectEqual(actual, launches + "\n")
            return reply
        }
        let missing = try await check("missing", fallback: false)
        try expect(missing.error?.contains("Chọn DNS") == true, missing.error ?? "missing DNS")
        try expectEqual(missing.rows.first?.phase, .stopped)
        try expectEqual(missing.rows.first?.profile.history.first?.message, missing.error)
        let denied = try await check("auth")
        try expect(denied.error?.contains("xác thực") == true, denied.error ?? "expected auth failure")
        let incompatible = try await check("incompatible", dns: "2001:db8::2", launches: "2001:db8::2")
        try expect(incompatible.error?.contains("không phù hợp") == true)
        let failedFallback = try await check("incompatible", launches: "auto\n8.8.8.8,8.8.4.4")
        try expect(failedFallback.error?.contains("Google DNS") == true)
        for (mode, code) in [("unreachable", 4), ("refused", 5)] {
            let failed = try await check(mode)
            try expect(failed.error?.contains("SOCKS \(code)") == true, failed.error ?? "lost SOCKS error")
            try expectEqual(failed.rows.first?.phase, .stopped)
        }
        let pushed = try await check("pushed")
        try expectNil(pushed.error)
        try expectEqual(pushed.rows.first?.measured, "192.0.2.18")
        try expectEqual(pushed.rows.first?.profile.history.first?.message, "Đo IP thành công")
        let fallback = try await check("missing", launches: "auto\n8.8.8.8,8.8.4.4")
        try expectNil(fallback.error)
        try expectEqual(fallback.rows.first?.measured, "192.0.2.18")
        try expect(fallback.rows.first?.profile.history.first?.message.contains("Google DNS dự phòng") == true)
        let ipv6 = try await check("ipv6", launches: "auto\n2001:4860:4860::8888,2001:4860:4860::8844")
        try expectNil(ipv6.error)
        try expectEqual(ipv6.rows.first?.measured, "192.0.2.18")
        let manual = try await check("missing", dns: "10.8.0.1; 10.8.0.2", launches: "10.8.0.1,10.8.0.2")
        try expectNil(manual.error)
        try expectEqual(manual.rows.first?.phase, .awaitingPin)
        try expectEqual(manual.rows.first?.measured, "192.0.2.18")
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
