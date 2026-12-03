import UIKit

/// Builds the right request for a page (Mihon: the extension decides URL + headers; JS: URL + Referer)
/// and loads it through the shared ImagePipeline (downsampled, cached).
@MainActor
enum PageImageLoader {
    static func request(for page: SPage, source: InstalledSource?) async throws -> URLRequest {
        if let source, source.isMihon {
            return try await SourceRouter.imageRequest(source, page: page)
        }
        guard let u = URL(string: page.url) else { throw URLError(.badURL) }
        var r = URLRequest(url: u)
        if let ref = source?.baseURL, !ref.isEmpty { r.setValue(ref, forHTTPHeaderField: "Referer") }
        return r
    }

    /// Identifies a page across launches (page cache, memory lookup).
    nonisolated static func pageKey(_ page: SPage, sourceId: String?) -> String {
        "\(sourceId ?? "")|\(page.url)|\(page.pageURL ?? "")|\(page.index ?? -1)"
    }

    /// The page if it's decoded in memory already, so a view can show it on its first frame.
    static func cached(_ page: SPage, source: InstalledSource?, maxPixel: CGFloat) -> UIImage? {
        if let u = URL(string: page.url), u.isFileURL { return ImagePipeline.shared.cached(u.absoluteString, maxPixel: maxPixel) }
        return memo.object(forKey: "\(pageKey(page, sourceId: source?.id))#\(Int(maxPixel))" as NSString)
    }
    /// Page key → image (the same objects ImagePipeline holds; this only finds them without building the request).
    /// Capped by bytes: it keeps its images alive even after ImagePipeline drops them.
    private static let memo: NSCache<NSString, UIImage> = { let c = NSCache<NSString, UIImage>(); c.totalCostLimit = 96 << 20; return c }()

    static func load(_ page: SPage, source: InstalledSource?, maxPixel: CGFloat) async throws -> UIImage {
        // Downloaded chapter: read from disk, no network or source involved (offline reading).
        let key = pageKey(page, sourceId: source?.id)
        if let u = URL(string: page.url), u.isFileURL {
            let img = try await ImagePipeline.shared.image(key: u.absoluteString, maxPixel: maxPixel) { try Data(contentsOf: u) }
            if PageEdgeColors.shared.edges(key) == nil { PageEdgeColors.compute(img, key: key) }
            return img
        }
        let img = try await loadRemote(page, source: source, maxPixel: maxPixel, key: key)
        if PageEdgeColors.shared.edges(key) == nil { PageEdgeColors.compute(img, key: key) }
        memo.setObject(img, forKey: "\(key)#\(Int(maxPixel))" as NSString, cost: Int(img.size.width * img.size.height * img.scale * img.scale * 4))
        return img
    }

