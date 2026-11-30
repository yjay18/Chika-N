import Foundation
import WebKit
import ChikaPlayerFFI
#if os(iOS)
import UIKit
#endif

@MainActor
final class BrowserHost {
    typealias Presenter = (String, WKWebView, @escaping () -> Void) -> (() -> Void)
    static let shared = BrowserHost()
    private var presenter: Presenter?
    private var views: [UInt64: WKWebView] = [:]

    func register(presentChallenge: @escaping Presenter) {
        presenter = presentChallenge
        var host = ChikaHost(context: nil, solve_challenge: { _, url, agent in
            guard let url, let agent, let address = URL(string: String(cString: url)) else { return nil }
            let userAgent = String(cString: agent)
            return BrowserHost.blocking(timeout: 95) {
                await BrowserHost.shared.solve(address, userAgent: userAgent)
            }
        }, webview_command: { _, id, command, json in
            guard let command, let json else { return nil }
            let name = String(cString: command)
            let payload = Data(String(cString: json).utf8)
            return BrowserHost.blocking(timeout: 35) {
                await BrowserHost.shared.command(name, id: id, payload: payload)
            }
        })
        chika_set_host(&host)
    }

    private final class Reply: @unchecked Sendable {
        var value: String?
        let ready = DispatchSemaphore(value: 0)
    }

    private nonisolated static func blocking(timeout: TimeInterval,
        _ operation: @escaping @MainActor () async -> String?) -> UnsafeMutablePointer<CChar>? {
        guard !Thread.isMainThread else { return nil }
        let reply = Reply()
        let task = Task { @MainActor in
            reply.value = await operation()
            reply.ready.signal()
        }
        guard reply.ready.wait(timeout: .now() + timeout) == .success else {
            task.cancel()
            return nil
        }
        return reply.value.flatMap { strdup($0) }
    }

    private final class Navigation: NSObject, WKNavigationDelegate {
        var completed = false
        var failed = false
        private var challenge = false

