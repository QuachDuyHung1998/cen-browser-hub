import Foundation
import Core

// Uses disposable, visible browser windows to exercise the same GPU path as the desktop app.
enum FingerprintTests {
    @MainActor static func run() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cenbrowserhub-fingerprint-\(UUID())")
        try Paths.privateDirectory(root)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("fingerprint.js"), encoding: .utf8)
        var p = Profile()
        p.fingerprint.seed = 777_888
        p.fingerprint.hardwareConcurrency = 12
        p.fingerprint.autoGeo = false
        p.fingerprint.manualTimezone = "Asia/Tokyo"
        p.fingerprint.autoLanguage = false
        p.language = "ja-JP"
        let resolved = try ChromeLaunch.resolveBrowser(for: p)
        try expect(resolved.isAntidetect)

        func sample(_ profile: Profile) async throws -> [String: String] {
            let dir = try ChromeLaunch.prepare(profile, root: root, downloadsRoot: root)
            let env = GeoCatalog.resolveEnvironment(for: profile)
            // All content is generated locally. The loopback proxy port blocks background requests.
            let args = ChromeLaunch.arguments(profile: profile, dir: dir, port: 9, isAntidetect: true, environment: env)
            let chrome = try ChromePipe(binary: resolved.executablePath, arguments: args, timezone: env.timezone)
            func close() async throws {
                await chrome.close()
                for _ in 0..<200 where !chrome.exited { try await Task.sleep(nanoseconds: 50_000_000) }
                try expect(chrome.exited, "Fingerprint test browser must exit before removing its profile")
            }
            do {
                let version = try await chrome.call("Browser.getVersion")
                print("Browser \(version["product"] ?? "unknown"), seed \(profile.fingerprint.seed)")
                try await chrome.applyEnvironment(env)
                let target = try await chrome.newTab("about:blank", background: true)
                let session = try await chrome.session(for: target)
                func read() async throws -> [String: String] {
                    let result = try await chrome.call("Runtime.evaluate", ["expression": script, "awaitPromise": true, "returnByValue": true], session: session)
                    if let error = result["exceptionDetails"] { throw Problem("Fingerprint evaluation failed: \(error)") }
                    return try required((result["result"] as? [String: Any])?["value"] as? [String: String])
                }
                let first = try await read()
                try expectEqual(try await read(), first)
                try await close()
                return first
            } catch {
                try? await close()
                throw error
            }
        }

        let first = try await sample(p)
        try expectEqual(first["cores"], "12")
        try expectEqual(first["platform"], "MacIntel")
        try expectEqual(first["webdriver"], "false")
        try expectEqual(first["language"], "ja-JP")
        try expectEqual(first["timezone"], "Asia/Tokyo")
        try expectEqual(try await sample(p), first)
        print("PASS fingerprint repeatability within a session and after reopening the same profile")
        var sameSeed = p
        sameSeed.id = UUID()
        try expectEqual(try await sample(sameSeed), first)
        print("PASS identical seed across separate profile directories")
        var secondProfile = p
        secondProfile.id = UUID()
        secondProfile.fingerprint.seed = 999_111
        let second = try await sample(secondProfile)
        for key in ["canvas", "webgl", "renderer", "audio", "rects", "fonts"] {
            print("Fingerprint \(key): seed 777888 = \(first[key] ?? "missing"), seed 999111 = \(second[key] ?? "missing")")
        }
        try expectDifferent(first["canvas"], second["canvas"])
        try expectDifferent(first["webgl"], second["webgl"])
        try expectDifferent(first["audio"], second["audio"])
        try expectDifferent(first["fonts"], second["fonts"])
        print("PASS native Canvas, WebGL, Audio and font measurements differ between seeds")
        var windows = p
        windows.id = UUID()
        windows.fingerprint.platform = .windows
        windows.fingerprint.brand = "Edge"
        windows.fingerprint.hardwareConcurrency = 4
        let win = try await sample(windows)
        try expectEqual(win["platform"], "Win32")
        try expectEqual(win["cores"], "4")
        try expect(win["userAgent"]?.contains("Edg/") == true)
        try expect(win["userAgent"]?.contains("Windows NT") == true)
        print("PASS macOS and Windows platform selection, Edge brand, CPU count, language, timezone and webdriver")
    }
}
