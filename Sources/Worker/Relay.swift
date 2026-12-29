import Foundation
import Network
import Security
import Core

struct ProbeEndpoint: Sendable {
    let host: String
    let path: String
    let json: Bool
    let richGeo: Bool
}

struct ProbeResult: Sendable, Equatable {
    let ip: String
    var geo: GeoSnapshot

    static func parse(_ body: String, json: Bool) -> ProbeResult? {
        if !json {
            guard let ip = canonicalIP(body.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
            return ProbeResult(ip: ip, geo: GeoSnapshot())
        }
        guard let object = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] else {
            return nil
        }
        if let success = object["success"] as? Bool, !success { return nil }
        let rawIP = (object["ip"] as? String) ?? (object["ipAddress"] as? String) ?? (object["query"] as? String)
        guard let rawIP, let ip = canonicalIP(rawIP) else { return nil }

        var tz = ""
        if let tzString = object["timezone"] as? String, GeoCatalog.isValidTimezone(tzString) {
            tz = tzString.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let tzDict = object["timezone"] as? [String: Any],
                  let tzID = tzDict["id"] as? String, GeoCatalog.isValidTimezone(tzID) {
            tz = tzID.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let tzList = object["timeZones"] as? [String],
                  let first = tzList.first(where: { GeoCatalog.isValidTimezone($0) }) {
            tz = first.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var country = ""
        let rawCountry = (object["country_code"] as? String) ?? (object["countryCode"] as? String) ?? (object["country"] as? String)
        if let rawCountry {
            let trimmed = rawCountry.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if trimmed.range(of: #"^[A-Z]{2}$"#, options: .regularExpression) != nil {
                country = trimmed
            }
        }

        var lat = (object["latitude"] as? NSNumber)?.doubleValue
        var lon = (object["longitude"] as? NSNumber)?.doubleValue
        if (lat == nil || lon == nil), let loc = object["loc"] as? String {
            let parts = loc.split(separator: ",")
            if parts.count == 2, let parsedLat = Double(parts[0].trimmingCharacters(in: .whitespaces)),
               let parsedLon = Double(parts[1].trimmingCharacters(in: .whitespaces)) {
                lat = parsedLat
                lon = parsedLon
            }
        }
        if let la = lat, let lo = lon, (!(-90.0...90.0).contains(la) || !(-180.0...180.0).contains(lo)) {
            lat = nil; lon = nil
        }
        return ProbeResult(ip: ip, geo: GeoSnapshot(timezone: tz, countryCode: country, latitude: lat, longitude: lon))
    }
}

struct ProxyRequest {
    let host: String
    let port: Int
    let tunnel: Bool
    let header: Data

    init(_ data: Data, authorization: String?, originForm: Bool = false) throws {
        guard let text = String(data: data, encoding: .isoLatin1) else { throw Problem("Yêu cầu proxy không hợp lệ.") }
        let lines = text.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        guard parts.count == 3, parts[2].hasPrefix("HTTP/1.") else { throw Problem("Yêu cầu HTTP không hợp lệ.") }
        tunnel = parts[0] == "CONNECT"
        let target = String(parts[1])
        let url = URLComponents(string: tunnel ? "https://\(target)" : target)
        guard let url, let host = url.host?.lowercased(), !host.isEmpty, url.user == nil, url.password == nil,
              tunnel ? (url.path.isEmpty && url.query == nil && url.fragment == nil) : url.scheme?.lowercased() == "http",
              (1...65535).contains(url.port ?? (tunnel ? 443 : 80)) else { throw Problem("Địa chỉ đích không hợp lệ.") }
        self.host = host
        self.port = url.port ?? (tunnel ? 443 : 80)
        var headers = [String(lines[0])]
        if originForm && !tunnel {
            var path = url.percentEncodedPath.isEmpty ? "/" : url.percentEncodedPath
            if let query = url.percentEncodedQuery { path += "?" + query }
            headers[0] = "\(parts[0]) \(path) \(parts[2])"
        }
        for line in lines.dropFirst() where !line.isEmpty {
            guard let sep = line.firstIndex(of: ":"), !line.hasPrefix(" "), !line.hasPrefix("\t") else { throw Problem("Header không hợp lệ.") }
            let key = line[..<sep].lowercased()
            if ["proxy-authorization", "proxy-connection", "connection", "keep-alive"].contains(key) { continue }
            headers.append(line)
        }
        if let authorization { headers.append("Proxy-Authorization: Basic \(authorization)") }
        if !tunnel { headers.append("Connection: close") }
        header = (headers.joined(separator: "\r\n") + "\r\n\r\n").data(using: .isoLatin1)!
    }
}

// State and all Network.framework callbacks are confined to the main dispatch queue.
final class Relay {
    static let defaultProbeEndpoints: [ProbeEndpoint] = [
        ProbeEndpoint(host: "ipwho.is", path: "/", json: true, richGeo: true),
        ProbeEndpoint(host: "ipinfo.io", path: "/json", json: true, richGeo: true),
        ProbeEndpoint(host: "free.freeipapi.com", path: "/api/json", json: true, richGeo: true),
        ProbeEndpoint(host: "api64.ipify.org", path: "/?format=json", json: true, richGeo: false),
        ProbeEndpoint(host: "api.ipify.org", path: "/?format=json", json: true, richGeo: false),
        ProbeEndpoint(host: "checkip.amazonaws.com", path: "/", json: false, richGeo: false),
        ProbeEndpoint(host: "icanhazip.com", path: "/", json: false, richGeo: false)
    ]
    static let probeHosts = Set(defaultProbeEndpoints.map(\.host))

    static func orderedProbes(preferredIP: String) -> [ProbeEndpoint] {
        let rich = defaultProbeEndpoints.filter(\.richGeo)
        let plain = defaultProbeEndpoints.filter { !$0.richGeo }
        guard !preferredIP.isEmpty else { return rich + plain }
        if preferredIP.contains(":") {
            let v6Plain = plain.sorted { a, b in
                let a6 = a.host == "api64.ipify.org" || a.host == "icanhazip.com"
                let b6 = b.host == "api64.ipify.org" || b.host == "icanhazip.com"
                return a6 && !b6
            }
            return rich + v6Plain
        } else {
            // Prefer IPv4-friendly endpoints so dual-stack gateways match pinned IPv4 addresses.
            let v4Rich = rich.sorted { a, b in
                (a.host == "ipinfo.io") && (b.host != "ipinfo.io")
            }
            let v4Plain = plain.sorted { a, b in
                let a4 = a.host == "api.ipify.org" || a.host == "checkip.amazonaws.com"
                let b4 = b.host == "api.ipify.org" || b.host == "checkip.amazonaws.com"
                return a4 && !b4
            }
            return v4Rich + v4Plain
        }
    }

    static func closingResponseHeader(_ head: Data) -> Data {
        guard let text = String(data: head, encoding: .isoLatin1) else {
            return head + Data("\r\n\r\n".utf8)
        }
        let lines = text.components(separatedBy: "\r\n")
        guard let statusLine = lines.first, !statusLine.isEmpty else {
            return head + Data("\r\n\r\n".utf8)
        }
        var headers = [statusLine]
        for line in lines.dropFirst() where !line.isEmpty {
            if let sep = line.firstIndex(of: ":") {
                let key = line[..<sep].trimmingCharacters(in: .whitespaces).lowercased()
                if ["connection", "proxy-connection", "keep-alive"].contains(key) { continue }
            }
            headers.append(line)
        }
        headers.append("Connection: close")
        return (headers.joined(separator: "\r\n") + "\r\n\r\n").data(using: .isoLatin1)!
    }

    private let httpEndpoint: NWEndpoint?
    let vpn: OpenVPNGateway?
    let isSOCKS5: Bool
    let proxyUsername: String
    let proxyPassword: String?
    var upstreamEndpoint: NWEndpoint? {
        if let vpn {
            guard let port = vpn.readyPort else { return nil }
            return .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        }
        return httpEndpoint
    }
    let auth: String?
    let recheckCooldown: TimeInterval
    let transport: () -> NWParameters
    private var listener: NWListener?
    private var clients = [UUID: Flow]()
    private(set) var probeTransfers = 0
    fileprivate(set) var probeProblem: String?
    private(set) var generation = 0
    private(set) var open = false
    private var verifiedUntil = ContinuousClock.now
    private var waiting: [(Bool) -> Void] = []
    var onRecheck: (() -> Void)?
    var onFault: ((String) -> Void)?
    private var startup: CheckedContinuation<UInt16, Error>?

    init(config: ProxyConfig, password: String?, recheckCooldown: TimeInterval = 45, vpnExecutable: URL? = nil,
         tlsOptions: @escaping () -> NWProtocolTLS.Options = Relay.tlsOptions) {
        isSOCKS5 = config.scheme == .socks5
        proxyUsername = config.username
        proxyPassword = password
        if config.scheme == .openVPN {
            vpn = OpenVPNGateway(config: config, password: password, executable: vpnExecutable)
            httpEndpoint = nil
            auth = nil
        } else {
            vpn = nil
            httpEndpoint = .hostPort(host: NWEndpoint.Host(config.host), port: NWEndpoint.Port(rawValue: UInt16(config.port))!)
            auth = (isSOCKS5 || config.username.isEmpty) ? nil : Data("\(config.username):\(password ?? "")".utf8).base64EncodedString()
        }
        self.recheckCooldown = recheckCooldown
        transport = {
            let tcp = NWProtocolTCP.Options()
            tcp.connectionTimeout = 12
            tcp.enableKeepalive = true
            tcp.keepaliveIdle = 15
            tcp.keepaliveInterval = 5
            tcp.keepaliveCount = 3
            return NWParameters(tls: config.scheme == .https ? tlsOptions() : nil, tcp: tcp)
        }
    }

    static func tlsOptions() -> NWProtocolTLS.Options {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "http/1.1")
        return tls
    }

    @MainActor func start() async throws -> UInt16 {
        if let vpn {
            vpn.onDisconnect = { [weak self] reason in self?.fault(reason) }
            try await vpn.start()
        }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: params)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] conn in
            guard let self else { conn.cancel(); return }
            let flow = Flow(client: conn, relay: self)
            self.clients[flow.id] = flow
            flow.start()
        }
        return try await withCheckedThrowingContinuation { continuation in
            startup = continuation
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self else { return }
                switch state {
                case .ready:
                    guard let port = listener?.port?.rawValue else { return }
                    startup?.resume(returning: port)
                    startup = nil
                case .failed(let error):
                    if let startup { startup.resume(throwing: error); self.startup = nil }
                    else { fault("Cổng proxy nội bộ gặp lỗi.") }
                case .cancelled:
                    startup?.resume(throwing: Problem("Đã đóng cổng proxy."))
                    startup = nil
                default: break
                }
            }
            listener.start(queue: .main)
        }
    }
    func allow() {
        open = true
        verifiedUntil = .now + .seconds(recheckCooldown)
        releaseWaiting(true)
    }
    func markNeedsRecheck() {
        if open { verifiedUntil = .now }
    }
    func holdNew() {
        open = false
        releaseWaiting(false)
    }
    private func releaseWaiting(_ accepted: Bool) {
        let work = waiting
        waiting.removeAll()
        for resume in work { resume(accepted) }
    }
    func admit(probe: Bool, completion: @escaping (Bool) -> Void) {
        if probe || (open && ContinuousClock.now < verifiedUntil) { completion(true); return }
        guard open, waiting.count < 128 else { completion(false); return }
        waiting.append(completion)
        if waiting.count == 1 { onRecheck?() }
    }
    func resetProbe() {
        probeProblem = nil
        for flow in Array(clients.values) where flow.isProbe { flow.finish() }
    }
    func recordProbe() { probeTransfers += 1 }
    func remove(_ id: UUID) { clients[id] = nil }
    private func invalidateConnections() {
        holdNew()
        generation += 1
        for flow in Array(clients.values) { flow.finish() }
    }
    @MainActor func reconnectVPNIfNeeded() async throws {
        guard let vpn, vpn.readyPort == nil else { return }
        invalidateConnections()
        try await vpn.start()
    }
    func fault(_ reason: String) {
        invalidateConnections()
        onFault?(reason)
    }
    func stop() {
        onFault = nil
        vpn?.stop()
        fault("Đã đóng phiên.")
        listener?.cancel()
        listener = nil
    }

    @MainActor static func probeProxy(config: ProxyConfig, password: String?,
                                      tlsOptions: @escaping () -> NWProtocolTLS.Options = Relay.tlsOptions) async -> ProxyHealth {
        let started = ContinuousClock.now
        var faultReason: String?
        let relay = Relay(config: config, password: password, recheckCooldown: 60, tlsOptions: tlsOptions)
        relay.onFault = { reason in faultReason = reason }
        defer { relay.stop() }
        do {
            let port = try await relay.start()
            relay.allow()
            let sessionCfg = URLSessionConfiguration.ephemeral
            sessionCfg.timeoutIntervalForRequest = 8
            sessionCfg.timeoutIntervalForResource = 10
            sessionCfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            sessionCfg.connectionProxyDictionary = [
                "HTTPEnable": 1,
                "HTTPProxy": "127.0.0.1",
                "HTTPPort": Int(port),
                "HTTPSEnable": 1,
                "HTTPSProxy": "127.0.0.1",
                "HTTPSPort": Int(port)
            ]
            let session = URLSession(configuration: sessionCfg)
            defer { session.invalidateAndCancel() }
            let probes = [defaultProbeEndpoints[0], defaultProbeEndpoints[1], defaultProbeEndpoints[4], defaultProbeEndpoints[5]]
            var lastError = "Không nhận được phản hồi từ dịch vụ kiểm tra IP."
            for ep in probes {
                if let faultReason { return ProxyHealth(reachable: false, error: faultReason) }
                let sep = ep.path.contains("?") ? "&" : "?"
                guard let url = URL(string: "https://\(ep.host)\(ep.path)\(sep)check=\(UUID().uuidString)") else { continue }
                let t0 = ContinuousClock.now
                do {
                    let (data, response) = try await session.data(from: url)
                    guard (response as? HTTPURLResponse)?.statusCode == 200,
                          let body = String(data: data, encoding: .utf8),
                          let parsed = ProbeResult.parse(body, json: ep.json) else {
                        lastError = faultReason ?? "Phản hồi kiểm tra IP từ \(ep.host) không hợp lệ."
                        continue
                    }
                    let elapsed = t0.duration(to: ContinuousClock.now)
                    let ms = max(1, Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000))
                    return ProxyHealth(reachable: true, ip: parsed.ip, countryCode: parsed.geo.countryCode,
                                       timezone: parsed.geo.timezone, latencyMs: ms)
                } catch {
                    lastError = faultReason ?? error.localizedDescription
                }
            }
            let total = started.duration(to: ContinuousClock.now)
            let ms = Int(total.components.seconds * 1000 + total.components.attoseconds / 1_000_000_000_000_000)
            return ProxyHealth(reachable: false, latencyMs: ms, error: faultReason ?? lastError)
        } catch {
            return ProxyHealth(reachable: false, error: faultReason ?? error.localizedDescription)
        }
    }
}

