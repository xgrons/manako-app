import SwiftUI
import ImageIO
import UIKit

/// Minimal image pipeline: URLSession + memory cache + ImageIO downsampling.
/// Decoded memory scales with pixel size, so tall webtoon pages are always downsampled
/// to the display width (WWDC18 #219). Replace with Nuke if it grows.
actor ImagePipeline {
    static let shared = ImagePipeline()

    /// NSCache is thread-safe; read without the actor so views can show an image already in memory on their first
    /// frame instead of a placeholder (see `cached`).
    nonisolated(unsafe) private let cache = NSCache<NSString, UIImage>()
    private var inflight: [String: Task<UIImage, Error>] = [:]
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.urlCache = URLCache(memoryCapacity: 32 << 20, diskCapacity: 512 << 20)
        cfg.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: cfg)
    }()

    init() { cache.totalCostLimit = 192 << 20 }

    /// The image if it's decoded in memory already (no waiting): `url` as passed to `image(url:)`, or a `key`.
    nonisolated func cached(_ urlOrKey: String, maxPixel: CGFloat) -> UIImage? {
        cache.object(forKey: "\(urlOrKey)#\(Int(maxPixel))" as NSString)
    }

    func image(url: URL, referer: String?, maxPixel: CGFloat) async throws -> UIImage {
        var req = URLRequest(url: url)
        if let referer { req.setValue(referer, forHTTPHeaderField: "Referer") }
        return try await image(request: req, maxPixel: maxPixel)
    }

    /// `diskKey`: also keep the downloaded bytes in `DiskCache.pages` under this key (reader pages).
    func image(request: URLRequest, maxPixel: CGFloat, diskKey: String? = nil) async throws -> UIImage {
        guard let url = request.url else { throw URLError(.badURL) }
        let key = "\(url.absoluteString)#\(Int(maxPixel))" as NSString
        if let img = cache.object(forKey: key) { return img }
        if let t = inflight[key as String] { return try await t.value }

        // Detached: a plain Task would decode on this actor, one image at a time, and make cache hits for
        // pages already in memory wait behind every decode.
        let isCover = maxPixel <= 600
        // Inherit the caller's priority: the page on screen loads ahead of prefetches (Mihon loads the page being
        // read first).
        let task = Task.detached(priority: Task.currentPriority) { [session] () throws -> UIImage in
            var data: Data
            // Covers come from disk when we have them (Mihon's CoverCache): no download or wait on reopening the
            // app. Copies older than a week are refreshed in the background for next time.
            if isCover, let url = request.url, let saved = Self.savedCoverFile(for: url) {
                if saved.age > 7 * 86400 { Self.refreshCover(request, session: session) }
                if let img = Self.downsample(data: saved.data, maxPixel: maxPixel) { return img }
            }
            do {
                let (d, resp) = try await session.data(for: request)
                if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw URLError(.badServerResponse) }
                guard Self.decodable(d) else { throw URLError(.cannotDecodeContentData) }   // e.g. a Cloudflare HTML page
                data = d
                if isCover, let url = request.url { Self.saveCover(d, for: url) }
                if let diskKey, request.url?.fragment != "scramble" { DiskCache.pages.put(d, diskKey) }
            } catch {
                // Offline: the last copy of this cover we saw.
                if let url = request.url, let d = Self.savedCover(for: url) {
                    data = d
                } else {
                    // Covers of Mihon sources that need the extension's headers/cookies: fetch through its client.
                    guard let url = request.url, let sid = MihonCoverRoutes.shared.sourceId(for: url) else { throw error }
                    data = try await MihonHost.shared.bytes("cover", ["sourceId": sid, "url": url.absoluteString])
                    if maxPixel <= 600 { Self.saveCover(data, for: url) }
                }
            }
            // GigaViewer sources (Shonen Jump+, Tonari no Young Jump, Comic Days…) mark scrambled pages with "#scramble";
            // in Mihon the extension's interceptor unscrambles them, but we download natively, so do it here.
            if request.url?.fragment == "scramble", let full = Self.decodeFull(data), let fixed = Self.gigaViewerDescramble(full),
               let img = Self.downsample(cgImage: fixed, maxPixel: maxPixel) {
                return img
            }
            guard let img = Self.downsample(data: data, maxPixel: maxPixel) else { throw URLError(.cannotDecodeContentData) }
            return img
        }
        inflight[key as String] = task
        defer { inflight[key as String] = nil }
        let img = try await task.value
        cache.setObject(img, forKey: key, cost: Int(img.size.width * img.size.height * img.scale * img.scale * 4))
        return img
    }

    /// Decode + cache bytes fetched some other way (Mihon extension client), keyed like `image(request:)`.
    func image(key: String, maxPixel: CGFloat, fetch: @escaping @Sendable () async throws -> Data) async throws -> UIImage {
        let k = "\(key)#\(Int(maxPixel))" as NSString
        if let img = cache.object(forKey: k) { return img }
        let data = try await fetch()
        let img = try await Task.detached(priority: .userInitiated) { () throws -> UIImage in
            guard let img = Self.downsample(data: data, maxPixel: maxPixel) else { throw URLError(.cannotDecodeContentData) }
            return img
        }.value
        cache.setObject(img, forKey: k, cost: Int(img.size.width * img.size.height * img.scale * img.scale * 4))
        return img
    }

    /// Covers (≤ 600 px requests) are kept on disk so the library still shows them offline.
    nonisolated private static var coverDir: URL {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    nonisolated static func saveCover(_ data: Data, for url: URL) {
        try? data.write(to: coverDir.appendingPathComponent(DownloadStore.hash(url.absoluteString)), options: .atomic)
    }
    nonisolated static func savedCover(for url: URL) -> Data? {
        try? Data(contentsOf: coverDir.appendingPathComponent(DownloadStore.hash(url.absoluteString)))
    }
    /// The saved cover and its age in seconds.
    nonisolated static func savedCoverFile(for url: URL) -> (data: Data, age: TimeInterval)? {
        let f = coverDir.appendingPathComponent(DownloadStore.hash(url.absoluteString))
        guard let d = try? Data(contentsOf: f), !d.isEmpty else { return nil }
        let date = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        return (d, -date.timeIntervalSinceNow)
    }
    /// Downloads the cover again and replaces the saved copy if it worked (shown next time).
    nonisolated static func refreshCover(_ request: URLRequest, session: URLSession) {
        Task.detached(priority: .background) {
            guard let url = request.url, let (d, resp) = try? await session.data(for: request),
                  (resp as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false, decodable(d) else { return }
            saveCover(d, for: url)
        }
    }

    nonisolated static func decodable(_ data: Data) -> Bool {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceGetCount(src) > 0 && CGImageSourceGetType(src) != nil
    }

    nonisolated static func decodeFull(_ data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    /// GigaViewer: the page is cut into a 4×4 grid of cells (sizes rounded down to multiples of 8 px) and the grid is
    /// transposed; the right/bottom remainder is left in place. Undo by transposing back.
    nonisolated static func gigaViewerDescramble(_ img: CGImage) -> CGImage? {
        let w = img.width, h = img.height, d = 4, m = 8
        let cw = (w / (d * m)) * m, ch = (h / (d * m)) * m
        guard cw > 0, ch > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        // CGContext is bottom-left origin; flip so rects below are top-left like the source algorithm.
        ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)
        func drawTopLeft(_ cg: CGImage, at r: CGRect) {
            ctx.saveGState(); ctx.translateBy(x: r.minX, y: r.maxY); ctx.scaleBy(x: 1, y: -1)
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: r.width, height: r.height)); ctx.restoreGState()
        }
        drawTopLeft(img, at: CGRect(x: 0, y: 0, width: w, height: h))
        for e in 0..<(d * d) {
            let sx = e % d * cw, sy = e / d * ch
            let t = e % d * d + e / d
            let dx = t % d * cw, dy = t / d * ch
            guard let cell = img.cropping(to: CGRect(x: sx, y: sy, width: cw, height: ch)) else { continue }
            drawTopLeft(cell, at: CGRect(x: dx, y: dy, width: cw, height: ch))
        }
        return ctx.makeImage()
    }

    /// Downsample an already-decoded image (width fits `maxPixel`).
    nonisolated static func downsample(cgImage: CGImage, maxPixel: CGFloat) -> UIImage? {
        let scale = min(1, maxPixel / CGFloat(cgImage.width))
        if scale >= 1 { return UIImage(cgImage: cgImage) }
        let w = Int(CGFloat(cgImage.width) * scale), h = Int(CGFloat(cgImage.height) * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage().map { UIImage(cgImage: $0) }
    }

    /// Downsample so the *width* fits `maxPixel` (webtoon strips keep their full height ratio).
    nonisolated static func downsample(data: Data, maxPixel: CGFloat) -> UIImage? {
        let opts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithData(data as CFData, opts),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? CGFloat,
              let h = props[kCGImagePropertyPixelHeight] as? CGFloat, w > 0
        else { return nil }
        // Thumbnail API limits the *longest* side, so convert a width budget into a long-side budget.
        let scale = min(1, maxPixel / w)
        let longSide = max(w, h) * scale
        let thumbOpts = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, longSide),
        ] as CFDictionary
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// SwiftUI view for a remote image with a placeholder and retry.
struct RemoteImage: View {
    let url: String?
    var referer: String?
    var maxPixel: CGFloat = 400
    var contentMode: ContentMode = .fill

    @State private var image: UIImage?
    @State private var failed = false

    init(url: String?, referer: String? = nil, maxPixel: CGFloat = 400, contentMode: ContentMode = .fill) {
        self.url = url; self.referer = referer; self.maxPixel = maxPixel; self.contentMode = contentMode
        // Already in memory: show it on the first frame (no grey flash when scrolling back or switching tabs).
        _image = State(initialValue: url.flatMap { ImagePipeline.shared.cached($0, maxPixel: maxPixel) })
    }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
            } else {
                Rectangle().fill(Theme.placeholder)
                    .overlay {
                        if failed {
                            Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.secondary)
                        }
                    }
            }
        }
        .task(id: url) { await load() }
    }

    private func load() async {
        guard let s = url, let u = URL(string: s) else { failed = true; return }
        do {
            if image == nil, let hit = ImagePipeline.shared.cached(s, maxPixel: maxPixel) { image = hit; failed = false; return }
            image = try await ImagePipeline.shared.image(url: u, referer: referer, maxPixel: maxPixel)
            failed = false
        } catch is CancellationError {
        } catch {
            failed = true
        }
    }
}
