import Foundation
import SwiftData

/// The single `SourceEngine` boundary (plan §3): screens and the reader call this, and it
/// dispatches to the JS engine (HikariManga scrapers) or the embedded JVM (Mihon extensions).
@MainActor
enum SourceRouter {
    static func home(_ src: InstalledSource, latest: Bool, page: Int, context: ModelContext) async throws -> PagedResult<SMangaItem> {
        if src.isMihon {
            let env: MihonList<SMangaItem> = try await mihon(src, latest ? "latest" : "popular", ["page": page], context: context)
            MihonCoverRoutes.shared.register(env.data.map(\.cover), sourceId: src.id)
            return PagedResult(items: env.data, hasNext: env.hasNext ?? false)
        }
        return try await JSSourceEngine.shared.home(src, query: latest ? "latest" : "popular", page: page)
    }

    static func search(_ src: InstalledSource, query: String, page: Int, filters: [SourceFilter]? = nil, context: ModelContext) async throws -> PagedResult<SMangaItem> {
        if src.isMihon {
            var args: [String: Any] = ["query": query, "page": page]
            if let filters { args["filters"] = SourceFilter.states(filters) }
            let env: MihonList<SMangaItem> = try await mihon(src, "search", args, context: context)
            MihonCoverRoutes.shared.register(env.data.map(\.cover), sourceId: src.id)
            return PagedResult(items: env.data, hasNext: env.hasNext ?? false)
        }
        return try await JSSourceEngine.shared.search(src, query: query, page: page)
    }

    /// Details + chapters together (Mihon lib 1.6 `getMangaUpdate` returns both in one call).
    static func update(_ src: InstalledSource, url: String, title: String, memo: String? = nil, details: Bool = true,
                       context: ModelContext) async throws -> (SMangaDetails?, [SChapter]) {
        if src.isMihon {
            var args: [String: Any] = ["url": url, "title": title, "details": details]
            if let memo { args["memo"] = memo }
            let up: MihonUpdate = try await mihon(src, "update", args, context: context)
            guard details else { return (nil, up.chapters) }
            MihonCoverRoutes.shared.register([up.details.cover], sourceId: src.id)
            return (up.details, up.chapters)
        }
        let d = details ? try await JSSourceEngine.shared.details(src, url: url) : nil
        let c = try await JSSourceEngine.shared.chapters(src, url: url)
        return (d, c)
    }

    /// The extension's filters with their default states (Mihon sources only; JS sources have none).
    static func filters(_ src: InstalledSource, context: ModelContext) async throws -> [SourceFilter] {
        guard src.isMihon else { return [] }
        let r: SourceFilterList = try await mihon(src, "filters", [:], context: context)
        return r.data
    }

    /// The extension's settings (empty when it has none).
    static func preferences(_ src: InstalledSource, context: ModelContext) async throws -> [SourcePreference] {
        guard src.isMihon else { return [] }
        let r: SourcePreferenceList = try await mihon(src, "preferences", [:], context: context)
        return r.data
    }

    /// Changes one setting; returns the settings as they are afterwards (the extension may refuse a value).
    static func setPreference(_ src: InstalledSource, index: Int, value: Any, context: ModelContext) async throws -> [SourcePreference] {
        let r: SourcePreferenceList = try await mihon(src, "setPreference", ["index": index, "value": value], context: context)
        return r.data
    }

    /// Page lists are kept for an hour (Mihon's ChapterCache): reopening a chapter starts without asking the source.
    static func pages(_ src: InstalledSource, chapterURL: String, memo: String? = nil, context: ModelContext) async throws -> [SPage] {
        let key = "\(src.id)|\(chapterURL)"
        if let cached = await Task.detached(operation: { Self.cachedPages(key) }).value { return cached }
        let pages = try await fetchPages(src, chapterURL: chapterURL, memo: memo, context: context)
        if !pages.isEmpty { Task.detached(priority: .utility) { Self.storePages(pages, key) } }
        return pages
    }

