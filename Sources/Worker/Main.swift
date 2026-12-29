import Foundation
import Darwin
import Core
import Bridge

@main enum WorkerMain {
    @MainActor static func main() {
        signal(SIGPIPE, SIG_IGN)
        umask(0o077)
        do {
            try Paths.privateDirectory(Paths.runtime)
            let lock = Darwin.open(Paths.runtime.appendingPathComponent("worker.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
            guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { return }
            _ = unlink(Paths.socket)
            let controller = Coordinator(storage: try Storage())
            let socket = cbh_listen(Paths.socket)
            guard socket >= 0 else { throw Problem("Không tạo được cổng điều khiển nội bộ.") }
            controller.onShutdown = {
                Darwin.close(socket)
                _ = unlink(Paths.socket)
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { exit(0) }
            }
            DispatchQueue.global(qos: .userInitiated).async {
                while true {
                    let fd = cbh_accept(socket)
                    if fd < 0 { if errno == EINTR { continue }; break }
                    DispatchQueue.global(qos: .userInitiated).async {
                        do {
                            let request = try LocalIPC.receive(Request.self, fd: fd)
                            Task { @MainActor in
                                let reply = await controller.handle(request)
                                DispatchQueue.global().async {
                                    do { try LocalIPC.sendReply(reply, fd: fd, paged: request.supportsPages == true) }
                                    catch { try? LocalIPC.send(Reply(error: error.localizedDescription), fd: fd) }
                                    Darwin.close(fd)
                                }
                            }
                        } catch { Darwin.close(fd) }
                    }
                }
            }
            RunLoop.main.run()
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }
}
