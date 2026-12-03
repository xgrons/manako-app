import Foundation
import WebKit
import UIKit

/// Errors surfaced by the JS source engine. `.cloudflare` lets the UI offer the challenge solver.
enum SourceError: LocalizedError {
    case cloudflare(sourceId: String)
    case missingFunction(String)
    case scraper(String)
    case timeout
    case decoding(String)
    case notInstalled(String)

    var errorDescription: String? {
        switch self {
        case .cloudflare: "This site is showing a Cloudflare check. Open it in the web view to pass it, then retry."
        case .missingFunction(let f): "The source doesn't implement \(f)."
        case .scraper(let m): m
        case .timeout: "The source took too long to respond (60 s)."
        case .decoding(let m): "Couldn't read the source's response: \(m)"
        case .notInstalled(let id): "Source \(id) isn't installed."
        }
    }

    var isCloudflare: Bool { if case .cloudflare = self { true } else { false } }
}

/// Runs HikariManga-format JS scrapers inside WKWebView "islands" (plan §3.1, §3.3).
///
/// Contract (from HikariManga `JsScraperRunner`):
///   Scraper.scrapeHome({query,page}, cookies, ua)
///   Scraper.scrapeSearch({query,page,cookies,userAgent}, cookies, ua)  — fallback (query, cookies, ua, page)
///   Scraper.scrapeDetails(url, cookies, ua) / scrapeChapters(url, …) / scrapePages(url, …)
/// Results come back either as the function's return value / resolved promise, or via
/// `window.HikariBridge.postResult(json)` / `postError(msg)` — both are supported.
@MainActor
final class JSSourceEngine: NSObject {
    static let shared = JSSourceEngine()

    private final class Island {
        let sourceId: String
        let webView: WKWebView
        var userAgent: String = ""
        var lastUsed = Date()
        /// Serialises calls so concurrent requests don't overwrite the HikariBridge shim.
        var tail: Task<Void, Never>?
        init(sourceId: String, webView: WKWebView) { self.sourceId = sourceId; self.webView = webView }
    }

    private var islands: [String: Island] = [:]
    private let maxIslands = 2
    private var loadContinuations: [ObjectIdentifier: CheckedContinuation<Void, Error>] = [:]
    /// Offscreen host: iOS may kill WKWebViews that aren't in a window (plan §3.3 rule 8).
    private lazy var host: UIView = {
        let v = UIView(frame: CGRect(x: -10, y: -10, width: 1, height: 1))
        v.isUserInteractionEnabled = false
        v.alpha = 0.01
        return v
    }()

    // MARK: Public API

    func home(_ src: InstalledSource, query: String, page: Int) async throws -> PagedResult<SMangaItem> {
        let arg: [String: Any] = ["query": query, "page": page]
        let env: ScraperEnvelope<[SMangaItem]> = try await call(src, fn: "scrapeHome", args: { c, ua in [arg, c, ua] })
        return PagedResult(items: env.data ?? [], hasNext: env.hasNext ?? !(env.data ?? []).isEmpty)
    }

    func search(_ src: InstalledSource, query: String, page: Int) async throws -> PagedResult<SMangaItem> {
        let env: ScraperEnvelope<[SMangaItem]> = try await call(src, fn: "scrapeSearch", args: { c, ua in
            [["query": query, "page": page, "cookies": c, "userAgent": ua], c, ua]
        })
        var items = env.data ?? []
        var hasNext = env.hasNext
        if items.isEmpty {
            // HikariManga retries with the positional shape when the object shape returns nothing.
            let alt: ScraperEnvelope<[SMangaItem]> = try await call(src, fn: "scrapeSearch", args: { c, ua in [query, c, ua, page] })
            items = alt.data ?? []; hasNext = alt.hasNext
        }
        return PagedResult(items: items, hasNext: hasNext ?? !items.isEmpty)
    }

    func details(_ src: InstalledSource, url: String) async throws -> SMangaDetails {
        let env: ScraperEnvelope<SMangaDetails> = try await call(src, fn: "scrapeDetails", args: { c, ua in [url, c, ua] })
        guard let d = env.data else { throw SourceError.scraper(env.error ?? "No details returned") }
        return d
    }

