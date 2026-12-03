import Foundation

/// Results returned by a JS scraper. Field names are tolerant (several aliases) because
/// HikariManga's real scrapers aren't extracted yet; tighten once the corpus is in hand.
nonisolated struct SMangaItem: Decodable, Hashable, Sendable, Identifiable {
    var title: String
    var url: String
    var cover: String?
    /// Mihon extensions-lib 1.6 per-title data; must be handed back on later calls.
    var memo: String?
    var id: String { url }

    enum K: String, CodingKey { case title, name, url, link, href, cover, thumbnail, image, img, coverUrl, memo }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        title = try c.firstString(.title, .name) ?? "Untitled"
        guard let u = try c.firstString(.url, .link, .href) else {
            throw DecodingError.keyNotFound(K.url, .init(codingPath: c.codingPath, debugDescription: "item has no url"))
        }
        url = u
        cover = try c.firstString(.cover, .thumbnail, .image, .img, .coverUrl)
        memo = try? c.decodeIfPresent(String.self, forKey: .memo)
    }
}

nonisolated struct SMangaDetails: Decodable, Sendable {
    var title: String?
    var cover: String?
    var author: String?
    var artist: String?
    var description: String?
    var status: String?
    var genres: [String]
    var memo: String?

    enum K: String, CodingKey { case title, name, cover, thumbnail, image, author, authors, artist, description, summary, synopsis, status, genres, genre, tags, memo }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        title = try c.firstString(.title, .name)
        cover = try c.firstString(.cover, .thumbnail, .image)
        author = try c.firstString(.author, .authors)
        artist = try c.firstString(.artist)
        description = try c.firstString(.description, .summary, .synopsis)
        status = try c.firstString(.status)
        genres = (try? c.decode([String].self, forKey: .genres))
            ?? (try? c.decode([String].self, forKey: .tags))
            ?? (try? c.decode(String.self, forKey: .genre))?.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            ?? []
        memo = try? c.decodeIfPresent(String.self, forKey: .memo)
    }
}

nonisolated struct SChapter: Decodable, Hashable, Sendable, Identifiable {
    var name: String
    var url: String
    var number: Double?
    var date: Date?
    var scanlator: String?
    var memo: String?
    var id: String { url }

    enum K: String, CodingKey { case name, title, url, link, href, number, chapter, chapterNumber, date, uploadDate, time, scanlator, group, memo }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        name = try c.firstString(.name, .title) ?? "Chapter"
        guard let u = try c.firstString(.url, .link, .href) else {
            throw DecodingError.keyNotFound(K.url, .init(codingPath: c.codingPath, debugDescription: "chapter has no url"))
        }
        url = u
        number = c.flexibleDouble(.number, .chapter, .chapterNumber) ?? SChapter.parseNumber(from: name)
        date = c.flexibleDate(.date, .uploadDate, .time)
        scanlator = try c.firstString(.scanlator, .group)
        memo = try? c.decodeIfPresent(String.self, forKey: .memo)
    }

    static func parseNumber(from s: String) -> Double? {
        guard let r = s.range(of: #"(\d+(\.\d+)?)"#, options: .regularExpression) else { return nil }
        return Double(s[r])
    }
}

nonisolated struct SPage: Decodable, Hashable, Sendable {
    /// Image URL (JS sources) or the extension's imageUrl (Mihon; may be relative/empty).
    var url: String
    /// Mihon only: the page's own URL and index, needed to resolve the image request.
    var pageURL: String? = nil
    var index: Int? = nil
    enum K: String, CodingKey { case url, src, image, img }
    init(url: String, pageURL: String? = nil, index: Int? = nil) { self.url = url; self.pageURL = pageURL; self.index = index }
    init(from d: Decoder) throws {
        // Accept either a bare string or an object.
        if let s = try? d.singleValueContainer().decode(String.self) { url = s; return }
        let c = try d.container(keyedBy: K.self)
        url = try c.firstString(.url, .src, .image, .img) ?? ""
    }
}

/// Envelope `{ success, data, error, hasNext }` from the HikariManga contract.
struct ScraperEnvelope<T: Decodable>: Decodable {
    var success: Bool
    var data: T?
    var error: String?
    var hasNext: Bool?
    var statusCode: Int?
    var isCloudflare: Bool?
}

struct PagedResult<T: Sendable>: Sendable {
    var items: [T]
    var hasNext: Bool
}

// MARK: - Decoding helpers

nonisolated extension KeyedDecodingContainer {
    func firstString(_ keys: Key...) throws -> String? {
        for k in keys {
            if let s = try? decodeIfPresent(String.self, forKey: k), !s.isEmpty { return s }
            if let a = try? decodeIfPresent([String].self, forKey: k), !a.isEmpty { return a.joined(separator: ", ") }
        }
        return nil
    }

    func flexibleDouble(_ keys: Key...) -> Double? {
        for k in keys {
            if let d = try? decodeIfPresent(Double.self, forKey: k) { return d }
            if let s = try? decodeIfPresent(String.self, forKey: k), let d = Double(s) { return d }
        }
        return nil
    }

    func flexibleDate(_ keys: Key...) -> Date? {
        for k in keys {
            if let ms = try? decodeIfPresent(Double.self, forKey: k) {
                return Date(timeIntervalSince1970: ms > 1e11 ? ms / 1000 : ms)
            }
            if let s = try? decodeIfPresent(String.self, forKey: k) {
                if let d = ISO8601DateFormatter.flexible.date(from: s) { return d }
                if let d = ISO8601DateFormatter().date(from: s) { return d }
            }
        }
        return nil
    }
}

nonisolated extension ISO8601DateFormatter {
    nonisolated(unsafe) static let flexible: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}
