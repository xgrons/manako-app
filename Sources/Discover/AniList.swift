import Foundation
import CryptoKit

/// AniList's public GraphQL API (https://graphql.anilist.co, no account needed): Discover lists, title lookups,
/// alternative titles, scores, tags and recommendations (Kenmei-style ideas K1–K4). Answers are cached on disk
/// for a day, so browsing stays well under AniList's rate limit.
nonisolated enum AniList {
    struct Title: Codable, Hashable, Sendable { var romaji: String?; var english: String?; var native: String? }
    struct Cover: Codable, Hashable, Sendable { var large: String?; var color: String? }
    struct Tag: Codable, Hashable, Sendable { var name: String; var rank: Int?; var isMediaSpoiler: Bool? }
    struct Recommendation: Codable, Hashable, Sendable { var mediaRecommendation: Media? }
    struct RecNodes: Codable, Hashable, Sendable { var nodes: [Recommendation] }

    final class Media: Codable, Hashable, Identifiable, @unchecked Sendable {
        var id: Int
        var title: Title
        var synonyms: [String]?
        var coverImage: Cover?
        var averageScore: Int?
        var popularity: Int?
        var status: String?
        var chapters: Int?
        var countryOfOrigin: String?
        var genres: [String]?
        var tags: [Tag]?
        var description: String?
        var recommendations: RecNodes?

        static func == (a: Media, b: Media) -> Bool { a.id == b.id }
        func hash(into h: inout Hasher) { h.combine(id) }

        /// English name if there is one, else romaji, else native.
        var displayTitle: String { title.english ?? title.romaji ?? title.native ?? "?" }
        /// Every name it goes by, display title first, without duplicates.
        var allTitles: [String] {
            var seen = Set<String>(), out: [String] = []
            for t in [title.english, title.romaji, title.native] + (synonyms ?? []).map(Optional.some) {
                guard let t, !t.isEmpty, seen.insert(t.lowercased()).inserted else { continue }
                out.append(t)
            }
            return out
        }
        var plainDescription: String {
            (description ?? "").replacingOccurrences(of: "<br>", with: "\n")
                .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var kind: String {
            switch countryOfOrigin { case "KR": "Manhwa"; case "CN", "TW": "Manhua"; default: "Manga" }
        }
        var similar: [Media] { recommendations?.nodes.compactMap(\.mediaRecommendation) ?? [] }
    }

    enum Country: String, CaseIterable, Identifiable, Hashable, Sendable {
        case manhwa = "KR", manga = "JP", manhua = "CN", all = ""
        var id: String { rawValue }
        var label: String { switch self { case .manhwa: "Manhwa"; case .manga: "Manga"; case .manhua: "Manhua"; case .all: "All" } }
    }

    enum List: String, CaseIterable, Identifiable, Hashable, Sendable {
        case trending, popular, topRated, new
        var id: String { rawValue }
        var label: String {
            switch self { case .trending: "Trending now"; case .popular: "Popular releasing"; case .topRated: "Highest rated"; case .new: "New releases" }
        }
        /// GraphQL arguments for the list.
        var args: String {
            switch self {
            case .trending: "sort: [TRENDING_DESC]"
            case .popular: "sort: [POPULARITY_DESC], status: RELEASING"
            case .topRated: "sort: [SCORE_DESC], popularity_greater: 3000"
            case .new: "sort: [START_DATE_DESC], status: RELEASING, popularity_greater: 300"
            }
        }
    }

    private static let card = "id title { romaji english native } synonyms coverImage { large color } averageScore popularity status chapters countryOfOrigin"
    private static let full = card + """
     genres tags { name rank isMediaSpoiler } description(asHtml: false) \
    recommendations(perPage: 12, sort: [RATING_DESC]) { nodes { mediaRecommendation { \(card) } } }
    """

    private struct PageData: Decodable { struct P: Decodable { var media: [Media] }; var Page: P }
    private struct OneData: Decodable { var Media: Media? }
    private struct Envelope<T: Decodable>: Decodable { var data: T? }

    // MARK: Calls

    static func list(_ l: List, country: Country, adult: Bool = false, page: Int = 1) async throws -> [Media] {
        let c = country == .all ? "" : ", countryOfOrigin: \(country.rawValue)"
        let q = "query { Page(page: \(page), perPage: 30) { media(type: MANGA, \(l.args)\(c)\(adult ? "" : ", isAdult: false")) { \(card) } } }"
        let d: PageData = try await run(q, ttl: 6 * 3600)
        return d.Page.media
    }

    /// Best matches for a title (any of its names).
    static func search(_ text: String, limit: Int = 5) async throws -> [Media] {
        let s = text.replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "\"", with: "\\\"")
        let q = "query { Page(perPage: \(limit)) { media(search: \"\(s)\", type: MANGA) { \(card) } } }"
        let d: PageData = try await run(q, ttl: 7 * 86400)
        return d.Page.media
    }

    /// Letters and digits only, lowercased (curly quotes, punctuation and spaces don't decide a match).
    static func normalized(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// Does `name` carry the same title as `query`? Exact after normalising, or one contains the other and covers at
    /// least 70 % of it ("Return of the Mount Hua Sect" vs "Return of the Mount Hua Sect (Remake)"), never a short
    /// fragment ("The Reaper" for "Reaper of the Drifting Moon").
    static func sameTitle(_ name: String, _ query: String) -> Bool {
        let n = normalized(name), q = normalized(query)
        guard !n.isEmpty, !q.isEmpty else { return false }
        if n == q { return true }
        let (short, long) = n.count < q.count ? (n, q) : (q, n)
        return short.count >= 6 && long.contains(short) && Double(short.count) >= Double(long.count) * 0.7
    }

    /// The entry that really carries this name: an exact name match first, else a close one, else nil.
    static func bestMatch(_ title: String) async -> Media? {
        let query = title.replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "‘", with: "'")
        guard let hits = try? await search(query, limit: 6) else { return nil }
        let q = normalized(query)
        return hits.first { $0.allTitles.contains { normalized($0) == q } } ?? hits.first { $0.allTitles.contains { sameTitle($0, query) } }
    }

    /// Full details: tags, description and similar series.
    static func media(_ id: Int) async throws -> Media? {
        let d: OneData = try await run("query { Media(id: \(id), type: MANGA) { \(full) } }", ttl: 86400)
        return d.Media
    }

    // MARK: Transport + cache

    private static let cacheDir: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("anilist", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private static func run<T: Decodable>(_ query: String, ttl: TimeInterval) async throws -> T {
        let name = SHA256.hash(data: Data(query.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let file = cacheDir.appendingPathComponent(name + ".json")
        if let attrs = try? FileManager.default.attributesOfItem(atPath: file.path), let date = attrs[.modificationDate] as? Date,
           Date().timeIntervalSince(date) < ttl, let data = try? Data(contentsOf: file),
           let v = try? JSONDecoder().decode(Envelope<T>.self, from: data).data {
            return v
        }
        var req = URLRequest(url: URL(string: "https://graphql.anilist.co")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["query": query])
        req.timeoutInterval = 20
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode == 429 { throw URLError(.resourceUnavailable) }
        guard let v = try JSONDecoder().decode(Envelope<T>.self, from: data).data else { throw URLError(.cannotParseResponse) }
        try? data.write(to: file, options: .atomic)
        return v
    }
}
