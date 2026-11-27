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
            try ProfileTests().testIPAndHostValidation()
            try ProfileTests().testProxySchemeCompatibility()
            try ProfileTests().testQuickProxyParsing()
            try ProfileTests().testDuplicateStartsWithoutIdentityOrSecrets()
            try ProfileTests().testBackupEncodeDecode()
            try ProfileTests().testGeoEnvironmentAndAntidetectValidation()
            try await StorageTests().testPersistAndReserve()
            try await StorageTests().testDeleteAndImportProfiles()
            try StorageTests().testOnlyUpstreamReceivesConfiguredBasic()
            try StorageTests().testNonTunnelResponseForcesClose()
            try StorageTests().testRecheckCooldown()
            try StorageTests().testAntidetectArgumentsAndProbeParsing()
            print("PASS profile validation, antidetect model, geo resolution, backup/import, delete and proxy headers")
            try await BrowserTests().testChromeProfilesThroughHTTPAndHTTPSProxies()
            print("PASS Chrome antidetect timezone/locale sync, webdriver stealth, probe failover, uploads and cleanup")
        } catch {
            FileHandle.standardError.write(Data("FAIL \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}