    private static func loadRemote(_ page: SPage, source: InstalledSource?, maxPixel: CGFloat, key: String) async throws -> UIImage {
        // Read in the last day (Mihon's chapter cache): from disk, without the network or the extension.
        if let d = await Task.detached(operation: { DiskCache.pages.data(key) }).value {
            if let img = try? await ImagePipeline.shared.image(key: "disk|\(key)", maxPixel: maxPixel, fetch: { d }) { return img }
            DiskCache.pages.remove(key)
        }
        let req = try await request(for: page, source: source)
        do {
            return try await ImagePipeline.shared.image(request: req, maxPixel: maxPixel, diskKey: key)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Some image hosts refuse the reader site as Referer (a WordPress host for Raw1001 drops the connection
            // or answers 403) but serve the image without one.
            if let bare = Self.withoutReferer(req), let img = try? await ImagePipeline.shared.image(request: bare, maxPixel: maxPixel, diskKey: key) {
                return img
            }
            // Mihon: sites behind Cloudflare (cookies + User-Agent live in the JVM) or with image interceptors
            // (descrambling, auth) only work through the extension's own client, as in Mihon.
            guard let source, source.isMihon else { throw error }
            let args: [String: Any] = ["sourceId": source.id, "pageUrl": page.pageURL ?? "", "imageUrl": page.url, "index": page.index ?? 0]
            let json = String(data: try JSONSerialization.data(withJSONObject: args), encoding: .utf8) ?? "{}"
            return try await ImagePipeline.shared.image(key: "jvm|\(source.id)|\(page.url)|\(page.pageURL ?? "")", maxPixel: maxPixel) {
                let a = (try JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
                let d = try await MihonHost.shared.bytes("image", a)
                if ImagePipeline.decodable(d) { DiskCache.pages.put(d, key) }   // the extension already unscrambled it
                return d
            }
        }
    }

    /// Raw image bytes for downloading (original quality) + file extension. Same routes as `load`: the request the
    /// source wants, then the extension's own client for Mihon sources if that fails. GigaViewer scrambled pages are
    /// unscrambled first, so the file on disk is a normal image.
    /// Sendable copy of what downloading needs from a source (SwiftData models can't cross tasks).
    struct SourceRef: Sendable { var id: String; var isMihon: Bool; var baseURL: String }

    static func data(_ page: SPage, source ref: SourceRef) async throws -> (Data, String) {
        let req: URLRequest
        if ref.isMihon {
            let r = try await MihonHost.shared.call("imageRequest", [
                "sourceId": ref.id, "pageUrl": page.pageURL ?? "", "imageUrl": page.url, "index": page.index ?? 0])
            guard let s = r["url"] as? String, let u = URL(string: s) else { throw URLError(.badURL) }
            var q = URLRequest(url: u)
            for (k, v) in r["headers"] as? [String: String] ?? [:] { q.setValue(v, forHTTPHeaderField: k) }
            req = q
        } else {
            guard let u = URL(string: page.url) else { throw URLError(.badURL) }
            var q = URLRequest(url: u)
            if !ref.baseURL.isEmpty { q.setValue(ref.baseURL, forHTTPHeaderField: "Referer") }
            req = q
        }
        var data: Data
        do {
            let (d, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw URLError(.badServerResponse) }
            guard ImagePipeline.decodable(d) else { throw URLError(.cannotDecodeContentData) }
            data = d
        } catch {
            if let bare = Self.withoutReferer(req), let (d, resp) = try? await URLSession.shared.data(for: bare),
               (resp as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false, ImagePipeline.decodable(d) {
                data = d
                return (data, Self.fileExtension(data))
            }
            guard ref.isMihon else { throw error }
            data = try await MihonHost.shared.bytes("image", ["sourceId": ref.id, "pageUrl": page.pageURL ?? "",
                                                             "imageUrl": page.url, "index": page.index ?? 0])
        }
        if req.url?.fragment == "scramble", let full = ImagePipeline.decodeFull(data), let fixed = ImagePipeline.gigaViewerDescramble(full),
           let jpg = UIImage(cgImage: fixed).jpegData(compressionQuality: 0.92) {
            return (jpg, "jpg")
        }
        return (data, Self.fileExtension(data))
    }

    /// A plainer retry of a failed image request: Safari's User-Agent instead of the extension's (Raw1001's
    /// WordPress image host answers 403 to the hard-coded "Chrome/120" agent) and no Referer when the image is
    /// on another host. nil when that would be the same request.
    nonisolated static func withoutReferer(_ req: URLRequest) -> URLRequest? {
        var r = req
        var changed = false
        if let ref = r.value(forHTTPHeaderField: "Referer"), let host = r.url?.host, URL(string: ref)?.host != host {
            r.setValue(nil, forHTTPHeaderField: "Referer"); changed = true
        }
        if r.value(forHTTPHeaderField: "User-Agent") != safariUA { r.setValue(safariUA, forHTTPHeaderField: "User-Agent"); changed = true }
        return changed ? r : nil
    }

    nonisolated static let safariUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    nonisolated static func fileExtension(_ d: Data) -> String {
        let b = [UInt8](d.prefix(12))
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if b.starts(with: [0x47, 0x49, 0x46]) { return "gif" }
        if b.count >= 12, b[0...3] == [0x52, 0x49, 0x46, 0x46], b[8...11] == [0x57, 0x45, 0x42, 0x50] { return "webp" }
        if b.count >= 12, b[4...7] == [0x66, 0x74, 0x79, 0x70] { return "avif" }
        return "jpg"
    }

    /// Warm the cache for the next pages so they are decoded before they scroll in. Fire-and-forget, best effort.
    /// Three at a time, nearest first: one-by-one could not keep up with a steady scroll on tall strips.
    /// Each call replaces the previous one (Mihon cancels loads for pages it scrolled past); at utility priority, so
    /// the page on screen (its view loads at the default priority) goes first.
    static func prefetch(_ pages: ArraySlice<SPage>, source: InstalledSource?, maxPixel: CGFloat) {
        let pages = Array(pages)
        prefetchLanes.forEach { $0.cancel() }
        prefetchLanes = (0..<min(3, pages.count)).map { lane in
            Task(priority: .utility) { @MainActor in
                for i in stride(from: lane, to: pages.count, by: 3) {
                    if Task.isCancelled { return }
                    _ = try? await load(pages[i], source: source, maxPixel: maxPixel)
                }
            }
        }
    }
    private static var prefetchLanes: [Task<Void, Never>] = []
}
