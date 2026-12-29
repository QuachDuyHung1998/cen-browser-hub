import SwiftUI
import Core

@main enum DashboardChecks {
    @MainActor final class LocalServer {
        var calls = [Action]()
        var active = 0, maximum = 0
        let worker = UUID()
        var delay = false
        var profile = Profile()
        init() {
            profile.name = "Studio 01"
            profile.email = "studio@example.com"
            profile.proxy.host = "proxy.example"
            profile.group = "Studio"
        }
        func respond(_ request: Request, _ path: String) async throws -> Reply {
            calls.append(request.action)
            let sequence = UInt64(calls.count)
            var phase = Phase.stopped
            if request.action == .check {
                active += 1
                maximum = max(maximum, active)
                try await Task.sleep(nanoseconds: delay ? 250_000_000 : 30_000_000)
                active -= 1
                phase = .awaitingPin
            }
            var reply = Reply([Row(profile, phase, "", false, "", "")])
            reply.workerID = worker
            reply.sequence = sequence
            return reply
        }
    }

    @MainActor static func main() async throws {
        let server = LocalServer()
        let model = Dashboard(transport: { try await server.respond($0, $1) })
        server.delay = true
        let p = server.profile
        try await model.save(p, password: nil, openAfter: true, isNew: true)
        for _ in 0..<50 where !server.calls.contains(.check) { try await Task.sleep(nanoseconds: 10_000_000) }
        precondition(model.working.contains(p.id))
        model.run(.close, id: p.id)
        try await Task.sleep(nanoseconds: 400_000_000)
        precondition(server.calls == [.list, .save, .check, .close])
        precondition(model.rows.first?.phase == .stopped && model.working.isEmpty)
        server.delay = false
        let group = (1...7).map { _ in Row(Profile(), .stopped, "", false, "", "") }
        model.batch(.check, rows: group)
        for _ in 0..<100 where model.batchProgress != nil { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(server.maximum <= 3 && server.calls.filter { $0 == .check }.count == 8)
        let preview = ImportPlan(profiles: [p], existing: model.rows)
        precondition(preview.changes.contains("1 ID"))
        print("PASS desktop save/check, cancel, stale replies, batch concurrency and import preview")
    }
}