    nonisolated private static func cachedPages(_ key: String) -> [SPage]? {
        guard let d = DiskCache.pageLists.data(key),
              let rows = (try? JSONSerialization.jsonObject(with: d)) as? [[String: Any]], !rows.isEmpty else { return nil }
        return rows.map { SPage(url: $0["u"] as? String ?? "", pageURL: $0["p"] as? String, index: $0["i"] as? Int) }
    }
    nonisolated private static func storePages(_ pages: [SPage], _ key: String) {
        let rows: [[String: Any]] = pages.map { p in
            var r: [String: Any] = ["u": p.url]
            if let x = p.pageURL { r["p"] = x }
            if let i = p.index { r["i"] = i }
            return r
        }
        if let d = try? JSONSerialization.data(withJSONObject: rows) { DiskCache.pageLists.put(d, key) }
    }

    private static func fetchPages(_ src: InstalledSource, chapterURL: String, memo: String?, context: ModelContext) async throws -> [SPage] {
        if src.isMihon {
            var args: [String: Any] = ["url": chapterURL]
            if let memo { args["memo"] = memo }
            let env: MihonList<MihonPage> = try await mihon(src, "pages", args, context: context)
            return env.data.map { SPage(url: $0.imageUrl ?? "", pageURL: $0.url, index: $0.index) }
        }
        return try await JSSourceEngine.shared.pages(src, url: chapterURL)
    }

    /// For Mihon pages: ask the extension for the exact image request (URL + headers), then fetch natively.
    static func imageRequest(_ src: InstalledSource, page: SPage) async throws -> URLRequest {
        let r = try await MihonHost.shared.call("imageRequest", [
            "sourceId": src.id, "pageUrl": page.pageURL ?? "", "imageUrl": page.url, "index": page.index ?? 0])
        guard let s = r["url"] as? String, let u = URL(string: s) else { throw URLError(.badURL) }
        var req = URLRequest(url: u)
        for (k, v) in r["headers"] as? [String: String] ?? [:] { req.setValue(v, forHTTPHeaderField: k) }
        return req
    }

    private static func mihon<T: Decodable & Sendable>(_ src: InstalledSource, _ op: String, _ args: [String: Any], context: ModelContext) async throws -> T {
        do {
            try await ExtensionManager.shared.ensureLoaded(src, context: context)
            var a = args; a["sourceId"] = src.id
            // Parsed and decoded off the main thread: a chapter list reply can be hundreds of KB.
            return try await MihonHost.shared.callDecoded(op, a, as: T.self)
        } catch MihonHost.HostError.bridge(let msg, let cf) {
            if cf { throw SourceError.cloudflare(sourceId: src.id) }
            throw SourceError.scraper(msg)
        } catch let e as DecodingError {
            throw SourceError.decoding(String(describing: e).prefix(300).description)
        }
    }
}

nonisolated private struct MihonList<T: Decodable & Sendable>: Decodable, Sendable {
    var data: [T]
    var hasNext: Bool?
}

nonisolated private struct MihonUpdate: Decodable, Sendable {
    var details: SMangaDetails
    var chapters: [SChapter]
}

nonisolated private struct MihonPage: Decodable, Sendable {
    var index: Int
    var url: String?
    var imageUrl: String?
}

/// Which Mihon source a cover host belongs to, so covers the app can't download directly (Cloudflare, required
/// headers) can be fetched through that extension's HTTP client instead. Persisted: library covers load at launch.
nonisolated final class MihonCoverRoutes: @unchecked Sendable {
    static let shared = MihonCoverRoutes()
    private let lock = NSLock()
    private var hosts: [String: String] = (UserDefaults.standard.dictionary(forKey: "mihonCoverHosts") as? [String: String]) ?? [:]

    func register(_ urls: [String?], sourceId: String) {
        let new = Set(urls.compactMap { $0.flatMap(URL.init(string:))?.host() })
        lock.lock(); defer { lock.unlock() }
        var changed = false
        for h in new where hosts[h] != sourceId { hosts[h] = sourceId; changed = true }
        if changed { UserDefaults.standard.set(hosts, forKey: "mihonCoverHosts") }
    }

    func sourceId(for url: URL) -> String? {
        guard let h = url.host() else { return nil }
        lock.lock(); defer { lock.unlock() }
        return hosts[h]
    }
}

