import Foundation
import Security

// The loopback server tests transfer accounting. The device routing code is outside this test.
enum EngineerNetworkLink {
    static func readAll() -> [String] { ["lo0"] }
    static func name(for localAddress: String?, in links: [String]) -> String? { links.first }
}

final class SpeedFixtureTrust: NSObject, URLSessionDelegate {
    func urlSession(
        _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.host == "localhost",
              let trust = challenge.protectionSpace.serverTrust,
              let data = try? Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])),
              let ca = SecCertificateCreateWithData(nil, data as CFData),
              SecTrustSetAnchorCertificates(trust, [ca] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil) else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}

@main
struct NetworkSpeedUploadRegression {
    static func main() async throws {
        let server = EngineerSpeedTestServer(address: CommandLine.arguments[1], token: "fixture-speed-session")!
        for _ in 0..<2 {
            let result = try await EngineerNetworkSpeedTest.measure(server: server) { _ in }
            precondition(result.latency > 0 && result.download > 0 && result.upload > 0)
        }
    }
}
