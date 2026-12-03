import Foundation
import WebKit

/// `Manako.fetch(url, {method, headers, body})` for scrapers: a native URLSession request that
/// bypasses CORS and the WebView's user agent, and carries the source's cookies (so a solved
/// Cloudflare challenge still applies). Returns a minimal Response-like object.
///
/// Plan §3.3 rule 4: keep both transports — WebView `fetch` and native — per source.
@MainActor
final class NativeFetchBridge: NSObject, WKScriptMessageHandlerWithReply {
    static let handlerName = "hitomiFetch"

    /// Injected before the scraper so `Manako.fetch` is available at load time.
    static let shim = """
    window.Manako = window.Manako || {};
    window.Manako.fetch = async function(url, opts) {
      opts = opts || {};
      const r = await window.webkit.messageHandlers.hitomiFetch.postMessage({
        url: String(new URL(url, document.baseURI)), method: opts.method || "GET",
        headers: opts.headers || {}, body: opts.body == null ? null : String(opts.body)
      });
      return {
        status: r.status, ok: r.status >= 200 && r.status < 300, url: r.url, headers: r.headers,
        text: async () => r.body, json: async () => JSON.parse(r.body)
      };
    };
    window.Hitomi = window.Manako;   // alias for scrapers written against the old name
    """

    let sourceBaseURL: String
    let dataStore: WKWebsiteDataStore
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.httpShouldSetCookies = false // we attach the WebView's cookies ourselves
        cfg.timeoutIntervalForRequest = 30
        return URLSession(configuration: cfg)
    }()

    static let defaultUserAgent: String = {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        return "Manako/\(v) (iOS; personal reader)"
    }()

    init(sourceBaseURL: String, dataStore: WKWebsiteDataStore) {
        self.sourceBaseURL = sourceBaseURL
        self.dataStore = dataStore
    }

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard let dict = message.body as? [String: Any], let urlStr = dict["url"] as? String, let url = URL(string: urlStr),
              let scheme = url.scheme, ["http", "https"].contains(scheme)
        else { return (nil, "Manako.fetch: bad URL") }

        var req = URLRequest(url: url)
        req.httpMethod = (dict["method"] as? String)?.uppercased() ?? "GET"
        req.setValue(Self.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        for (k, v) in (dict["headers"] as? [String: Any]) ?? [:] { req.setValue("\(v)", forHTTPHeaderField: k) }
        if let body = dict["body"] as? String { req.httpBody = Data(body.utf8) }

        // Attach every cookie the WebView store holds for this host (Aidoku #1034 lesson).
        let cookies = await dataStore.httpCookieStore.allCookies().filter { c in
            guard let host = url.host() else { return false }
            let d = c.domain.hasPrefix(".") ? String(c.domain.dropFirst()) : c.domain
            return host == d || host.hasSuffix("." + d)
        }
        if !cookies.isEmpty, req.value(forHTTPHeaderField: "Cookie") == nil {
            req.setValue(cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie")
        }

        do {
            let (data, resp) = try await session.data(for: req)
            let http = resp as? HTTPURLResponse
            var headers: [String: String] = [:]
            for (k, v) in http?.allHeaderFields ?? [:] { headers["\(k)".lowercased()] = "\(v)" }
            // Surface Cloudflare challenges the way the error taxonomy expects.
            if headers["cf-mitigated"] == "challenge" {
                return (["status": 403, "url": urlStr, "headers": headers, "body": "CF_BLOCKED_403"], nil)
            }
            let body = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            return (["status": http?.statusCode ?? 0, "url": http?.url?.absoluteString ?? urlStr, "headers": headers, "body": body], nil)
        } catch {
            return (nil, "Manako.fetch: \(error.localizedDescription)")
        }
    }
}