        var loadedNormally: Bool { completed && !challenge }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            completed = false
            failed = false
            challenge = false
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            if navigationResponse.isForMainFrame, let response = navigationResponse.response as? HTTPURLResponse {
                challenge = !(200..<400).contains(response.statusCode)
                    || response.value(forHTTPHeaderField: "cf-mitigated")?.lowercased() == "challenge"
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { completed = true }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed = true }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed = true }
    }

    private func solve(_ url: URL, userAgent: String) async -> String? {
        guard let host = url.host, let presenter else { return nil }
        // The check runs hidden: most pass by themselves, and a hard block just fails. Only a site
        // still waiting after a few seconds (a box to tick) gets a window. Don't let WebKit pause the
        // hidden page meanwhile.
        let configuration = WKWebViewConfiguration()
        if #available(iOS 17.0, macOS 14.0, *) {
            configuration.preferences.inactiveSchedulingPolicy = .none
        }
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 560, height: 420), configuration: configuration)
        let navigation = Navigation()
        view.navigationDelegate = navigation
        view.customUserAgent = userAgent
        #if os(iOS)
        // iOS pauses a page whose view isn't in a window: wait in the app's window, invisible.
        view.alpha = 0
        view.isUserInteractionEnabled = false
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?.keyWindow?.insertSubview(view, at: 0)
        #endif
        var closed = false
        var close: (() -> Void)?
        let reveal = ContinuousClock.now + .seconds(6)
        func finish() {
            view.stopLoading()
            if !closed { close?() }
            closed = true
            #if os(iOS)
            if view.superview is UIWindow { view.removeFromSuperview() }
            #endif
        }
        let timeout = Task { @MainActor in
            try? await Task.sleep(for: .seconds(90))
            if !Task.isCancelled { finish() }
        }
        defer {
            timeout.cancel()
            finish()
        }
        let deadline = ContinuousClock.now + .seconds(90)
        let cookieStore = view.configuration.websiteDataStore.httpCookieStore
        func siteCookies() async -> [HTTPCookie] {
            await cookieStore.allCookies().filter { cookie in
                let domain = cookie.domain.lowercased()
                let site = host.lowercased()
                let path = url.path.isEmpty ? "/" : url.path
                let pathMatches = path == cookie.path || path.hasPrefix(cookie.path.hasSuffix("/") ? cookie.path : cookie.path + "/")
                return (site == domain || (domain.hasPrefix(".") && (site.hasSuffix(domain) || site == domain.dropFirst())))
                    && pathMatches && (!cookie.isSecure || url.scheme == "https")
                    && (cookie.expiresDate.map { $0 > Date() } ?? true)
            }
        }

        let previousClearance = Set(await siteCookies().filter { $0.name == "cf_clearance" }.map(\.value))
        guard !closed, view.load(URLRequest(url: url)) != nil else { return nil }
        while !closed, !navigation.failed, !Task.isCancelled, ContinuousClock.now < deadline {
            let cookies = await siteCookies()
            guard !closed, !Task.isCancelled, ContinuousClock.now < deadline else { return nil }
            if cookies.contains(where: { $0.name == "cf_clearance" && !previousClearance.contains($0.value) }) {
                return cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            }
            // A hard block ("Sorry, you have been blocked") never clears: stop instead of waiting it out.
            if !view.isLoading, (view.title ?? "").localizedCaseInsensitiveContains("Attention Required"),
               let blocked = try? await view.evaluateJavaScript(
                   "/you have been blocked/i.test(document.body ? document.body.innerText : '')") as? Bool, blocked {
                return nil
            }
            if navigation.loadedNormally, !view.isLoading, view.url?.host == host,
               let normal = try? await view.evaluateJavaScript("""
                   document.readyState === 'complete' && !/^just a moment/i.test(document.title)
                   && !document.documentElement.innerHTML.includes('challenge-platform')
                   """) as? Bool, normal, !closed {
                return cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            }
            // Still on the check page (not just a slow site) after a few seconds: it wants a tick.
            if close == nil, ContinuousClock.now >= reveal,
               let waiting = try? await view.evaluateJavaScript("""
                   /^just a moment/i.test(document.title)
                   || document.documentElement.innerHTML.includes('challenge-platform')
                   """) as? Bool, waiting, !closed {
                close = presenter(host, view) { closed = true }
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return nil
    }

    private func command(_ name: String, id: UInt64, payload: Data) async -> String? {
        if name == "create" {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            views[id] = WKWebView(frame: .zero, configuration: configuration)
            return ""
        }
        guard let view = views[id] else { return nil }
        let args = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any]
        let cookieStore = view.configuration.websiteDataStore.httpCookieStore
        switch name {
        case "destroy":
            views.removeValue(forKey: id)?.stopLoading()
        case "load":
            guard let url = (args?["url"] as? String).flatMap(URL.init(string:)),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  let method = args?["method"] as? String else { return nil }
            var request = URLRequest(url: url)
            request.httpMethod = method
            view.customUserAgent = nil
            for header in args?["headers"] as? [[String]] ?? [] where header.count == 2 {
                request.addValue(header[1], forHTTPHeaderField: header[0])
                if header[0].caseInsensitiveCompare("user-agent") == .orderedSame {
                    view.customUserAgent = header[1]
                }
            }
            request.httpBody = (args?["body"] as? [UInt8]).map { Data($0) }
            return view.load(request) == nil ? nil : ""
        case "html":
            guard let html = args?["html"] as? String else { return nil }
            let url = (args?["url"] as? String).flatMap(URL.init(string:))
            return view.loadHTMLString(html, baseURL: url) == nil ? nil : ""
        case "wait":
            let deadline = ContinuousClock.now + .seconds(30)
            while view.isLoading, !Task.isCancelled, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(100))
            }
            return view.isLoading ? nil : ""
        case "eval":
            guard let script = args?["script"] as? String else { return nil }
            do {
                let result: Any?
                if args?["async"] as? Bool == true {
                    result = try await view.callAsyncJavaScript(
                        "return await globalThis.eval(script)", arguments: ["script": script], contentWorld: .page)
                } else {
                    result = try await view.evaluateJavaScript(script)
                }
                guard let result else { return nil }
                if let text = result as? String { return text }
                if let data = try? JSONSerialization.data(withJSONObject: result, options: [.fragmentsAllowed]) {
                    return String(decoding: data, as: UTF8.self)
                }
                return nil
            } catch {
                return nil
            }
        case "script":
            guard let script = args?["script"] as? String else { return nil }
            view.configuration.userContentController.addUserScript(WKUserScript(
                source: script, injectionTime: args?["end"] as? Bool == true ? .atDocumentEnd : .atDocumentStart,
                forMainFrameOnly: args?["main"] as? Bool == true))
        case "cookies":
            let cookies: [[String: Any]] = await cookieStore.allCookies().map { cookie in
                let expires: Any = cookie.expiresDate.map { Int64($0.timeIntervalSince1970) } as Any? ?? NSNull()
                return ["name": cookie.name, "value": cookie.value, "expires_date": expires,
                        "domain": cookie.domain, "path": cookie.path, "is_secure": cookie.isSecure,
                        "is_http_only": cookie.isHTTPOnly]
            }
            return (try? JSONSerialization.data(withJSONObject: cookies)).map { String(decoding: $0, as: UTF8.self) }
        case "deleteCookie":
            for cookie in await cookieStore.allCookies() where args == nil ||
                (cookie.name == args?["name"] as? String && cookie.value == args?["value"] as? String &&
                 cookie.domain == args?["domain"] as? String) {
                await cookieStore.deleteCookie(cookie)
            }
        default:
            return nil
        }
        return ""
    }
}
