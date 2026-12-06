import Foundation

nonisolated struct EngineerSpeedTestServer: Sendable {
    let url: URL
    let token: String

    init?(address: String?, token: String?) {
        guard let address, let token, !token.isEmpty else { return nil }
        guard let components = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme == "https", let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil, let url = components.url else { return nil }
        self.url = url
        self.token = token
    }
}

nonisolated enum EngineerNetworkSpeedTest {
    enum Phase: Hashable, Sendable {
        case latency, download, upload

        var title: String {
            switch self {
            case .latency: "Измеряем задержку"
            case .download: "Измеряем скачивание"
            case .upload: "Измеряем отдачу"
            }
        }

        var metric: String {
            switch self {
            case .latency: "Задержка HTTPS"
            case .download: "Скачивание"
            case .upload: "Отдача"
            }
        }

        var unit: String { self == .latency ? "мс" : "Мбит/с" }
    }

    enum Update: Sendable {
        case phase(Phase)
        case liveSpeed(Phase, Double)
        case completed(Phase, Double)
    }

    struct Transport: Hashable, Sendable {
        let interface: String?
        let isCellular: Bool
    }

    struct Result: Sendable {
        let latency: Double
        let download: Double
        let upload: Double
        let transports: Set<Transport>
    }

    enum Failure: LocalizedError {
        case timeout, invalidResponse, routeChanged, unauthorized, rateLimited

        var errorDescription: String? {
            switch self {
            case .timeout: "Время измерения истекло."
            case .invalidResponse: "Сервер вернул неполные данные измерения."
            case .routeChanged: "Подключение изменилось во время замера. Запустите его ещё раз."
            case .unauthorized: "Сервер отклонил токен. Проверьте настройки замера."
            case .rateLimited: "Сервер ограничил нагрузку. Повторите замер позже."
            }
        }
    }

    private static let downloadBytes = 8_000_000
    private static let uploadBytes = 4_000_000

    static func measure(
        server: EngineerSpeedTestServer, onUpdate: @escaping @MainActor @Sendable (Update) -> Void
    ) async throws -> Result {
        try await withThrowingTaskGroup(of: Result.self) { group in
            group.addTask { try await perform(server: server, onUpdate: onUpdate) }
            group.addTask {
                try await Task.sleep(for: .seconds(30))
                throw Failure.timeout
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CancellationError() }
            return result
        }
    }

    private static func perform(
        server: EngineerSpeedTestServer, onUpdate: @escaping @MainActor @Sendable (Update) -> Void
    ) async throws -> Result {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 12
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        await onUpdate(.phase(.latency))
        _ = try await sample(in: session, server: server, phase: .latency, byteCount: 0)
        var latencies: [Double] = []
        var transports: Set<Transport> = []
        for _ in 0..<3 {
            let sample = try await sample(in: session, server: server, phase: .latency, byteCount: 0)
            latencies.append(sample.duration * 1_000)
            transports.insert(sample.transport)
        }

        let latency = latencies.sorted()[latencies.count / 2]
        await onUpdate(.completed(.latency, latency))
        let download = try await transfer(
            in: session, server: server, phase: .download, byteCount: downloadBytes, onUpdate: onUpdate
        )
        transports.formUnion(download.map(\.transport))
        let downloadRate = try rate(downloadBytes, samples: download)
        await onUpdate(.completed(.download, downloadRate))
        let upload = try await transfer(
            in: session, server: server, phase: .upload, byteCount: uploadBytes, onUpdate: onUpdate
        )
        transports.formUnion(upload.map(\.transport))

        guard Set(transports.compactMap(\.interface)).count <= 1,
              Set(transports.map(\.isCellular)).count == 1 else { throw Failure.routeChanged }
        let uploadRate = try rate(uploadBytes, samples: upload)
        await onUpdate(.completed(.upload, uploadRate))
        return Result(
            latency: latency,
            download: downloadRate,
            upload: uploadRate,
            transports: transports
        )
    }

    private struct Sample {
        let start: Date
        let end: Date
        let transport: Transport

        var duration: TimeInterval { end.timeIntervalSince(start) }
    }

    private static func transfer(
        in session: URLSession, server: EngineerSpeedTestServer, phase: Phase, byteCount: Int,
        onUpdate: @escaping @MainActor @Sendable (Update) -> Void
    ) async throws -> [Sample] {
        await onUpdate(.phase(phase))
        let progress = TransferProgress()
        defer { progress.finish() }

        async let publish: Void = publishProgress(progress.updates, phase: phase, onUpdate: onUpdate)
        async let first = sample(in: session, server: server, phase: phase, byteCount: byteCount / 2) {
            progress.record($0, stream: 0)
        }
        async let second = sample(in: session, server: server, phase: phase, byteCount: byteCount / 2) {
            progress.record($0, stream: 1)
        }
        let samples = try await [first, second]
        progress.finish()
        await publish
        return samples
    }

    private static func publishProgress(
        _ updates: AsyncStream<Double>, phase: Phase,
        onUpdate: @MainActor @Sendable (Update) -> Void
    ) async {
        for await rate in updates {
            guard !Task.isCancelled else { return }
            await onUpdate(.liveSpeed(phase, rate))
        }
    }

    private static func rate(_ bytes: Int, samples: [Sample]) throws -> Double {
        guard let start = samples.map(\.start).min(), let end = samples.map(\.end).max(), end > start else {
            throw Failure.invalidResponse
        }
        return Double(bytes) * 8 / end.timeIntervalSince(start) / 1_000_000
    }

    private static func sample(
        in session: URLSession, server: EngineerSpeedTestServer, phase: Phase, byteCount: Int,
        onBytes: (@Sendable (Int64) -> Void)? = nil
    ) async throws -> Sample {
        try Task.checkCancellation()
        let path: String
        switch phase {
        case .latency: path = "latency"
        case .download: path = "download"
        case .upload: path = "upload"
        }
        var components = URLComponents(url: server.url.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        components?.queryItems = phase == .latency ? nil : [URLQueryItem(name: "bytes", value: String(byteCount))]
        guard let url = components?.url else { throw Failure.invalidResponse }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(server.token)", forHTTPHeaderField: "Authorization")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let delegate = MeasurementDelegate(onBodySent: phase == .upload ? onBytes : nil)
        if phase == .upload {
            request.httpMethod = "POST"
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            let (data, reply) = try await session.upload(for: request, from: Data(count: byteCount), delegate: delegate)
            _ = try validatedResponse(reply, for: url, status: 204)
            guard data.isEmpty else { throw Failure.invalidResponse }
        } else {
            let (stream, reply) = try await session.bytes(for: request, delegate: delegate)
            let response = try validatedResponse(reply, for: url, status: phase == .download ? 200 : 204)
            guard phase != .download || response.expectedContentLength == byteCount else { throw Failure.invalidResponse }
            var received = 0
            for try await _ in stream {
                received += 1
                if received > byteCount { throw Failure.invalidResponse }
                if received.isMultiple(of: 32_768) { onBytes?(Int64(received)) }
            }
            guard received == byteCount else { throw Failure.invalidResponse }
            if phase == .download { onBytes?(Int64(received)) }
        }
        try Task.checkCancellation()
        guard let timing = delegate.timing,
              phase != .upload || timing.uploadBodyBytes == byteCount else { throw Failure.invalidResponse }
        let interface = EngineerNetworkLink.name(for: timing.localAddress, in: EngineerNetworkLink.readAll())
        let sample = Sample(
            start: phase == .download ? timing.responseStart : timing.requestStart,
            end: phase == .download ? timing.responseEnd : timing.responseStart,
            transport: Transport(interface: interface, isCellular: timing.isCellular)
        )
        guard sample.duration > 0, sample.duration.isFinite else { throw Failure.invalidResponse }
        return sample
    }

    private static func validatedResponse(_ reply: URLResponse, for url: URL, status: Int) throws -> HTTPURLResponse {
        guard let response = reply as? HTTPURLResponse, response.url == url else { throw Failure.invalidResponse }
        switch response.statusCode {
        case 401, 403: throw Failure.unauthorized
        case 429, 503: throw Failure.rateLimited
        case status: return response
        default: throw Failure.invalidResponse
        }
    }

    private final class TransferProgress: @unchecked Sendable {
        let updates: AsyncStream<Double>
        private let continuation: AsyncStream<Double>.Continuation
        private let lock = NSLock()
        private var counts: [Int64] = [0, 0]
        private var reportedBytes: Int64 = 0
        private var reportedAt = ProcessInfo.processInfo.systemUptime

        init() {
            (updates, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        }

        func record(_ count: Int64, stream: Int) {
            lock.withLock {
                counts[stream] = max(counts[stream], count)
                let total = counts[0] + counts[1]
                let now = ProcessInfo.processInfo.systemUptime
                let elapsed = now - reportedAt
                guard elapsed >= 0.2, total > reportedBytes else { return }
                continuation.yield(Double(total - reportedBytes) * 8 / elapsed / 1_000_000)
                reportedBytes = total
                reportedAt = now
            }
        }

        func finish() { continuation.finish() }
    }

    private final class MeasurementDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        struct Timing {
            let requestStart: Date
            let responseStart: Date
            let responseEnd: Date
            let uploadBodyBytes: Int64
            let localAddress: String?
            let isCellular: Bool
        }

        private let lock = NSLock()
        private let onBodySent: (@Sendable (Int64) -> Void)?
        private var capturedTiming: Timing?

        init(onBodySent: (@Sendable (Int64) -> Void)?) {
            self.onBodySent = onBodySent
        }

        var timing: Timing? { lock.withLock { capturedTiming } }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
            totalBytesSent: Int64, totalBytesExpectedToSend: Int64
        ) {
            onBodySent?(totalBytesSent)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            guard let transaction = metrics.transactionMetrics.last,
                  transaction.resourceFetchType == .networkLoad,
                  let requestStart = transaction.requestStartDate,
                  let responseStart = transaction.responseStartDate,
                  let responseEnd = transaction.responseEndDate else { return }
            lock.withLock {
                capturedTiming = Timing(
                    requestStart: requestStart, responseStart: responseStart, responseEnd: responseEnd,
                    // The transferred-byte count includes HTTP/2 framing.
                    uploadBodyBytes: transaction.countOfRequestBodyBytesBeforeEncoding,
                    localAddress: transaction.localAddress, isCellular: transaction.isCellular
                )
            }
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }
}
