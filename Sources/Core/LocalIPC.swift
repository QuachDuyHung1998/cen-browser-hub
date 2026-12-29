import Foundation
import Darwin
import Bridge

public enum Paths {
    public static func productDirectory(in parent: URL) -> URL {
        let current = parent.appendingPathComponent("CenBrowserHub", isDirectory: true)
        let previous = parent.appendingPathComponent("CenProxy", isDirectory: true)
        let fm = FileManager.default
        // Keep existing Chrome data and worker locks at their original absolute paths.
        if !fm.fileExists(atPath: current.path), fm.fileExists(atPath: previous.path) {
            return previous
        }
        return current
    }

    public static let root = productDirectory(in: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])
    public static let legacySocket = "/private/tmp/cenproxy-\(getuid())/control.sock"
    public static let runtime: URL = {
        let preferred = root.appendingPathComponent("Run", isDirectory: true)
        if preferred.appendingPathComponent("control.sock").path.utf8.count < 100 {
            return preferred
        }
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        if confstr(_CS_DARWIN_USER_CACHE_DIR, &buf, buf.count) > 0 {
            let cache = URL(fileURLWithPath: String(cString: buf), isDirectory: true).appendingPathComponent("vn.\(root.lastPathComponent.lowercased())", isDirectory: true)
            if cache.appendingPathComponent("control.sock").path.utf8.count < 100 {
                return cache
            }
        }
        return URL(fileURLWithPath: "/private/tmp/\(root.lastPathComponent.lowercased())-\(getuid())", isDirectory: true)
    }()
    public static let socket = runtime.appendingPathComponent("control.sock").path

    public static func privateDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var st = stat()
        guard lstat(url.path, &st) == 0, st.st_uid == getuid(), st.st_mode & S_IFMT == S_IFDIR,
              st.st_mode & 0o077 == 0 else { throw Problem("Quyền thư mục không an toàn: \(url.path)") }
    }
}

public enum LocalIPC {
    public static let frameSize = 8 * 1024 * 1024
    public static let maxMessage = 128 * 1024 * 1024
    private static let continuation: UInt32 = 0x8000_0000

    public static func receive<T: Decodable>(_ type: T.Type, fd: Int32) throws -> T {
        var data = Data()
        while true {
            var size: UInt32 = 0
            guard cbh_read_all(fd, &size, 4) == 0 else { throw Problem("Mất kết nối với tiến trình nền.") }
            let header = UInt32(bigEndian: size)
            let count = Int(header & ~continuation)
            guard count > 0, count <= frameSize, data.count + count <= maxMessage,
                  header & continuation == 0 || count == frameSize else { throw Problem("Dữ liệu IPC không hợp lệ.") }
            let offset = data.count
            data.count += count
            guard data.withUnsafeMutableBytes({ cbh_read_all(fd, $0.baseAddress?.advanced(by: offset), count) }) == 0
            else { throw Problem("Dữ liệu IPC chưa đầy đủ.") }
            if header & continuation == 0 { break }
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
    public static func send<T: Encodable>(_ value: T, fd: Int32) throws {
        try sendData(JSONEncoder().encode(value), fd: fd)
    }
    private static func sendData(_ data: Data, fd: Int32) throws {
        guard data.count <= maxMessage else { throw Problem("Dữ liệu vượt 128 MiB. Hãy chia nhỏ tệp nhập.") }
        for offset in stride(from: 0, to: data.count, by: frameSize) {
            let count = min(frameSize, data.count - offset)
            var size = (UInt32(count) | (offset + count < data.count ? continuation : 0)).bigEndian
            guard cbh_write_all(fd, &size, 4) == 0,
                  data.withUnsafeBytes({ cbh_write_all(fd, $0.baseAddress?.advanced(by: offset), count) }) == 0
            else { throw Problem("Không gửi được dữ liệu IPC.") }
        }
    }
    // All pages belong to one immutable snapshot, even if another client edits a profile.
    public static func sendReply(_ reply: Reply, fd: Int32, paged: Bool) throws {
        guard paged, reply.rows.count > 1 else { return try send(reply, fd: fd) }
        var offset = 0
        while offset < reply.rows.count {
            var page = offset == 0 ? reply : Reply()
            var end = min(offset + 128, reply.rows.count)
            while true {
                page.rows = Array(reply.rows[offset..<end])
                page.moreRows = end < reply.rows.count
                let bytes = try JSONEncoder().encode(page)
                if bytes.count <= frameSize || end == offset + 1 {
                    try sendData(bytes, fd: fd)
                    break
                }
                end = offset + (end - offset) / 2
            }
            offset = end
        }
    }
    public static func receiveReply(fd: Int32) throws -> Reply {
        var reply = try receive(Reply.self, fd: fd)
        while reply.moreRows == true {
            let page = try receive(Reply.self, fd: fd)
            guard !page.rows.isEmpty else { throw Problem("Trang dữ liệu trống.") }
            reply.rows.append(contentsOf: page.rows)
            reply.moreRows = page.moreRows
        }
        return reply
    }
    public static func call(_ request: Request, socketPath: String = Paths.socket) throws -> Reply {
        let fd = cbh_connect(socketPath)
        guard fd >= 0 else { throw Problem("Chưa kết nối được với tiến trình nền.") }
        defer { Darwin.close(fd) }
        let measuresIP = [Action.open, .check, .retry, .pin, .restart].contains(request.action)
        var timeout = timeval(tv_sec: measuresIP ? 240 : 75, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
        try send(request, fd: fd)
        return try receiveReply(fd: fd)
    }
}
