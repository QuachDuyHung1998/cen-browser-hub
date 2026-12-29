import Foundation
import Network
import Security
import Core

final class BrowserTests {
    @MainActor func testChromeProfilesThroughHTTPAndHTTPSProxies(antidetect: Bool = false) async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("cenbrowserhub-test-\(UUID())")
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
        try await OpenVPNTests.measurements(root: root, spki: spki, antidetect: antidetect)
        print("PASS isolated OpenVPN DNS selection, SOCKS failures and headless IP checks")
        let cert = try Data(contentsOf: root.appendingPathComponent("cert.der"))
        var browsers = [UUID: ChromePipe]()
        let db = try Storage(root: root.appendingPathComponent("db"))
        let c = Coordinator(storage: db, makeBrowser: { p, port, probeDirectory in
            let dir = try probeDirectory ?? ChromeLaunch.prepare(p, root: root, downloadsRoot: root.appendingPathComponent("downloads"))
            let env = GeoCatalog.resolveEnvironment(for: p)
            let resolved = try ChromeLaunch.resolveBrowser(for: p)
            try expectEqual(resolved.isAntidetect, antidetect)
            // --headless=new enables Blink's AutomationControlled flag unlike normal desktop windows; pair it in headless fixtures.
            let args = ["--headless=new", "--disable-blink-features=AutomationControlled", "--ignore-certificate-errors-spki-list=\(spki)"] +
                ChromeLaunch.arguments(profile: p, dir: dir, port: port, isAntidetect: resolved.isAntidetect,
                                       supportsDeviceMemory: resolved.supportsDeviceMemory, environment: env)
            let browser = try ChromePipe(binary: resolved.executablePath, arguments: args, timezone: env.timezone)
            if probeDirectory == nil { browsers[p.id] = browser }
            return (browser, resolved)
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
        func make(_ label: String, _ port: Int, _ scheme: ProxyScheme, pages: String? = nil) async throws -> Profile {
            var p = Profile(); p.name = label; p.proxy.host = "127.0.0.1"; p.proxy.port = port; p.proxy.username = "tester"
            p.proxy.scheme = scheme
            p.fingerprint.browser = antidetect ? .antidetect : .chrome
            p.pages = pages ?? "https://web.cen.invalid/\(label)"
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
        let a = try await make("A", ports[0], .https, pages: "https://unavailable.cen.invalid/\nhttps://web.cen.invalid/A")
        let b = try await make("B", ports[1], .http)
        var cleanupIDs = [a.id, b.id]
        do {
            let pendingCheck = Task { @MainActor in await c.handle(Request(.check, id: a.id)) }
            for _ in 0..<100 where c.rows().first?.phase != .checking { try await Task.sleep(nanoseconds: 5_000_000) }
            try expectEqual(c.rows().first?.phase, .checking)
            _ = await c.handle(Request(.close, id: a.id))
            _ = await pendingCheck.value
            try expectEqual(c.rows().first?.phase, .stopped)
            try expectNil(browsers[a.id])
            async let openA = perform(.check, a.id)
            async let openB = perform(.open, b.id)
            let (seenA, seenB) = try await (openA, openB)
            try expectEqual(seenA.phase, .awaitingPin); try expectEqual(seenB.phase, .awaitingPin)
            try expectNil(browsers[a.id])
            try expectFalse(fm.fileExists(atPath: root.appendingPathComponent("requests").path))
            let partiallyOpened = try await perform(.pin, a.id)
            try expectEqual(partiallyOpened.phase, .ready)
            try expect(partiallyOpened.message.contains("unavailable.cen.invalid"), partiallyOpened.message)
            _ = try await perform(.pin, b.id)
            try expectEqual(db.profiles.first { $0.id == a.id }?.pinnedIP, "192.0.2.1")
            try expectEqual(db.profiles.first { $0.id == b.id }?.pinnedIP, "192.0.2.2")
            try expectEqual(db.profiles.first { $0.id == a.id }?.geo.timezone, "America/New_York")
            try expectEqual(db.profiles.first { $0.id == b.id }?.geo.timezone, "Asia/Tokyo")
            try expectEqual(try await eval(a, "window.firstRead") as? [String], ["en-US", "en-US", "en-US", "America/New_York"])
            let jp = ["ja-JP", "ja-JP", "ja-JP", "Asia/Tokyo"]
            try expectEqual(try await eval(b, "window.firstRead") as? [String], jp)
            var change = try required(db.profiles.first { $0.id == a.id })
            let currentPin = change.pinnedIP
            change.pinnedIP = "192.0.2.77"
            try db.save(change, newPassword: nil, reserved: [:])
            let changed = try await perform(.check, a.id)
            try expect(changed.pending)
            try expectEqual(changed.displayedPin, currentPin)
            try expectEqual(changed.latestMeasurement, currentPin)
            try expectEqual(changed.profile.pinnedIP, "192.0.2.77")
            change = changed.profile
            change.pinnedIP = currentPin
            try db.save(change, newPassword: nil, reserved: [:])
            try expectFalse(try await perform(.check, a.id).pending)
            let chromeB = try required(browsers[b.id])
            func verifyJapaneseTab(_ id: String) async throws {
                let session = try await chromeB.session(for: id)
                for _ in 0..<50 {
                    let result = try await chromeB.call("Runtime.evaluate", ["expression": "window.firstRead", "returnByValue": true], session: session)
                    if let observed = (result["result"] as? [String: Any])?["value"] as? [String] {
                        try expectEqual(observed, jp)
                        try await chromeB.call("Target.closeTarget", ["targetId": id])
                        return
                    }
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                let page = try await chromeB.targets().first { $0["targetId"] as? String == id }
                let row = try required(c.rows().first { $0.id == b.id })
                throw Problem("Thiếu kết quả ở \(page?["url"] as? String ?? id), trạng thái \(row.phase), \(row.message)")
            }
            try await verifyJapaneseTab(chromeB.newTab("https://web.cen.invalid/direct", background: true))
            let parent = try required(try await chromeB.targets().first { ($0["url"] as? String)?.hasSuffix("/B") == true })
            let parentSession = try await chromeB.session(for: try required(parent["targetId"] as? String))
            try await chromeB.call("Runtime.evaluate", ["expression": "window.open('/popup'); true", "userGesture": true], session: parentSession)
            var popup: String?
            for _ in 0..<50 where popup == nil {
                let pages = try await chromeB.targets()
                popup = pages.first { ($0["url"] as? String)?.hasSuffix("/popup") == true }?["targetId"] as? String
                if popup == nil { try await Task.sleep(nanoseconds: 100_000_000) }
            }
            try await verifyJapaneseTab(try required(popup))
            try await chromeB.call("Browser.grantPermissions", ["origin": "https://web.cen.invalid", "permissions": ["geolocation"]])
            let coords = try await eval(b, "new Promise(r => navigator.geolocation.getCurrentPosition(p => r([p.coords.latitude, p.coords.longitude]), () => r([]), {timeout: 3000}))") as? [Double]
            let environment = GeoCatalog.resolveEnvironment(for: try required(db.profiles.first { $0.id == b.id }))
            try expectEqual(coords, [try required(environment.latitude), try required(environment.longitude)])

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

            // Verify live CDP Cookie export (JSON & Netscape) and import through Coordinator.
            var exportJSONReq = Request(.exportCookies, id: a.id)
            exportJSONReq.cookieFormat = .json
            let exportedCookies = await c.handle(exportJSONReq)
            try expectNil(exportedCookies.error)
            try expect(exportedCookies.cookieText?.contains("\"profile\"") == true)
            var importCookieReq = Request(.importCookies, id: b.id)
            importCookieReq.cookieText = "# Netscape HTTP Cookie File\nweb.cen.invalid\tFALSE\t/\tTRUE\t0\tinjected\tfrom_hub\n"
            let importedCookieReply = await c.handle(importCookieReq)
            try expectNil(importedCookieReply.error)
            try expectEqual(importedCookieReply.cookieCount, 1)
            let cookieBAfterImport = try await eval(b, "document.cookie") as? String
            try expect(cookieBAfterImport?.contains("injected=from_hub") == true)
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
            try Data(#"{"ip":"192.0.2.7","timezone":"Europe/Berlin","country":"DE","latitude":52.52,"longitude":13.4}"#.utf8).write(to: root.appendingPathComponent("ipA"))
            let mismatch = await c.handle(Request(.check, id: a.id))
            try expect(mismatch.error?.contains("Sai IP") == true)
            try expectEqual(mismatch.rows.first { $0.id == a.id }?.profile.lastIP, "192.0.2.7")
            try expectEqual(mismatch.rows.first { $0.id == a.id }?.profile.geo.countryCode, "US")
            try Data("invalid".utf8).write(to: root.appendingPathComponent("ipA"))
            let malformed = await c.handle(Request(.check, id: a.id))
            try expectPresent(malformed.error)
            try Data(#"{"ip":"192.0.2.1"}"#.utf8).write(to: root.appendingPathComponent("ipA"))
            let recovered = try await perform(.check, a.id)
            try expectEqual(recovered.profile.geo.countryCode, "US")
            try expectEqual(recovered.profile.geo.timezone, "America/New_York")
            try expectEqual(recovered.profile.geo.latitude, 40.7128)
            _ = await c.handle(Request(.close, id: a.id))
            for _ in 0..<80 where c.rows().first(where: { $0.id == a.id })?.phase != .stopped {
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            let pinnedCheck = try await perform(.check, a.id)
            try expectEqual(pinnedCheck.phase, .stopped)
            try expect(browsers[a.id]?.exited == true)
            _ = try await perform(.open, a.id)
            let previousPID = browsers[a.id]?.pid
            let restarted = try await perform(.restart, a.id)
            try expectEqual(restarted.phase, .ready)
            try expectDifferent(previousPID, browsers[a.id]?.pid)
            try expectPresent(restarted.profile.lastOpenedAt)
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

            // Both candidates see the same free IP before either user confirms it.
            let one = try await make("C", ports[0], .https)
            let two = try await make("D", ports[0], .https)
            cleanupIDs += [one.id, two.id]
            for id in [one.id, two.id] {
                try expectEqual(try await perform(.open, id).phase, .awaitingPin)
            }
            async let firstPin = c.handle(Request(.pin, id: one.id))
            async let secondPin = c.handle(Request(.pin, id: two.id))
            let replies = await [firstPin, secondPin]
            try expectEqual(replies.filter { $0.error == nil }.count, 1)
            try expectEqual(replies.filter { $0.error?.contains("thuộc profile") == true }.count, 1)
            try expectEqual(db.profiles.filter { $0.pinnedIP == "192.0.2.1" }.count, 1)
        } catch {
            for id in cleanupIDs { _ = await c.handle(Request(.close, id: id)) }
            throw error
        }
        for id in cleanupIDs { _ = await c.handle(Request(.close, id: id)) }
        for _ in 0..<50 where browsers.values.contains(where: { !$0.exited }) {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }
}
