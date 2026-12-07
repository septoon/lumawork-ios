import Foundation

@main
struct NetworkConnectivityTests {
    static func main() {
        let wifi = EngineerNetworkProbeContext(kind: .wifi, connection: UUID(), interface: "wifi", wifiRevision: UUID())
        let ethernet = EngineerNetworkProbeContext(kind: .ethernet, connection: UUID(), interface: "wired", wifiRevision: nil)
        let replacement = EngineerNetworkProbeContext(
            kind: .wifi, connection: wifi.connection, interface: wifi.interface, wifiRevision: UUID()
        )

        var history = EngineerNetworkHistory()
        history.updateContext(wifi)
        history.record(.success(12), for: wifi, at: 100)
        history.record(.failed, for: wifi, at: 105)
        history.record(.success(16), for: wifi, at: 110)
        history.record(.unverified, for: wifi, at: 115)
        history.record(.success(18), for: wifi, at: 120)
        let samples = history.visible(for: wifi, at: 121)
        precondition(samples.compactMap(\.milliseconds) == [12, 16, 18], "Failed checks must have no chart value")
        precondition(samples.filter { $0.milliseconds != nil }.map(\.segment) == [0, 1, 2], "Failures must break the line")
        precondition(history.visible(for: wifi, at: 160).first?.id == 105, "The window must exclude 60-second-old samples")
        precondition(history.visible(for: wifi, at: 180).isEmpty)
        precondition(history.visible(for: ethernet, at: 121).isEmpty)

        history.beginAttempt(at: 120)
        history.updateContext(ethernet)
        history.record(.success(12), for: wifi, at: 122)
        precondition(history.visible(for: ethernet, at: 122).isEmpty, "A late response must not cross tiles")
        precondition(history.waitBeforeAttempt(at: 122) == 3, "Switching must preserve the request interval")
        history.updateContext(replacement)
        history.record(.success(12), for: wifi, at: 123)
        precondition(history.visible(for: replacement, at: 123).isEmpty, "A Wi-Fi change must isolate previous results")
        history.updateContext(nil)
        history.record(.success(12), for: replacement, at: 124)
        precondition(history.visible(for: replacement, at: 124).isEmpty)

        var budget = EngineerNetworkHistory()
        for attempt in 0..<8 {
            let time = Double(attempt * 5)
            precondition(budget.waitBeforeAttempt(at: time) == 0)
            budget.beginAttempt(at: time)
        }
        precondition(budget.waitBeforeAttempt(at: 40) == 20)
        precondition(budget.waitBeforeAttempt(at: 60) == 0)
        budget.deferAttempts(at: 60)
        precondition(budget.waitBeforeAttempt(at: 100) == 20, "Rate-limited responses require a cooldown")

        typealias Connection = EngineerNetworkDiagnostics.Connection
        let links = [EngineerNetworkLink(name: "wired", isRunning: true)]
        let observed = Connection.update(nil, links: links, gateways: [], connected: true, replaced: false, at: 20)!
        let unchanged = Connection.update(observed, links: links, gateways: [], connected: true, replaced: false, at: 30)!
        precondition(unchanged.id == observed.id)
        precondition(EngineerNetworkHistory.elapsed(since: unchanged.detectedAt, at: 30) == 10)
        let changed = Connection.update(unchanged, links: links, gateways: ["192.0.2.1"],
                                        connected: true, replaced: false, at: 40)!
        precondition(changed.id != unchanged.id)
        precondition(EngineerNetworkHistory.elapsed(since: changed.detectedAt, at: 40) == 0)
        precondition(Connection.update(changed, links: [], gateways: [], connected: false, replaced: false, at: 50) == nil)
        print("Connectivity regressions passed")
    }
}
