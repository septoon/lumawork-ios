import Foundation
import Synchronization

nonisolated struct EngineerNetworkProbeContext: Equatable {
    let kind: EngineerNetworkKind
    let connection: UUID
    let interface: String
    let wifiRevision: UUID?
}

nonisolated struct EngineerNetworkHistory {
    enum Outcome: Equatable, Sendable {
        case success(Double)
        case failed
        case unverified
    }

    struct Sample: Identifiable {
        let id: TimeInterval
        let outcome: Outcome
        let segment: Int

        var milliseconds: Double? {
            guard case .success(let value) = outcome else { return nil }
            return value
        }
    }

    static let window: TimeInterval = 60
    private(set) var context: EngineerNetworkProbeContext?
    private var samples: [Sample] = []
    private var attempts: [TimeInterval] = []
    private var retryAfter: TimeInterval = 0

    mutating func updateContext(_ updated: EngineerNetworkProbeContext?) {
        guard context != updated else { return }
        context = updated
        samples.removeAll()
    }

    mutating func record(_ outcome: Outcome, for source: EngineerNetworkProbeContext, at time: TimeInterval) {
        guard context == source else { return }
        samples = visible(for: source, at: time)
        let segment = samples.last.map { $0.segment + ($0.milliseconds == nil ? 1 : 0) } ?? 0
        samples.append(Sample(id: time, outcome: outcome, segment: segment))
    }

    func visible(for source: EngineerNetworkProbeContext?, at time: TimeInterval) -> [Sample] {
        guard source != nil, context == source else { return [] }
        return samples.filter { time - $0.id < Self.window }
    }

    mutating func waitBeforeAttempt(at time: TimeInterval) -> TimeInterval {
        attempts.removeAll { time - $0 >= Self.window }
        let interval = attempts.last.map { $0 + 5 } ?? time
        // Leave eight requests available for a manual speed test.
        let budget = attempts.count >= 8 ? attempts[0] + Self.window : time
        return max(0, retryAfter - time, interval - time, budget - time)
    }

    mutating func beginAttempt(at time: TimeInterval) {
        attempts.append(time)
    }

    mutating func deferAttempts(at time: TimeInterval) {
        retryAfter = time + Self.window
    }

    static func elapsed(since start: TimeInterval, at time: TimeInterval) -> Int {
        Int(max(0, time - start))
    }
}

nonisolated enum EngineerConnectivityProbe {
    struct Result: Sendable {
        let outcome: EngineerNetworkHistory.Outcome
        let rateLimited: Bool
    }

    static func sample(server: EngineerSpeedTestServer, interface: String, kind: EngineerNetworkKind) async -> Result {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 3
        configuration.timeoutIntervalForResource = 4
        configuration.allowsCellularAccess = kind == .cellular
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let url = server.url.appendingPathComponent("latency")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("Bearer \(server.token)", forHTTPHeaderField: "Authorization")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")

        let delegate = ProbeDelegate()
        var response: HTTPURLResponse?
        var valid = false
        do {
            let (body, reply) = try await session.bytes(for: request, delegate: delegate)
            response = reply as? HTTPURLResponse
            if response?.statusCode == 204, response?.url == url {
                var iterator = body.makeAsyncIterator()
                valid = try await iterator.next() == nil
            }
        } catch {
            // Metrics may still identify the interface when a request fails.
        }

        let limited = response?.statusCode == 429 || response?.statusCode == 503
        guard let timing = delegate.timing.withLock({ $0 }),
              !timing.isProxy, timing.isCellular == (kind == .cellular),
              EngineerNetworkLink.name(for: timing.address, in: EngineerNetworkLink.readAll()) == interface else {
            return Result(outcome: .unverified, rateLimited: limited)
        }
        guard valid, let milliseconds = timing.milliseconds, milliseconds.isFinite, milliseconds > 0 else {
            return Result(outcome: .failed, rateLimited: limited)
        }
        return Result(outcome: .success(milliseconds), rateLimited: limited)
    }

    private final class ProbeDelegate: NSObject, URLSessionTaskDelegate {
        struct Timing: Sendable {
            let address: String?
            let milliseconds: Double?
            let isProxy: Bool
            let isCellular: Bool
        }

        let timing = Mutex<Timing?>(nil)

        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            guard let transaction = metrics.transactionMetrics.last,
                  transaction.resourceFetchType == .networkLoad else { return }
            let milliseconds: Double?
            if let start = transaction.requestStartDate, let end = transaction.responseStartDate {
                milliseconds = end.timeIntervalSince(start) * 1_000
            } else {
                milliseconds = nil
            }
            timing.withLock {
                $0 = Timing(address: transaction.localAddress, milliseconds: milliseconds,
                            isProxy: transaction.isProxyConnection, isCellular: transaction.isCellular)
            }
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }
}
