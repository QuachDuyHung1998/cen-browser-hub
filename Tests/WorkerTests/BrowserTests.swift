import Foundation
import Network
import Security
import Core

final class BrowserTests {
    @MainActor func testChromeProfilesThroughHTTPAndHTTPSProxies() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("cenproxy-test-\(UUID())")
        try Paths.privateDirectory(root)
        let input = Pipe(), output = Pipe()
        let fixture = Process()
        fixture.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        fixture.arguments = [URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("fixture.py").path, root.path]
        fixture.standardInput = input
        fixture.standardOutput = output
        try fixture.run()
        defer {
            try? input.fileHandleForWriting.close()
            fixture.waitUntilExit()
            try? fm.removeItem(at: root)
        }
        let ports = try JSONDecoder().decode([Int].self, from: output.fileHandleForReading.availableData)
        let spki = try String(contentsOf: root.appendingPathComponent("spki"), encoding: .utf8)
        let cert = try Data(contentsOf: root.appendingPathComponent("cert.der"))
        var browsers = [UUID: ChromePipe]()
        let db = try Storage(root: root.appendingPathComponent("db"))
        let c = Coordinator(storage: db, makeBrowser: { p, port in
            let dir = try ChromeLaunch.prepare(p, root: root, downloadsRoot: root.appendingPathComponent("downloads"))
            let env = GeoCatalog.resolveEnvironment(for: p)
            let args = ["--headless=new", "--disable-blink-features=AutomationControlled", "--ignore-certificate-errors-spki-list=\(spki)"] +
                ChromeLaunch.arguments(profile: p, dir: dir, port: port, isAntidetect: false, environment: env)
            let bin = try ChromeLaunch.binary()
            let browser = try ChromePipe(binary: bin, arguments: args, timezone: env.timezone)
            browsers[p.id] = browser
            return (browser, ResolvedBrowser(executablePath: bin, displayName: "Google Chrome", isAntidetect: false))
        }, makeRelay: { config, password in
            Relay(config: config, password: password) {
                let tls = NWProtocolTLS.Options()
                sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
                    let ref = sec_trust_copy_ref(trust).takeRetainedValue()
                    let certificates = SecTrustCopyCertificateChain(ref) as? [SecCertificate]
                    complete(certificates?.first.map { (SecCertificateCopyData($0) as Data) == cert } == true)
                }, .global())
                return tls
            }
        }, cleanData: { id in
            try ChromeLaunch.removeData(for: id, root: root, downloadsRoot: root.appendingPathComponent("downloads"))
        })
        @MainActor @Sendable func perform(_ action: Action, _ id: UUID) async throws -> Row {
            let reply = await c.handle(Request(action, id: id))
            if let error = reply.error { throw Problem("\(action.rawValue): \(error)") }
            return try required(reply.rows.first { $0.id == id })
        }
        func make(_ label: String, _ port: Int, _ scheme: ProxyScheme) async throws -> Profile {
            var p = Profile(); p.name = label; p.proxy.host = "127.0.0.1"; p.proxy.port = port; p.proxy.username = "tester"
            p.proxy.scheme = scheme
            p.pages = "https://web.cen.invalid/\(label)"
            let saved = await c.handle(Request(.save, profile: p, password: "secret"))
            try expectNil(saved.error)
            return p
        }
        func eval(_ profile: Profile, _ expression: String) async throws -> Any? {
            let chrome = try required(browsers[profile.id])
            let pages = try await chrome.targets()
            let page = try required(pages.first { ($0["url"] as? String)?.contains("web.cen.invalid") == true })
            let session = try await chrome.session(for: try required(page["targetId"] as? String))
            let value = try await chrome.call("Runtime.evaluate", ["expression": expression, "returnByValue": true, "awaitPromise": true], session: session, timeout: 15)
            return (value["result"] as? [String: Any])?["value"]
        }
        let a = try await make("A", ports[0], .https), b = try await make("B", ports[1], .http)
        do {
            async let openA = perform(.open, a.id)
            async let openB = perform(.open, b.id)
            let (seenA, seenB) = try await (openA, openB)
            try expectEqual(seenA.phase, .awaitingPin); try expectEqual(seenB.phase, .awaitingPin)
            try expectFalse(fm.fileExists(atPath: root.appendingPathComponent("requests").path))
            _ = try await perform(.pin, a.id); _ = try await perform(.pin, b.id)
            try expectEqual(db.profiles.first { $0.id == a.id }?.pinnedIP, "192.0.2.1")
            try expectEqual(db.profiles.first { $0.id == b.id }?.pinnedIP, "192.0.2.2")
            try expectEqual(db.profiles.first { $0.id == a.id }?.geo.timezone, "America/New_York")
            try expectEqual(db.profiles.first { $0.id == b.id }?.geo.timezone, "Asia/Tokyo")

            // Verify live Antidetect environment isolation across simultaneous profiles & stealth webdriver state.
            let tzA = try await eval(a, "Intl.DateTimeFormat().resolvedOptions().timeZone") as? String
            let tzB = try await eval(b, "Intl.DateTimeFormat().resolvedOptions().timeZone") as? String
            try expectEqual(tzA, "America/New_York")
            try expectEqual(tzB, "Asia/Tokyo")
            let locA = try await eval(a, "Intl.DateTimeFormat().resolvedOptions().locale") as? String
            let locB = try await eval(b, "Intl.DateTimeFormat().resolvedOptions().locale") as? String
            try expect(locA?.hasPrefix("en") == true, "expected en locale for US IP, got \(locA ?? "nil")")
            try expect(locB?.hasPrefix("ja") == true, "expected ja locale for JP IP, got \(locB ?? "nil")")
            let webdriverA = try await eval(a, "navigator.webdriver") as? Bool
            try expectEqual(webdriverA, false)

            // Verify automatic probe failover when rich GeoIP endpoints return 503.
            try Data().write(to: root.appendingPathComponent("failPrimaryA"))
            let failoverRow = try await perform(.check, a.id)
            try expectEqual(failoverRow.phase, .ready)
            try fm.removeItem(at: root.appendingPathComponent("failPrimaryA"))

            _ = try await eval(a, "document.cookie='profile=A; max-age=3600'; document.cookie")
            let cookieB = try await eval(b, "document.cookie") as? String
            try expectFalse(cookieB?.contains("profile=A") ?? false)
            let startUpload = "window.transfer = fetch('/upload', {method:'POST',body:new Uint8Array(4194304)}).then(r => r.text()).catch(() => 'stopped'); true"
            _ = try await eval(a, startUpload.replacingOccurrences(of: "4194304", with: "16777216"))
            _ = try await eval(b, startUpload)
            for _ in 0..<100 {
                if ["A", "B"].allSatisfy({ fm.fileExists(atPath: root.appendingPathComponent("started" + $0).path) }) { break }
                try await Task.sleep(nanoseconds: 40_000_000)
            }
            try expect(fm.fileExists(atPath: root.appendingPathComponent("startedA").path))
            try Data().write(to: root.appendingPathComponent("offlineA"))
            try Data("unavailable".utf8).write(to: root.appendingPathComponent("ipB"))
            let failedProbeB = await c.handle(Request(.check, id: b.id))
            try expectPresent(failedProbeB.error)
            let bResult = try await eval(b, "window.transfer") as? String
            try expectEqual(bResult, "ok")
            let checkOffline = await c.handle(Request(.check, id: a.id))
            try expectPresent(checkOffline.error)
            let failedUpload = try await eval(a, "window.transfer") as? String
            try expectEqual(failedUpload, "stopped")
            let browserA = try required(browsers[a.id])
            let canary = try await browserA.newTab("http://127.0.0.1:\(ports[2])/should-be-blocked", background: true)
            try await Task.sleep(nanoseconds: 300_000_000)
            _ = try await browserA.call("Target.closeTarget", ["targetId": canary])
            try expectFalse(fm.fileExists(atPath: root.appendingPathComponent("direct-access").path))
            try fm.removeItem(at: root.appendingPathComponent("offlineA"))
            try Data(#"{"ip":"192.0.2.2"}"#.utf8).write(to: root.appendingPathComponent("ipA"))
            let collision = await c.handle(Request(.check, id: a.id))
            try expect(collision.error?.contains("thuộc profile") == true, collision.error ?? "missing collision")
            try Data(#"{"ip":"192.0.2.7"}"#.utf8).write(to: root.appendingPathComponent("ipA"))
            let mismatch = await c.handle(Request(.check, id: a.id))
            try expect(mismatch.error?.contains("Sai IP") == true)
            try Data("invalid".utf8).write(to: root.appendingPathComponent("ipA"))
            let malformed = await c.handle(Request(.check, id: a.id))
            try expectPresent(malformed.error)
            try Data(#"{"ip":"192.0.2.1","country":"US","timezone":"America/New_York"}"#.utf8).write(to: root.appendingPathComponent("ipA"))
            _ = try await perform(.check, a.id)
            _ = await c.handle(Request(.close, id: a.id))
            for _ in 0..<80 where c.rows().first(where: { $0.id == a.id })?.phase != .stopped {
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            _ = try await perform(.open, a.id)
            let cookieA = try await eval(a, "document.cookie") as? String
            try expect(cookieA?.contains("profile=A") == true)
            let tzAReopen = try await eval(a, "Intl.DateTimeFormat().resolvedOptions().timeZone") as? String
            try expectEqual(tzAReopen, "America/New_York")
            let log = try String(contentsOf: root.appendingPathComponent("requests"), encoding: .utf8)
            try expect(log.contains("A GET /A")); try expect(log.contains("B GET /B"))
            try expect(log.contains("B POST 4194304"))
            try expectFalse(log.contains("A POST 16777216"))
            let saved = try required(db.profiles.first { $0.id == b.id })
            _ = await c.handle(Request(.save, profile: saved, password: "wrong-password"))
            _ = await c.handle(Request(.close, id: b.id))
            for _ in 0..<80 where c.rows().first(where: { $0.id == b.id })?.phase != .stopped {
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            let denied = await c.handle(Request(.open, id: b.id))
            try expect(denied.error?.contains("407") == true, denied.error ?? "expected authentication failure")

            // Deleting an open profile closes browser and cleans its directory.
            let profileADir = root.appendingPathComponent("Profiles/\(a.id.uuidString)")
            try expect(fm.fileExists(atPath: profileADir.path))
            let deleted = await c.handle(Request(.delete, id: a.id, removeData: true))
            try expectNil(deleted.error)
            try expectFalse(db.profiles.contains { $0.id == a.id })
            try expectFalse(fm.fileExists(atPath: profileADir.path))
        } catch {
            for id in [a.id, b.id] { _ = await c.handle(Request(.close, id: id)) }
            throw error
        }
        for id in [a.id, b.id] { _ = await c.handle(Request(.close, id: id)) }
        for _ in 0..<50 where browsers.values.contains(where: { !$0.exited }) {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }
}
