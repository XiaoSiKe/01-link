import Foundation

final class MockWiFi {
    let blank = PAC(enabled: nil, address: nil)
    var state = NetworkState(service: "wifi", pac: PAC(enabled: nil, address: nil), protected: false)
    var refuse = false
    var interrupt = false
    var writes = 0
    func write(_ expected: NetworkState, _ pac: PAC) throws {
        guard expected == state, !refuse else { throw Notice("cancelled") }
        writes += 1
        state = NetworkState(service: "wifi", pac: pac, protected: false)
        if interrupt {
            interrupt = false
            throw Notice("commit succeeded, apply failed")
        }
    }
}

@main
struct MacTests {
    static func main() async throws { try await run() }

    nonisolated static func run() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = Store(root: root)
        let wifi = MockWiFi()
        let repair = Repair(store: store, read: { wifi.state }, write: wifi.write)
        let initial = wifi.state
        let pac = try PAC.make(port: 7897)
        precondition(pac.port == 7897)
        precondition((try? PAC.make(port: 65536)) == nil)
        precondition(PAC.isProtected(["ProxyAutoConfigURLString": "https://example.org/other.pac"]))
        precondition(PAC.isProtected(["HTTPSEnable": 1]))
        precondition(PAC.isProtected(["ProxyAutoDiscoveryEnable": 1]))
        precondition(PAC.isProtected(["ProxyAutoConfigJavaScript": "custom"]))
        let keep = ["FTPPassive": 1]
        let updated = pac.applying(to: keep)
        precondition((wifi.blank.applying(to: updated) as? [String: Int]) == keep)
        let protected = NetworkState(service: "wifi", pac: wifi.blank, protected: true)
        precondition((try? Backup.plan(protected, port: 1234, existing: nil)) == nil)
        try await repair.apply(to: initial, port: 7897) { true }
        precondition(wifi.state.pac == pac && store.exists)
        try await repair.apply(to: wifi.state, port: 7123) { true }
        let next = wifi.state
        precondition(next.pac.port == 7123)
        wifi.state = NetworkState(service: "another", pac: next.pac, protected: false)
        precondition((try? repair.undo()) == nil && store.exists)
        wifi.state = NetworkState(service: "wifi", pac: PAC(enabled: 1, address: "other"), protected: false)
        precondition((try? repair.undo()) == nil && store.exists)
        wifi.state = next
        try repair.undo()
        precondition(wifi.state == initial && !store.exists)
        do {
            try await repair.apply(to: initial, port: 7897) { false }
            fatalError("expected rollback")
        } catch { precondition(wifi.state == initial && !store.exists) }
        wifi.refuse = true
        do {
            try await repair.apply(to: initial, port: 7897) { true }
            fatalError("expected cancel")
        } catch { precondition(wifi.state == initial && !store.exists) }
        wifi.refuse = false
        wifi.interrupt = true
        do {
            try await repair.apply(to: initial, port: 7897) { true }
            fatalError("expected interrupted commit")
        } catch { precondition(wifi.state == initial && !store.exists) }
        precondition(Check.isPublicV6("2606:4700::1"))
        for invalid in ["::1", "fc00::1", "2001:2::4", "2001:db8::2", "bad", "ff02::1", "::ffff:127.0.0.1"] {
            precondition(!Check.isPublicV6(invalid))
        }
        var voice = Voice.Summary()
        for time in ["01", "20"] {
            let message = "2026-01-01T14:\(time):00.123Z info [electron-message-handler] [Composer] dictation failed ERR_CONNECTION_CLOSED"
            voice.add(message[...], from: "2026-01-01T14:10:00", to: "2026-01-01T14:25:00")
        }
        precondition(voice.closed == 1 && voice.failures == 1)
        let prefix = "2026-01-01T14:12:00Z info [electron-message-handler] "
        for detail in ["dictation.startup stage=recording_started", "dictation.startup stage=first_audio",
                       "dictation.startup stage=stop_requested", "dictation.startup stage=recording_started_extra",
                       "sa_server_request_failed routePattern=/pages/workspace-recents ERR_CONNECTION_CLOSED PRIVATE",
                       "sa_server_request_failed routePattern=/analytics/workspace_user ERR_CONNECTION_CLOSED"] {
            voice.add((prefix + detail)[...], from: "2026-01-01T14:10:00", to: "2026-01-01T14:25:00")
        }
        precondition(voice.starts == 1 && voice.stops == 1 && voice.audio == 1)
        precondition(voice.workspace == 1 && voice.workspaceClosed == 1 && !voice.text.contains("PRIVATE"))
        var attempts = Voice.Summary()
        for detail in ["A stage=first_audio", "A stage=recording_started", "A stage=stop_requested",
                       "B stage=completed"] {
            attempts.add((prefix + "dictation.startup attemptId=" + detail)[...],
                         from: "2026-01-01T14:10:00", to: "2026-01-01T14:25:00")
        }
        precondition(attempts.complete == 0)
        attempts.add((prefix + "dictation.startup attemptId=A stage=completed")[...],
                     from: "2026-01-01T14:10:00", to: "2026-01-01T14:25:00")
        precondition(attempts.complete == 1)
        let good = Check.Result(port: 7897, campus: true, web: true, realtime: true,
                                domain: true, ipv6: false, state: initial, effective: wifi.blank, occupied: false)
        precondition(good.canRepair && !good.configured)
        let occupied = Check.Result(port: 7897, campus: true, web: true, realtime: true,
                                    domain: true, ipv6: false, state: protected, effective: pac, occupied: true)
        precondition(!occupied.canRepair && !occupied.configured)
        let off = Check.Result(port: 7897, campus: true, web: false, realtime: false,
                               domain: false, ipv6: false, state: initial, effective: wifi.blank, occupied: false)
        precondition(!off.canRepair)
        print("Offline checks passed · PAC / repair / cancellation / recovery / conflict / voice")
        if CommandLine.arguments.contains("--live") {
            let result = try await Check.run()
            print(result.title, result.detail)
            print("campus", result.campus, "web", result.web, "realtime", result.realtime,
                  "domain", result.domain == true, "ipv6", result.ipv6 == true)
            print("read Wi-Fi", result.state != nil, "protected", result.occupied,
                  "ours", result.configured, "can repair", result.canRepair)
            print("macOS HTTP", await Check.systemRequest())
            print(Voice.inspect())
        }
    }
}