    func chapters(_ src: InstalledSource, url: String) async throws -> [SChapter] {
        let env: ScraperEnvelope<[SChapter]> = try await call(src, fn: "scrapeChapters", args: { c, ua in [url, c, ua] })
        return env.data ?? []
    }

    func pages(_ src: InstalledSource, url: String) async throws -> [SPage] {
        let env: ScraperEnvelope<[SPage]> = try await call(src, fn: "scrapePages", args: { c, ua in [url, c, ua] })
        return (env.data ?? []).filter { !$0.url.isEmpty }
    }

    /// The live web view for a source, used by the Cloudflare solver so clearance lands in the same data store.
    func dataStore(for src: InstalledSource) -> WKWebsiteDataStore {
        WKWebsiteDataStore(forIdentifier: Self.storeID(for: src.id))
    }

    func userAgent(for src: InstalledSource) async -> String {
        (try? await island(for: src).userAgent) ?? ""
    }

    /// Drop all islands (memory warning, source update/uninstall).
    func reset(sourceId: String? = nil) {
        for (id, isl) in islands where sourceId == nil || id == sourceId {
            isl.webView.removeFromSuperview()
            islands[id] = nil
        }
    }

    // MARK: Calling

    private func call<T: Decodable>(_ src: InstalledSource, fn: String,
                                    args: @escaping (String, String) -> [Any]) async throws -> ScraperEnvelope<T> {
        let isl = try await island(for: src)
        let cookies = await cookieHeader(for: src, in: isl.webView)
        let callArgs = args(cookies, isl.userAgent)

        // Chain onto the island's tail so calls run one at a time.
        let previous = isl.tail
        let work = Task<String, Error> { @MainActor in
            await previous?.value
            return try await self.runWithTimeout(seconds: 60) {
                try await self.evaluate(fn: fn, args: callArgs, in: isl.webView)
            }
        }
        isl.tail = Task { _ = try? await work.value }
        isl.lastUsed = .now

        let json = try await work.value
        guard let data = json.data(using: .utf8) else { throw SourceError.decoding("non-UTF8 result") }

        // Inspect error envelope first (shape-independent).
        if let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           (raw["success"] as? Bool) == false {
            let err = (raw["error"] as? String) ?? "Unknown source error"
            if Self.looksLikeCloudflare(error: err, status: raw["statusCode"] as? Int, flag: raw["isCloudflare"] as? Bool) {
                throw SourceError.cloudflare(sourceId: src.id)
            }
            if err.hasPrefix("MISSING_FUNCTION") { throw SourceError.missingFunction(fn) }
            throw SourceError.scraper(err)
        }
        do {
            return try JSONDecoder().decode(ScraperEnvelope<T>.self, from: data)
        } catch {
            throw SourceError.decoding(String(describing: error).prefix(300).description)
        }
    }

    private static let wrapper = """
    // Indirect eval resolves names in global scope, including top-level `const`/`let`
    // declarations, which are not properties of `window`.
    const g = (n) => { try { return (0, eval)(n); } catch (_) { return undefined; } };
    const S = g("Scraper") || {};
    let f = S[fn] || g(fn);
    if (!f && fn === "scrapeSearch") f = S.scrapersSearch || g("scrapersSearch");
    if (typeof f !== "function") return JSON.stringify({success:false, error:"MISSING_FUNCTION:" + fn});
    const enc = (v) => typeof v === "string" ? v : JSON.stringify(v);
    const fail = (e) => JSON.stringify({success:false, error:String((e && e.message) || e), statusCode:(e && e.statusCode) || undefined});
    return await new Promise((resolve) => {
      window.HikariBridge = { postResult: (s) => resolve(enc(s)), postError: (e) => resolve(fail(e)) };
      try {
        Promise.resolve(f.apply(S, args))
          .then((r) => { if (r !== undefined) resolve(enc(r)); })
          .catch((e) => resolve(fail(e)));
      } catch (e) { resolve(fail(e)); }
    });
    """

