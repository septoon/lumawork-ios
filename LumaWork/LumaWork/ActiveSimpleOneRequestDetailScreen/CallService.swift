import SwiftUI
import WebKit

@MainActor
enum CallService {
    private static let key = "calls.config.v1"
    static var cached: CallSettings? {
        UserDefaults.standard.data(forKey: key).flatMap(CallSettings.decode)
    }

    static func request(token: String, admin: Bool, command: String? = nil) async throws -> Data {
        let base = AppConfig.configuredURL(AppConfig().lumaWorkAPIOrigin)
        var request = URLRequest(url: base.appendingPathComponent(admin ? "api/v2/admin/calls" : "api/v2/calls"))
        request.timeoutInterval = 12
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("iOS", forHTTPHeaderField: "X-LumaWork-Device-Platform")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let command {
            request.httpMethod = "POST"
            request.httpBody = Data(command.utf8)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse, userInfo: ["status":(response as? HTTPURLResponse)?.statusCode ?? 0])
        }
        return data
    }

    static func refresh(_ token: String) async {
        guard let data = try? await request(token: token, admin: false),
              let value = CallSettings.decode(data), value.version > (cached?.version ?? -1) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

struct CallEditor: UIViewRepresentable {
    let token: String

    func makeCoordinator() -> Bridge { Bridge(token: token) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addScriptMessageHandler(context.coordinator, contentWorld: .page, name: "calls")
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        if let file = Bundle.main.url(forResource: "CallEditor", withExtension: "html"),
           let html = try? String(contentsOf: file, encoding: .utf8) {
            view.loadHTMLString(html, baseURL: nil)
        }
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    final class Bridge: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
        let token: String
        init(token: String) { self.token = token }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                                   replyHandler: @escaping (Any?, String?) -> Void) {
            guard message.frameInfo.isMainFrame, let body = message.body as? String else {
                replyHandler(nil, "Invalid request")
                return
            }
            Task { @MainActor in
                do {
                    let data = try await CallService.request(token: token, admin: true, command: body.isEmpty ? nil : body)
                    replyHandler(String(decoding: data, as: UTF8.self), nil)
                    if !body.isEmpty { await CallService.refresh(token) }
                } catch {
                    replyHandler(nil, String((error as NSError).userInfo["status"] as? Int ?? 0))
                }
            }
        }
    }
}
