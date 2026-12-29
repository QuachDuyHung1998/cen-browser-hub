import Foundation
import Network
import Core

/// Loopback-only authenticated REST & CDP Automation API (`127.0.0.1`).
@MainActor final class AutomationServer {
    private unowned let coordinator: Coordinator
    private var listener: NWListener?
    private(set) var config = AutomationConfig()
    private(set) var listeningPort: Int?
    private(set) var lastError: String?

    init(coordinator: Coordinator) {
        self.coordinator = coordinator
    }

    var status: AutomationStatus {
        AutomationStatus(config: config, listeningPort: listeningPort, lastError: lastError)
    }

    func apply(_ next: AutomationConfig) async {
        stop()
        config = next
        lastError = nil
        guard next.enabled else { return }
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: next.port)), nwPort.rawValue >= 1024 else {
            lastError = "Cổng Local API không hợp lệ."
            return
        }
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: nwPort)
            let srv = try NWListener(using: params)
            listener = srv
            srv.newConnectionHandler = { [weak self] conn in
                Task { @MainActor in self?.accept(conn) }
            }
            let assigned: Int? = await withCheckedContinuation { cont in
                var resumed = false
                srv.stateUpdateHandler = { [weak self, weak srv] state in
                    Task { @MainActor in
                        guard let self else {
                            if !resumed { resumed = true; cont.resume(returning: nil) }
                            return
                        }
                        switch state {
                        case .ready:
                            let actual = Int(srv?.port?.rawValue ?? nwPort.rawValue)
                            self.listeningPort = actual
                            self.lastError = nil
                            if !resumed { resumed = true; cont.resume(returning: actual) }
                        case .failed(let err):
                            self.listeningPort = nil
                            self.lastError = "Không mở được cổng \(next.port): \(err.localizedDescription)"
                            if !resumed { resumed = true; cont.resume(returning: nil) }
                        case .cancelled:
                            self.listeningPort = nil
                            if !resumed { resumed = true; cont.resume(returning: nil) }
                        default: break
                        }
                    }
                }
                srv.start(queue: .main)
            }
            listeningPort = assigned
        } catch {
            lastError = "Không khởi tạo được Local API: \(error.localizedDescription)"
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        listeningPort = nil
    }

    private func accept(_ conn: NWConnection) {
        conn.start(queue: .main)
        readHTTP(conn, buffer: Data(), expectedBody: nil, headerEnd: nil)
    }

    private func readHTTP(_ conn: NWConnection, buffer: Data, expectedBody: Int?, headerEnd: Int?) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] chunk, _, eof, error in
            Task { @MainActor in
                guard let self else { conn.cancel(); return }
                if error != nil { conn.cancel(); return }
                var acc = buffer
                if let chunk { acc.append(chunk) }
                let maxPayload = 8 * 1024 * 1024
                if acc.count > maxPayload {
                    self.respond(conn, status: 413, json: ["error": "Payload vượt quá 8 MiB."])
                    return
                }
                var hEnd = headerEnd
                var bodyLen = expectedBody
                if hEnd == nil, let range = acc.range(of: Data("\r\n\r\n".utf8)) {
                    hEnd = range.upperBound
                    let headText = String(decoding: acc[..<range.lowerBound], as: UTF8.self)
                    var cl = 0
                    for line in headText.components(separatedBy: "\r\n").dropFirst() {
                        if let sep = line.firstIndex(of: ":"),
                           line[..<sep].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                            cl = Int(line[line.index(after: sep)...].trimmingCharacters(in: .whitespaces)) ?? 0
                        }
                    }
                    bodyLen = max(0, cl)
                }
                if let hEnd, let bodyLen, acc.count >= hEnd + bodyLen {
                    let headData = acc[..<(hEnd - 4)]
                    let bodyData = acc[hEnd..<(hEnd + bodyLen)]
                    await self.dispatch(conn, head: String(decoding: headData, as: UTF8.self), body: Data(bodyData))
                } else if eof {
                    conn.cancel()
                } else {
                    self.readHTTP(conn, buffer: acc, expectedBody: bodyLen, headerEnd: hEnd)
                }
            }
        }
    }

    private func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let lhs = Array(a.utf8), rhs = Array(b.utf8)
        guard lhs.count == rhs.count, !lhs.isEmpty else { return false }
        var diff: UInt8 = 0
        for i in lhs.indices { diff |= lhs[i] ^ rhs[i] }
        return diff == 0
    }

    private func dispatch(_ conn: NWConnection, head: String, body: Data) async {
        let lines = head.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        guard parts.count >= 2 else {
            respond(conn, status: 400, json: ["error": "Yêu cầu HTTP không hợp lệ."])
            return
        }
        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        let pathOnly = rawTarget.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? rawTarget

        var headers = [String: String]()
        for line in lines.dropFirst() {
            if let sep = line.firstIndex(of: ":") {
                let k = line[..<sep].trimmingCharacters(in: .whitespaces).lowercased()
                let v = line[line.index(after: sep)...].trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
        }

        // Prevent cross-origin browser requests (CSRF / DNS rebinding) from untrusted web origins.
        if headers["origin"] != nil {
            respond(conn, status: 403, json: ["error": "Local Automation API không cho phép truy cập trực tiếp từ CORS trình duyệt."])
            return
        }

        let bearer = headers["authorization"]?.hasPrefix("Bearer ") == true
            ? String(headers["authorization"]!.dropFirst("Bearer ".count)).trimmingCharacters(in: .whitespaces)
            : (headers["x-cen-token"] ?? "")
        guard constantTimeEquals(bearer, config.token) else {
            respond(conn, status: 401, json: ["error": "Thiếu hoặc sai mã xác thực API Token."])
            return
        }

        let segments = pathOnly.split(separator: "/").map(String.init)
        // Routes under /api/v1/...
        guard segments.count >= 3, segments[0] == "api", segments[1] == "v1" else {
            respond(conn, status: 404, json: ["error": "Không tìm thấy đường dẫn API."])
            return
        }

        if segments.count == 3 && segments[2] == "status" && method == "GET" {
            let rows = coordinator.rows()
            let anti = ChromeLaunch.detectAntidetect()
            respond(conn, status: 200, json: [
                "ok": true,
                "version": currentWorkerVersion,
                "totalProfiles": rows.count,
                "runningProfiles": rows.filter { $0.phase == .ready }.count,
                "antidetectAvailable": anti != nil,
                "antidetectEngine": anti?.displayName ?? "Google Chrome"
            ])
            return
        }

        if segments.count == 3 && segments[2] == "profiles" && method == "GET" {
            let items: [[String: Any]] = coordinator.rows().map { r in
                [
                    "id": r.id.uuidString,
                    "name": r.profile.name,
                    "email": r.profile.email,
                    "group": r.profile.group,
                    "tags": r.profile.tagList,
                    "phase": r.phase.rawValue,
                    "scheme": r.profile.proxy.scheme.rawValue,
                    "ipMode": r.profile.ipMode.rawValue,
                    "pinnedIP": r.displayedPin,
                    "measuredIP": r.latestMeasurement,
                    "countryCode": r.profile.geo.countryCode,
                    "timezone": r.profile.geo.timezone,
                    "engine": r.activeEngine
                ]
            }
            respond(conn, status: 200, json: ["ok": true, "profiles": items])
            return
        }

        if segments.count >= 4 && segments[2] == "profiles", let id = UUID(uuidString: segments[3]) {
            let sub = segments.count >= 5 ? segments[4] : ""
            switch (method, sub) {
            case ("POST", "open"):
                let reply = await coordinator.handle(Request(.open, id: id))
                if let err = reply.error { respond(conn, status: 400, json: ["ok": false, "error": err]); return }
                let row = coordinator.rows().first { $0.id == id }
                let targets = (try? await coordinator.activeTargets(for: id)) ?? []
                respond(conn, status: 200, json: [
                    "ok": true,
                    "phase": row?.phase.rawValue ?? "unknown",
                    "ip": row?.latestMeasurement ?? "",
                    "targets": targets
                ])
            case ("POST", "close"):
                let reply = await coordinator.handle(Request(.close, id: id))
                if let err = reply.error { respond(conn, status: 400, json: ["ok": false, "error": err]); return }
                respond(conn, status: 200, json: ["ok": true, "phase": "stopped"])
            case ("POST", "check"):
                let reply = await coordinator.handle(Request(.check, id: id))
                if let err = reply.error { respond(conn, status: 400, json: ["ok": false, "error": err]); return }
                let row = coordinator.rows().first { $0.id == id }
                respond(conn, status: 200, json: [
                    "ok": true,
                    "phase": row?.phase.rawValue ?? "stopped",
                    "measuredIP": row?.latestMeasurement ?? ""
                ])
            case ("GET", "cookies"):
                var req = Request(.exportCookies, id: id)
                req.cookieFormat = .json
                let reply = await coordinator.handle(req)
                if let err = reply.error { respond(conn, status: 400, json: ["ok": false, "error": err]); return }
                let parsed = (try? JSONSerialization.jsonObject(with: Data((reply.cookieText ?? "[]").utf8))) ?? []
                respond(conn, status: 200, json: ["ok": true, "count": reply.cookieCount ?? 0, "cookies": parsed])
            case ("POST", "cookies"):
                let raw = String(decoding: body, as: UTF8.self)
                var req = Request(.importCookies, id: id)
                req.cookieText = raw
                let reply = await coordinator.handle(req)
                if let err = reply.error { respond(conn, status: 400, json: ["ok": false, "error": err]); return }
                respond(conn, status: 200, json: ["ok": true, "imported": reply.cookieCount ?? 0])
            case ("POST", "cdp"):
                guard let payload = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
                      let cdpMethod = payload["method"] as? String, !cdpMethod.isEmpty else {
                    respond(conn, status: 400, json: ["ok": false, "error": "Cần JSON {\"method\": \"...\", \"params\": {...}}."])
                    return
                }
                let params = payload["params"] as? [String: Any] ?? [:]
                let session = payload["sessionId"] as? String
                do {
                    let result = try await coordinator.executeCDP(for: id, method: cdpMethod, params: params, session: session)
                    respond(conn, status: 200, json: ["ok": true, "result": result])
                } catch {
                    respond(conn, status: 400, json: ["ok": false, "error": error.localizedDescription])
                }
            default:
                respond(conn, status: 404, json: ["error": "Thao tác profile không tồn tại."])
            }
            return
        }

        respond(conn, status: 404, json: ["error": "Endpoint không hỗ trợ."])
    }

    private func respond(_ conn: NWConnection, status: Int, json: [String: Any]) {
        let title: String
        switch status {
        case 200: title = "OK"
        case 400: title = "Bad Request"
        case 401: title = "Unauthorized"
        case 403: title = "Forbidden"
        case 404: title = "Not Found"
        case 413: title = "Payload Too Large"
        default: title = "Error"
        }
        let body = (try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])) ?? Data("{}".utf8)
        let head = "HTTP/1.1 \(status) \(title)\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        conn.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in conn.cancel() })
    }
}