    private func evaluate(fn: String, args: [Any], in webView: WKWebView) async throws -> String {
        let result = try await webView.callAsyncJavaScript(Self.wrapper, arguments: ["fn": fn, "args": args],
                                                           in: nil, contentWorld: .page)
        guard let s = result as? String else { throw SourceError.decoding("scraper returned \(type(of: result))") }
        return s
    }

    private func runWithTimeout<R: Sendable>(seconds: Double, _ op: @escaping @MainActor () async throws -> R) async throws -> R {
        try await withThrowingTaskGroup(of: R.self) { g in
            g.addTask { try await op() }
            g.addTask { try await Task.sleep(for: .seconds(seconds)); throw SourceError.timeout }
            let r = try await g.next()!
            g.cancelAll()
            return r
        }
    }

    static func looksLikeCloudflare(error: String, status: Int?, flag: Bool?) -> Bool {
        if flag == true || status == 403 { return true }
        let e = error.lowercased()
        return e.contains("cf_blocked") || e.contains("403") || e.contains("cloudflare")
    }

    // MARK: Islands

    private func island(for src: InstalledSource) async throws -> Island {
        if let isl = islands[src.id] { return isl }
        evictIfNeeded()

        let script = try SourceStore.shared.script(for: src)
        let cfg = WKWebViewConfiguration()
        let store = dataStore(for: src)
        cfg.websiteDataStore = store
        let bridge = NativeFetchBridge(sourceBaseURL: src.baseURL, dataStore: store)
        cfg.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: NativeFetchBridge.handlerName)
        cfg.userContentController.addUserScript(
            WKUserScript(source: NativeFetchBridge.shim, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        cfg.userContentController.addUserScript(
            WKUserScript(source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: cfg)
        wv.navigationDelegate = self
        wv.isInspectable = true
        attachToWindow(wv)

        let base = URL(string: src.baseURL) ?? URL(string: "https://localhost")!
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            loadContinuations[ObjectIdentifier(wv)] = c
            wv.loadHTMLString("<!doctype html><html><head><meta charset=utf-8></head><body></body></html>", baseURL: base)
        }
        let isl = Island(sourceId: src.id, webView: wv)
        isl.userAgent = (try? await wv.evaluateJavaScript("navigator.userAgent") as? String) ?? ""
        islands[src.id] = isl
        return isl
    }

    private func evictIfNeeded() {
        guard islands.count >= maxIslands,
              let oldest = islands.values.min(by: { $0.lastUsed < $1.lastUsed }) else { return }
        oldest.webView.removeFromSuperview()
        islands[oldest.sourceId] = nil
    }

    private func attachToWindow(_ wv: WKWebView) {
        let window = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        if host.superview == nil { window?.addSubview(host) }
        host.addSubview(wv)
    }

    private func cookieHeader(for src: InstalledSource, in wv: WKWebView) async -> String {
        guard let host = URL(string: src.baseURL)?.host() else { return "" }
        let all = await wv.configuration.websiteDataStore.httpCookieStore.allCookies()
        // Copy *all* cookies for the host and parent domains (Aidoku #1034 root cause).
        return all.filter { c in
            let d = c.domain.hasPrefix(".") ? String(c.domain.dropFirst()) : c.domain
            return host == d || host.hasSuffix("." + d)
        }
        .map { "\($0.name)=\($0.value)" }
        .joined(separator: "; ")
    }

    /// Stable per-source UUID for `WKWebsiteDataStore(forIdentifier:)`.
    static func storeID(for sourceId: String) -> UUID {
        var bytes = [UInt8](repeating: 0, count: 16)
        for (i, b) in sourceId.utf8.enumerated() { bytes[i % 16] = bytes[i % 16] &* 31 &+ b }
        bytes[6] = (bytes[6] & 0x0F) | 0x40; bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

extension JSSourceEngine: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loadContinuations.removeValue(forKey: ObjectIdentifier(webView))?.resume()
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loadContinuations.removeValue(forKey: ObjectIdentifier(webView))?.resume(throwing: error)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loadContinuations.removeValue(forKey: ObjectIdentifier(webView))?.resume(throwing: error)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // WebContent was jettisoned — drop the island; next call rebuilds it.
        if let id = islands.first(where: { $0.value.webView === webView })?.key { reset(sourceId: id) }
    }
}
