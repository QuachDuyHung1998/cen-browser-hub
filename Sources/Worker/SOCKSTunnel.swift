import Foundation
import Network
import Core

/// RFC 1928 CONNECT to the private OvpnLane listener. Send hostnames through the VPN for resolution.
enum SOCKSTunnel {
    static func connect(_ connection: NWConnection, to host: String, port: Int) async throws {
        try await send(Data([5, 1, 0]), on: connection)
        guard try await read(2, on: connection) == Data([5, 0]) else { throw Problem("OpenVPN từ chối kết nối nội bộ.") }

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
        let reply = try await read(4, on: connection)
        guard reply[0] == 5, reply[2] == 0 else { throw Problem("Phản hồi SOCKS của OpenVPN không hợp lệ.") }
        switch reply[1] {
        case 0: break
        case 3: throw Problem("Đường hầm OpenVPN chưa sẵn sàng hoặc không có đường mạng tới đích (SOCKS 3).")
        case 4: throw Problem("OpenVPN không tìm thấy hoặc không tới được máy đích (SOCKS 4). Kiểm tra DNS trong Sửa profile → Proxy → OpenVPN.")
        case 5: throw Problem("Máy đích từ chối kết nối qua OpenVPN (SOCKS 5).")
        default: throw Problem("OpenVPN không kết nối được đến máy đích (SOCKS \(reply[1])).")
        }
        let addressLength: Int
        switch reply[3] {
        case 1: addressLength = 4
        case 4: addressLength = 16
        case 3: addressLength = Int(try await read(1, on: connection)[0])
        default: throw Problem("Địa chỉ trả về từ OpenVPN không hợp lệ.")
        }
        _ = try await read(addressLength + 2, on: connection)
    }

    private static func send(_ data: Data, on connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            })
        }
    }

    private static func read(_ count: Int, on connection: NWConnection) async throws -> Data {
        try await withCheckedThrowingContinuation { done in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let error { done.resume(throwing: error) }
                else if let data, data.count == count { done.resume(returning: data) }
                else { done.resume(throwing: Problem("Kết nối OpenVPN nội bộ đã đóng.")) }
            }
        }
    }
}
