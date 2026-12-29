import Foundation
import Network
import Core

/// RFC 1928 & RFC 1929 SOCKS5 client for both private OvpnLane tunnels and remote SOCKS5 proxies.
enum SOCKSTunnel {
    struct AuthenticationError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func connect(_ connection: NWConnection, to host: String, port: Int,
                        username: String = "", password: String? = nil, label: String = "OpenVPN") async throws {
        if username.isEmpty {
            try await send(Data([5, 1, 0]), on: connection)
            let greeting = try await read(2, on: connection, label: label)
            guard greeting == Data([5, 0]) else {
                if label != "OpenVPN" && (greeting == Data([5, 2]) || greeting == Data([5, 0xFF])) {
                    throw AuthenticationError(message: "\(label) yêu cầu tài khoản và mật khẩu xác thực.")
                }
                throw Problem("\(label) từ chối kết nối nội bộ.")
            }
        } else {
            let userBytes = Data(username.utf8)
            let passBytes = Data((password ?? "").utf8)
            guard let uLen = UInt8(exactly: userBytes.count), uLen > 0,
                  let pLen = UInt8(exactly: passBytes.count) else {
                throw Problem("Tài khoản hoặc mật khẩu \(label) vượt quá giới hạn 255 byte của giao thức SOCKS5.")
            }
            try await send(Data([5, 2, 0, 2]), on: connection)
            let greeting = try await read(2, on: connection, label: label)
            guard greeting[0] == 5, greeting[1] == 0 || greeting[1] == 2 else {
                throw AuthenticationError(message: "\(label) không hỗ trợ phương thức xác thực tài khoản/mật khẩu.")
            }
            if greeting[1] == 2 {
                var authPacket = Data([1, uLen])
                authPacket.append(userBytes)
                authPacket.append(pLen)
                authPacket.append(passBytes)
                try await send(authPacket, on: connection)
                let authReply = try await read(2, on: connection, label: label)
                guard authReply[1] == 0 else {
                    throw AuthenticationError(message: "\(label) từ chối xác thực. Kiểm tra tài khoản, mật khẩu hoặc danh sách IP được phép.")
                }
            }
        }

        var request = Data([5, 1, 0])
        let name = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if let ip = IPv4Address(name) {
            request.append(1)
            request.append(ip.rawValue)
        } else if let ip = IPv6Address(name) {
            request.append(4)
            request.append(ip.rawValue)
        } else {
            let domain = Data(name.utf8)
            guard !domain.isEmpty, let count = UInt8(exactly: domain.count) else { throw Problem("Tên miền đích không hợp lệ.") }
            request.append(contentsOf: [3, count])
            request.append(domain)
        }
        request.append(contentsOf: [UInt8(port >> 8), UInt8(port & 255)])
        try await send(request, on: connection)
        let reply = try await read(4, on: connection, label: label)
        guard reply[0] == 5, reply[2] == 0 else { throw Problem("Phản hồi SOCKS của \(label) không hợp lệ.") }
        switch reply[1] {
        case 0: break
        case 2: throw AuthenticationError(message: "\(label) chặn quyền truy cập tới đích (SOCKS 2).")
        case 3:
            if label == "OpenVPN" {
                throw Problem("Đường hầm OpenVPN chưa sẵn sàng hoặc không có đường mạng tới đích (SOCKS 3).")
            }
            throw Problem("\(label) không có đường mạng tới đích (SOCKS 3).")
        case 4:
            if label == "OpenVPN" {
                throw Problem("OpenVPN không tìm thấy hoặc không tới được máy đích (SOCKS 4). Kiểm tra DNS trong Sửa profile → Proxy → OpenVPN.")
            }
            throw Problem("\(label) không phân giải được tên miền hoặc không tới được máy đích (SOCKS 4).")
        case 5: throw Problem("Máy đích từ chối kết nối qua \(label) (SOCKS 5).")
        default: throw Problem("\(label) không kết nối được đến máy đích (SOCKS \(reply[1])).")
        }
        let addressLength: Int
        switch reply[3] {
        case 1: addressLength = 4
        case 4: addressLength = 16
        case 3: addressLength = Int(try await read(1, on: connection, label: label)[0])
        default: throw Problem("Địa chỉ trả về từ \(label) không hợp lệ.")
        }
        _ = try await read(addressLength + 2, on: connection, label: label)
    }

    private static func send(_ data: Data, on connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            })
        }
    }

    private static func read(_ count: Int, on connection: NWConnection, label: String) async throws -> Data {
        try await withCheckedThrowingContinuation { done in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let error { done.resume(throwing: error) }
                else if let data, data.count == count { done.resume(returning: data) }
                else { done.resume(throwing: Problem("Kết nối \(label) đã đóng.")) }
            }
        }
    }
}