private final class Flow {
    let id = UUID()
    let client: NWConnection
    unowned let relay: Relay
    var upstream: NWConnection?
    var isProbe = false
    var ended = false
    private var timeout: DispatchSourceTimer?
    private static let httpIdleSeconds = 30
    private var isTunnel = false
    private var establishedTunnel = false
    private var initial = Data()
    private var recordedProbe = false
    private var reachedVPNGateway = false
    init(client: NWConnection, relay: Relay) { self.client = client; self.relay = relay }

    private func startTimeout(seconds: Int, action: @escaping (Flow) -> Void) {
        timeout?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.setEventHandler { [weak self] in
            guard let self, !ended else { return }
            action(self)
        }
        timer.schedule(deadline: .now() + .seconds(seconds))
        timeout = timer
        timer.activate()
    }

    private func noteHTTPProgress() {
        if !isTunnel { timeout?.schedule(deadline: .now() + .seconds(Self.httpIdleSeconds)) }
    }

    func start() {
        client.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready: readHeader(client, buffer: Data()) { [weak self] head, extra in self?.connect(head, extra) }
            case .failed, .cancelled: finish()
            default: break
            }
        }
        client.start(queue: .main)
    }
    private func readHeader(_ conn: NWConnection, buffer: Data, done: @escaping (Data, Data) -> Void) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, eof, error in
            guard let self, !ended else { return }
            var accumulated = buffer
            accumulated.append(data ?? Data())
            if conn === upstream, let data, !data.isEmpty { noteHTTPProgress() }
            if let boundary = accumulated.range(of: Data("\r\n\r\n".utf8)), boundary.lowerBound < 65536 {
                done(Data(accumulated[..<boundary.lowerBound]), Data(accumulated[boundary.upperBound...]))
            } else if accumulated.count > 65536 || eof || error != nil {
                if conn === upstream && !isProbe { upstreamFailed("Mất kết nối đến proxy khi thiết lập đường truyền.") }
                else { finish() }
            } else { readHeader(conn, buffer: accumulated, done: done) }
        }
    }
    private func reject(_ status: String) {
        guard !ended else { return }
        ended = true
        timeout?.cancel()
        upstream?.cancel()
        client.send(content: Data("HTTP/1.1 \(status)\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8),
                    completion: .contentProcessed { [client] _ in client.cancel() })
        relay.remove(id)
    }
    private func connect(_ head: Data, _ extra: Data) {
        guard let request = try? ProxyRequest(head, authorization: relay.auth, originForm: relay.vpn != nil || relay.isSOCKS5) else { reject("400 Bad Request"); return }
        isProbe = request.tunnel && Relay.probeHosts.contains(request.host) && request.port == 443
        relay.admit(probe: isProbe) { [weak self] accepted in
            guard let self, !ended else { return }
            if accepted { openUpstream(request, extra) } else { reject("503 Profile Locked") }
        }
    }
    private func openUpstream(_ request: ProxyRequest, _ extra: Data) {
        initial = extra
        isTunnel = request.tunnel
        guard let endpoint = relay.upstreamEndpoint else {
            relay.fault("OpenVPN chưa kết nối. Chọn Thử lại để kết nối và kiểm tra IP.")
            return
        }
        let conn = NWConnection(to: endpoint, using: relay.transport())
        upstream = conn
        startTimeout(seconds: 15) { flow in
            if flow.isProbe && flow.relay.probeProblem == nil {
                flow.relay.probeProblem = "Kết nối qua proxy hết thời gian chờ."
            }
            flow.upstreamFailed("Proxy không trả lời đúng hạn.")
        }
        conn.stateUpdateHandler = { [weak self] state in
            guard let self, !ended else { return }
            switch state {
            case .ready:
                if relay.vpn != nil {
                    reachedVPNGateway = true
                    Task { @MainActor in await self.openViaSOCKS(request, on: conn, isVPN: true) }
                } else if relay.isSOCKS5 {
                    Task { @MainActor in await self.openViaSOCKS(request, on: conn, isVPN: false) }
                } else { sendRequest(request, to: conn) }
            case .waiting(let error), .failed(let error):
                if case .tls = error {
                    relay.fault("Bắt tay TLS với proxy thất bại. Nếu địa chỉ proxy bắt đầu bằng http://, chọn HTTP trong Sửa profile → Proxy. \(error.localizedDescription)")
                } else {
                    upstreamFailed("Không kết nối được với proxy. \(error.localizedDescription)")
                }
            default: break
            }
        }
        conn.start(queue: .main)
    }
    @MainActor private func openViaSOCKS(_ request: ProxyRequest, on conn: NWConnection, isVPN: Bool) async {
        do {
            try await SOCKSTunnel.connect(
                conn,
                to: request.host,
                port: request.port,
                username: isVPN ? "" : relay.proxyUsername,
                password: isVPN ? nil : relay.proxyPassword,
                label: isVPN ? "OpenVPN" : "Proxy SOCKS5"
            )
        } catch let authError as SOCKSTunnel.AuthenticationError {
            if !ended {
                if isProbe { relay.probeProblem = authError.localizedDescription }
                relay.fault(authError.localizedDescription)
            }
            return
        } catch {
            if !ended {
                if isProbe { relay.probeProblem = error.localizedDescription }
                reject(isVPN ? "502 VPN connection failed" : "502 SOCKS5 connection failed")
            }
            return
        }
        guard !ended, relay.open || isProbe else { finish(); return }
        establishedTunnel = true
        if isTunnel { response(Data("HTTP/1.1 200 OK".utf8), Data()) }
        else { sendRequest(request, to: conn) }
    }
    private func sendRequest(_ request: ProxyRequest, to conn: NWConnection) {
        timeout?.cancel()
        conn.send(content: request.header, completion: .contentProcessed { [weak self] error in
            guard let self, !ended else { return }
            guard error == nil else { upstreamFailed("Không gửi được yêu cầu đến proxy."); return }
            startTimeout(seconds: isTunnel ? 15 : Self.httpIdleSeconds) { flow in
                if flow.isProbe { flow.finish() }
                else if flow.isTunnel { flow.upstreamFailed("Proxy không phản hồi yêu cầu đúng hạn.") }
                else { flow.reject("504 Gateway Timeout") }
            }
            if !isTunnel { forwardInitial() }
            readHeader(conn, buffer: Data()) { [weak self] head, rest in self?.response(head, rest) }
        })
    }
    private func response(_ head: Data, _ extra: Data) {
        timeout?.cancel()
        timeout = nil
        guard let upstream else { return }
        let status = String(decoding: head.prefix(64), as: UTF8.self).split(separator: " ").dropFirst().first.flatMap { Int($0.prefix(3)) } ?? 0
        if status == 407 && relay.vpn == nil { relay.fault("Proxy từ chối xác thực (407). Kiểm tra tài khoản, mật khẩu hoặc danh sách IP được phép."); return }
        if isTunnel && !(200..<300).contains(status) { reject("502 Upstream CONNECT Failed"); return }
        guard relay.open || isProbe else { finish(); return }
        if isTunnel { establishedTunnel = true }
        let response = isTunnel ? Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8) : Relay.closingResponseHeader(head)
        client.send(content: response + extra, completion: .contentProcessed { [weak self] error in
            guard let self, !ended else { return }
            guard error == nil else { finish(); return }
            if isTunnel { forwardInitial() }
            pump(from: upstream, to: client, fromProxy: true)
        })
    }
    private func forwardInitial() {
        guard let upstream else { return }
        if initial.isEmpty { pump(from: client, to: upstream, fromProxy: false); return }
        upstream.send(content: initial, completion: .contentProcessed { [weak self] error in
            guard let self, !ended else { return }
            if error != nil { upstreamFailed("Mất kết nối khi gửi đến proxy."); return }
            noteHTTPProgress()
            pump(from: client, to: upstream, fromProxy: false)
        })
        initial.removeAll()
    }
    private func pump(from source: NWConnection, to destination: NWConnection, fromProxy: Bool) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, eof, error in
            guard let self, !ended else { return }
            if error != nil {
                if fromProxy { upstreamFailed("Kết nối đến proxy bị gián đoạn. Hãy kiểm tra lại IP.") }
                else { finish() }
                return
            }
            func next() {
                guard !self.ended else { return }
                if eof {
                    self.finish()
                } else { self.pump(from: source, to: destination, fromProxy: fromProxy) }
            }
            guard let data, !data.isEmpty else { next(); return }
            if fromProxy && isProbe && !recordedProbe { relay.recordProbe(); recordedProbe = true }
            destination.send(content: data, completion: .contentProcessed { [weak self] error in
                guard let self, !ended else { return }
                if error != nil {
                    if !fromProxy { upstreamFailed("Proxy đã ngắt khi đang gửi dữ liệu.") } else { finish() }
                } else {
                    if !fromProxy { noteHTTPProgress() }
                    next()
                }
            })
        }
    }
    private func upstreamFailed(_ message: String) {
        // After connecting to the local SOCKS listener or establishing a tunnel, an individual origin closing/resetting
        // must not tear down sibling tabs. Schedule a background recheck on the next connection instead.
        if reachedVPNGateway, relay.vpn?.readyPort != nil {
            finish()
        } else if establishedTunnel {
            relay.markNeedsRecheck()
            finish()
        } else {
            relay.fault(message)
        }
    }
    func finish() {
        guard !ended else { return }
        ended = true
        timeout?.cancel()
        client.cancel()
        upstream?.cancel()
        relay.remove(id)
    }
}
