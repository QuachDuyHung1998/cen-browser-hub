import Foundation
import Core

func expect(_ value: Bool, _ explanation: String = "", file: StaticString = #fileID, line: Int = #line) throws {
    if !value { throw Problem("\(file):\(line) \(explanation.isEmpty ? "condition failed" : explanation)") }
}
func expectFalse(_ value: Bool, file: StaticString = #fileID, line: Int = #line) throws {
    try expect(!value, file: file, line: line)
}
func expectEqual<T: Equatable>(_ a: T, _ b: T, file: StaticString = #fileID, line: Int = #line) throws {
    try expect(a == b, "expected \(b), got \(a)", file: file, line: line)
}
func expectDifferent<T: Equatable>(_ a: T, _ b: T, file: StaticString = #fileID, line: Int = #line) throws {
    try expect(a != b, file: file, line: line)
}
func expectNil<T>(_ value: T?, file: StaticString = #fileID, line: Int = #line) throws {
    try expect(value == nil, file: file, line: line)
}
func expectPresent<T>(_ value: T?, file: StaticString = #fileID, line: Int = #line) throws {
    try expect(value != nil, file: file, line: line)
}
func expectThrows<T>(_ body: @autoclosure () throws -> T, file: StaticString = #fileID, line: Int = #line) throws {
    do { _ = try body() } catch { return }
    throw Problem("\(file):\(line) expected an error")
}
func required<T>(_ value: T?, file: StaticString = #fileID, line: Int = #line) throws -> T {
    guard let value else { throw Problem("\(file):\(line) missing value") }
    return value
}

@main enum Runner {
    @MainActor static func main() async {
        signal(SIGPIPE, SIG_IGN)
        do {
            if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--http-upload-fixture",
               let port = UInt16(CommandLine.arguments[2]), port > 0 {
                var config = ProxyConfig()
                config.host = "127.0.0.1"
                config.port = Int(port)
                let relay = Relay(config: config, password: nil)
                let listener = try await relay.start()
                relay.allow()
                print(listener)
                fflush(stdout)
                _ = await Task.detached { FileHandle.standardInput.readDataToEndOfFile() }.value
                relay.stop()
                return
            }
            if CommandLine.arguments.contains("--fingerprint-only") {
                try await FingerprintTests.run()
                return
            }
            if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--openvpn-fixture" {
                try await OpenVPNTests.live(profilePath: CommandLine.arguments[2], spki: CommandLine.arguments[3])
                print("PASS OpenVPN upload during a stalled connection, helper restart, IP recheck, disconnect isolation and session close")
                return
            }
            try OpenVPNTests.configuration()
            try await ManagementTests.run()
            print("PASS proxy delimiters, CSV, legacy profile data, backups, history, cache and 1,000-profile IPC")
            try ProfileTests().testProductDirectoryAfterRename()
            try ProfileTests().testIPAndHostValidation()
            try ProfileTests().testProxySchemeCompatibility()
            try ProfileTests().testQuickProxyParsing()
            try ProfileTests().testDuplicateStartsWithoutIdentityOrSecrets()
            try ProfileTests().testBackupEncodeDecode()
            try ProfileTests().testGeoEnvironmentAndAntidetectValidation()
            try await StorageTests().testPersistAndReserve()
            try await StorageTests().testDeleteAndImportProfiles()
            try await StorageTests().testRetryDeleteAfterCleanupFailure()
            try StorageTests().testGeoCacheAndPinOwnership()
            try StorageTests().testBrowserRecognition()
            try StorageTests().testOnlyUpstreamReceivesConfiguredBasic()
            try StorageTests().testNonTunnelResponseForcesClose()
            try StorageTests().testRecheckCooldown()
            try StorageTests().testAntidetectArgumentsAndProbeParsing()
            print("PASS profile validation, browser recognition, IP-scoped geo cache, backup/import, delete and proxy headers")
            let antidetect = CommandLine.arguments.contains("--antidetect")
            if antidetect {
                let browser = try ChromeLaunch.resolveBrowser(for: Profile())
                try expect(browser.isAntidetect, "Auto mode must select the installed Fingerprint Chromium")
                print("PASS automatic detection: \(browser.displayName), \(browser.executablePath)")
            }
            try await BrowserTests().testChromeProfilesThroughHTTPAndHTTPSProxies(antidetect: antidetect)
            print("PASS Chrome first-request language, popup, timezone and coordinates, concurrent pinning, probe failover, uploads and cleanup")
            if antidetect { try await FingerprintTests.run() }
        } catch {
            FileHandle.standardError.write(Data("FAIL \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}
