import SwiftUI
import WebKit

/// Shows the source's site in a visible WKWebView that shares the source's data store,
/// so a passed Cloudflare challenge leaves its clearance cookies where the engine reads them.
/// Mihon sources: the cookies and Safari's User-Agent (cf_clearance is bound to it) are handed to the JVM.
/// The web view keeps its real User-Agent: Turnstile loops forever when the browser claims to be something else.
struct CloudflareSolverView: View {
    let source: InstalledSource
    var onDone: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var holder = WebViewHolder()
    @State private var finished = false

    var body: some View {
        NavigationStack {
            SolverWebView(url: URL(string: source.baseURL)!, store: JSSourceEngine.shared.dataStore(for: source), holder: holder)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(source.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { Task { await finish() } } }
                }
                .task {
                    // Close by itself once the challenge is passed (cf_clearance appears).
                    while !Task.isCancelled && !finished {
                        try? await Task.sleep(for: .seconds(1))
                        if await clearanceCookies().contains(where: { $0.name == "cf_clearance" }) {
                            try? await Task.sleep(for: .seconds(1))   // let the site set the rest
                            await finish()
                        }
                    }
                }
        }
    }

    private func finish() async {
        guard !finished else { return }
        finished = true
        if source.isMihon { await handToJVM() }
        JSSourceEngine.shared.reset(sourceId: source.id)   // rebuild the JS island so it picks up fresh cookies
        onDone(); dismiss()
    }

    private func clearanceCookies() async -> [HTTPCookie] {
        guard let host = URL(string: source.baseURL)?.host() else { return [] }
        let base = host.split(separator: ".").suffix(2).joined(separator: ".")
        return await JSSourceEngine.shared.dataStore(for: source).httpCookieStore.allCookies()
            .filter { $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).hasSuffix(base) }
    }

    /// Copy the site's cookies (cf_clearance & co.) and Safari's User-Agent into the JVM.
    private func handToJVM() async {
        let mine = await clearanceCookies()
        guard !mine.isEmpty else { return }
        let payload: [[String: Any]] = mine.map { c in
            var d: [String: Any] = ["name": c.name, "value": c.value, "domain": c.domain, "path": c.path,
                                    "secure": c.isSecure, "httpOnly": c.isHTTPOnly]
            if let e = c.expiresDate { d["expires"] = Int64(e.timeIntervalSince1970 * 1000) }
            return d
        }
        var args: [String: Any] = ["url": source.baseURL, "cookies": payload]
        if let ua = try? await holder.webView?.evaluateJavaScript("navigator.userAgent") as? String { args["userAgent"] = ua }
        _ = try? await MihonHost.shared.call("setCookies", args)
    }
}

@MainActor
final class WebViewHolder { weak var webView: WKWebView? }

private struct SolverWebView: UIViewRepresentable {
    let url: URL
    let store: WKWebsiteDataStore
    let holder: WebViewHolder

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = store
        let wv = WKWebView(frame: .zero, configuration: cfg)
        holder.webView = wv
        wv.load(URLRequest(url: url))
        return wv
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
