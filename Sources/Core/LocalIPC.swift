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
    public static func receive<T: Decodable>(_ type: T.Type, fd: Int32) throws -> T {
        var size: UInt32 = 0
        guard cbh_read_all(fd, &size, 4) == 0 else { throw Problem("Mất kết nối với tiến trình nền.") }
        let count = Int(UInt32(bigEndian: size))
        guard count > 0, count <= 8 * 1024 * 1024 else { throw Problem("Dữ liệu IPC không hợp lệ.") }
        var data = Data(count: count)
        guard data.withUnsafeMutableBytes({ cbh_read_all(fd, $0.baseAddress, count) }) == 0 else { throw Problem("Dữ liệu IPC chưa đầy đủ.") }
        return try JSONDecoder().decode(T.self, from: data)
    }
    public static func send<T: Encodable>(_ value: T, fd: Int32) throws {
        let data = try JSONEncoder().encode(value)
        guard data.count <= 8 * 1024 * 1024 else { throw Problem("Dữ liệu vượt giới hạn.") }
        var size = UInt32(data.count).bigEndian
        guard cbh_write_all(fd, &size, 4) == 0,
              data.withUnsafeBytes({ cbh_write_all(fd, $0.baseAddress, data.count) }) == 0 else { throw Problem("Không gửi được dữ liệu IPC.") }
    }
    public static func call(_ request: Request, socketPath: String = Paths.socket) throws -> Reply {
        let fd = cbh_connect(socketPath)
        guard fd >= 0 else { throw Problem("Chưa kết nối được với tiến trình nền.") }
        defer { Darwin.close(fd) }
        let measuresIP = [Action.open, .check, .retry, .pin].contains(request.action)
        var timeout = timeval(tv_sec: measuresIP ? 240 : 75, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
        try send(request, fd: fd)
        return try receive(Reply.self, fd: fd)
    }
}
