import Foundation
import Core

/// One userspace VPN and a kernel-assigned loopback SOCKS port per browser session.
/// State and callbacks are confined to the worker's main queue, like Relay.
final class OpenVPNGateway: @unchecked Sendable {
    private let config: ProxyConfig
    private let password: String?
    private let executable: URL
    private var process: Process?
    private var control: FileHandle?
    private var port: UInt16?
    private var connected = false
    private var missingDNS = false
    private var ipv6Only = false
    private var stopped = false
    private var failure: String?
    private(set) var usingGoogleDNSFallback = false
    var onDisconnect: ((String) -> Void)?

    init(config: ProxyConfig, password: String?, executable: URL? = nil) {
        self.config = config
        self.password = password
        let worker = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        self.executable = executable ?? worker.deletingLastPathComponent().appendingPathComponent("ovpnlane")
    }

    var readyPort: UInt16? {
        connected && !missingDNS && !stopped && process?.isRunning == true ? port : nil
    }

    @MainActor func start() async throws {
        guard !stopped else { throw Problem("Phiên OpenVPN đã đóng.") }
        if readyPort != nil { return }
        usingGoogleDNSFallback = false
        guard password?.utf8.contains(0) != true else { throw Problem("Mật khẩu OpenVPN chứa ký tự không hợp lệ.") }
        let file = URL(fileURLWithPath: config.ovpnPath)
        guard !config.ovpnPath.isEmpty, file.pathExtension.lowercased() == "ovpn",
              (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              FileManager.default.isReadableFile(atPath: file.path) else {
            throw Problem("Hãy chọn lại tệp .ovpn có thể đọc được trong phần Sửa profile.")
        }
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw Problem("Thiếu OvpnLane trong ứng dụng. Hãy mở bản Cen Browser Hub đã đóng gói.")
        }
        let servers = try config.vpnDNSServers()
        try await connect(file, dns: servers)
        guard missingDNS else { return }

        // --dns overrides pushed settings. Retry once only after a confirmed empty list,
        // never on login failures, DNS timeouts or individual unreachable sites.
        let first = process
        discardProcess()
        guard servers.isEmpty && config.useGoogleDNSFallback else {
            let reason = servers.isEmpty ? "Máy chủ OpenVPN không cấp DNS dùng được." : "DNS đã chọn không phù hợp với mạng của VPN."
            throw Problem("\(reason) Vào Sửa profile → Proxy → OpenVPN → Chọn DNS, rồi kiểm tra lại IP.")
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while first?.isRunning == true && !stopped {
            guard ContinuousClock.now < deadline else { throw Problem("OpenVPN chưa đóng kết nối cũ để dùng DNS dự phòng. Hãy thử lại.") }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard !stopped else { throw Problem("Phiên OpenVPN đã đóng.") }
        let google = ipv6Only ? ["2001:4860:4860::8888", "2001:4860:4860::8844"] : ["8.8.8.8", "8.8.4.4"]
        try await connect(file, dns: google)
        guard !missingDNS else {
            discardProcess()
            throw Problem("OpenVPN không dùng được Google DNS dự phòng. Chọn DNS khác trong Sửa profile → Proxy → OpenVPN.")
        }
        usingGoogleDNSFallback = true
    }

    @MainActor private func connect(_ file: URL, dns: [String]) async throws {
        discardProcess()
        failure = nil
        missingDNS = false
        ipv6Only = false
        // EOF also occurs if the worker crashes. Keep shell code fixed and pass paths as arguments.
        let supervise = """
        exec 3<&0
        "$@" </dev/null 3<&- &
        vpn=$!
        ( IFS= read -r unused <&3; kill -TERM "$vpn" 2>/dev/null ) &
        watcher=$!
        wait "$vpn"
        status=$?
        kill "$watcher" 2>/dev/null
        wait "$watcher" 2>/dev/null
        exit "$status"
        """
        let child = Process(), input = Pipe(), log = Pipe()
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        child.arguments = ["-c", supervise, "cenbrowserhub-vpn", executable.path, "--config", file.path,
                           "--listen", "127.0.0.1:0", "--non-interactive", "--connect-timeout", "30"]
                          + dns.flatMap { ["--dns", $0] }
        var environment = ["PATH": "/usr/bin:/bin", "RUST_LOG": "ovpnlane=info"]
        if !config.username.isEmpty {
            environment["OVPN_USER"] = config.username
            environment["OVPN_PASS"] = password ?? ""
        }
        child.environment = environment
        child.currentDirectoryURL = file.deletingLastPathComponent()
        child.standardInput = input
        child.standardOutput = FileHandle.nullDevice
        child.standardError = log
        try child.run()
        process = child
        control = input.fileHandleForWriting
        let reader = log.fileHandleForReading
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var pending = Data()
            while true {
                let bytes = reader.availableData
                if bytes.isEmpty { break }
                pending.append(bytes)
                while let end = pending.firstIndex(of: 10) {
                    let line = String(decoding: pending[..<end], as: UTF8.self)
                    pending.removeSubrange(...end)
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.process === child else { return }
                        self.consume(line)
                    }
                }
                if pending.count > 65536 { pending.removeAll() }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.process === child else { return }
                self.ended()
            }
        }
        do {
            let deadline = ContinuousClock.now + .seconds(35)
            while process === child && readyPort == nil {
                if let failure { throw Problem(failure) }
                if connected && missingDNS { return }
                guard ContinuousClock.now < deadline else { throw Problem("OpenVPN chưa kết nối được. Kiểm tra máy chủ và thông tin đăng nhập.") }
                try await Task.sleep(nanoseconds: 80_000_000)
            }
            guard process === child else { throw Problem("Phiên OpenVPN đã đóng.") }
        } catch {
            if process === child { discardProcess() }
            throw error
        }
    }

    private func consume(_ line: String) {
        guard !stopped else { return }
        // OvpnLane reports the effective resolver list before CONNECTED. Never persist raw logs.
        if line.contains("VPN packet tunnel ready") {
            missingDNS = line.contains("dns=[]")
            ipv6Only = line.contains("ipv4=None") && line.contains("ipv6=Some(")
        }
        if line.contains("SOCKS5 listening; connections require VPN readiness"),
           let address = line.range(of: "address=127.0.0.1:"),
           let assigned = UInt16(line[address.upperBound...].prefix(while: { $0.isNumber })), assigned > 0 {
            port = assigned
        }
        if line.contains("OpenVPN event"), let event = line.components(separatedBy: "event=").last?.split(separator: " ").first {
            switch event {
            case "CONNECTED": connected = true
            case "RECONNECTING", "DISCONNECTED":
                if connected {
                    connected = false
                    onDisconnect?("Đường hầm OpenVPN đã ngắt. Kiểm tra lại IP sau khi VPN kết nối lại.")
                }
            case "AUTH_FAILED": failure = "OpenVPN từ chối xác thực. Kiểm tra tên đăng nhập và mật khẩu VPN."
            case "CERT_VERIFY_FAIL": failure = "OpenVPN không xác minh được chứng chỉ máy chủ."
            default: break
            }
        }
    }

    private func ended() {
        guard !stopped else { return }
        connected = false
        let reason = failure ?? "OpenVPN đã dừng. Kiểm tra tệp .ovpn, chứng chỉ và thông tin đăng nhập rồi chọn Thử lại."
        failure = reason
        onDisconnect?(reason)
    }

    func stop() {
        stopped = true
        discardProcess()
    }

    private func discardProcess() {
        process = nil
        port = nil
        connected = false
        try? control?.close()
        control = nil
    }

    deinit { try? control?.close() }
}
