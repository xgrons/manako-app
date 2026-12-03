import Foundation
import SwiftData

/// A title known to the app (browsed, opened, or in the library).
/// Identity is `sourceId + url`, matching how HikariManga and Mihon key manga.
@Model
final class Manga {
    @Attribute(.unique) var key: String
    var sourceId: String
    var url: String
    var title: String
    var coverURL: String?
    /// Cover the user picked from a page (file name in `Manga.customCoverDir`); updates never replace it.
    var customCover: String?
    /// What to show: the picked cover, else the source's.
    var shownCover: String? {
        customCover.map { Manga.customCoverDir.appendingPathComponent($0).absoluteString } ?? coverURL
    }
    nonisolated static var customCoverDir: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("customcovers", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    var author: String?
    var artist: String?
    var summary: String?
    var status: String?
    var genres: [String]
    var inLibrary: Bool
    var dateAdded: Date?
    var lastUpdateCheck: Date?
    /// Per-series translation override (nil = auto-detect). See plan §2.
    var sourceLanguage: String?
    /// Mihon extensions-lib 1.6 `SManga.memo` (JSON string), round-tripped to the extension.
    var memo: String?
    /// Per-series reading mode override (`ReadingMode.rawValue`); nil = default.
    var readingMode: String?
    /// AniList entry for score, tags and similar series: nil = not looked up yet, -1 = no match / turned off.
    var anilistId: Int?
    /// Time spent in the reader on this title, in seconds (Statistics).
    var readSeconds: Double = 0
    /// `MangaCategory.id`s this title is in; none = the Default category.
    var categoryIDs: [String] = []
    /// Smart update (Mihon's fetch interval): usual days between chapters (0 = not worked out yet) and when the
    /// next chapter is expected. Library updates skip titles that aren't due. Set by `updateSchedule()`.
    var fetchInterval: Int = 0
    var nextUpdate: Date?
    /// Translation glossary, one `original = translation` per line (see `Glossary`).
    var glossary: String?
    /// Merge sources (TachiyomiSY): keys of the titles merged into this one, in priority order (this title first,
    /// then these). Set on the title shown in the library.
    var mergedKeys: [String] = []
    /// On a merged-in title: the key of the title it belongs to. Hidden from the library; still updated with it.
    var mergedInto: String?
    /// Chapter list sort ("number", "date", "source" + "-asc"/"-desc") and display ("name", "number");
    /// nil = the default set in the chapter menu.
    var chapterSort: String?
    /// Title, author, artist, status or description edited by hand: updates leave them alone.
    var infoEdited: Bool = false
    var chapterDisplay: String?
    /// Newest `Chapter.lastRead` of this title (History reads this instead of scanning every chapter).
    var lastReadAt: Date?

    @Relationship(deleteRule: .cascade, inverse: \Chapter.manga)
    var chapters: [Chapter] = []

    init(sourceId: String, url: String, title: String, coverURL: String? = nil) {
        self.key = Manga.makeKey(sourceId: sourceId, url: url)
        self.sourceId = sourceId
        self.url = url
        self.title = title
        self.coverURL = coverURL
        self.genres = []
        self.inLibrary = false
    }

    static func makeKey(sourceId: String, url: String) -> String { "\(sourceId)|\(url)" }

    /// Works out `fetchInterval` and `nextUpdate` from the chapter dates, like Mihon: the average gap between the
    /// latest (up to 10) distinct upload days, 1–28 days, else fetch days, else 7. The next update is the latest
    /// chapter plus that interval, moved on by whole intervals while it's in the past (a title on hiatus is
    /// checked once per interval, not on every refresh).
    func updateSchedule(now: Date = .now) {
        let cal = Calendar.current
        func days(_ dates: [Date]) -> [Date] {
            Array(Set(dates.map { cal.startOfDay(for: $0) })).sorted(by: >).prefix(10).map { $0 }
        }
        var d = days(chapters.compactMap(\.uploadDate).filter { $0 <= now.addingTimeInterval(86400) })
        if d.count < 3 { d = days(chapters.map(\.dateFetched)) }
        let interval: Int
        if d.count >= 3, let newest = d.first, let oldest = d.last {
            let span = newest.timeIntervalSince(oldest) / 86400
            interval = min(28, max(1, Int((span / Double(d.count - 1)).rounded())))
        } else {
            interval = 7
        }
        fetchInterval = interval
        let latest = chapters.compactMap { $0.uploadDate ?? $0.dateFetched }.filter { $0 <= now.addingTimeInterval(86400) }.max() ?? now
        var next = cal.startOfDay(for: latest).addingTimeInterval(Double(interval) * 86400)
        if next < now {
            let behind = now.timeIntervalSince(next) / (Double(interval) * 86400)
            next = next.addingTimeInterval(Double(interval) * 86400 * behind.rounded(.up))
        }
        nextUpdate = next
    }

    var sortedChapters: [Chapter] {
        chapters.sorted { ($0.number ?? 0, $0.dateFetched) > ($1.number ?? 0, $1.dateFetched) }
    }

    var unreadCount: Int { chapters.filter { !$0.read }.count }

    /// Which group's release to show when several translate the same chapter (MangaDex, Atsumaru…):
    /// nil = automatic, `Manga.allScanlators` = show every release, else a scanlator name.
    var scanlatorPref: String?
    static let allScanlators = "*"

    /// Scanlators with how many chapters each has, most first.
    var scanlators: [(name: String, count: Int)] {
        Dictionary(grouping: chapters.compactMap { $0.scanlator?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }, by: { $0 })
            .map { ($0.key, $0.value.count) }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
    }

    /// The titles merged into this one, in priority order.
    var mergedTitles: [Manga] {
        guard !mergedKeys.isEmpty, let ctx = modelContext else { return [] }
        return mergedKeys.compactMap { k in try? ctx.fetch(FetchDescriptor<Manga>(predicate: #Predicate { $0.key == k })).first }
    }

    /// The chapter list to read from: `visibleChapters`, or for a merged title one chapter per number across all its
    /// sources (newest first). Per number: a chapter you've started, else the first source in priority order that has
    /// it, so a chapter missing on one source comes from another.
    var readingChapters: [Chapter] {
        let others = mergedTitles
        guard !others.isEmpty else { return visibleChapters }
        var byNumber: [Double: Chapter] = [:]
        var unnumbered: [Chapter] = []
        for (i, m) in ([self] + others).enumerated() {
            for c in m.visibleChapters {
                guard let n = c.number, n >= 0 else { if i == 0 { unnumbered.append(c) }; continue }
                if let have = byNumber[n] {
                    let started = { (x: Chapter) in x.read || x.lastPageRead > 0 }
                    if !started(have) && started(c) { byNumber[n] = c }
                } else {
                    byNumber[n] = c
                }
            }
        }
        return (Array(byNumber.values) + unnumbered).sorted { ($0.number ?? -1, $0.dateFetched) > ($1.number ?? -1, $1.dateFetched) }
    }

    /// `sortedChapters` with one release per chapter number. Per number: one you've started reading, else the
    /// preferred group, else the group with the most chapters (so the series reads in one consistent translation).
    var visibleChapters: [Chapter] {
        let all = sortedChapters
        guard scanlatorPref != Self.allScanlators, Set(all.compactMap(\.scanlator)).count > 1 else { return all }
        let rank = Dictionary(uniqueKeysWithValues: scanlators.enumerated().map { ($1.name, $0) })
        func score(_ c: Chapter) -> (Int, Int, Int) {
            let started = c.read || c.lastPageRead > 0 ? 0 : 1
            let preferred = scanlatorPref != nil && c.scanlator == scanlatorPref ? 0 : 1
            return (started, preferred, rank[c.scanlator ?? ""] ?? Int.max)
        }
        var best: [Double: Chapter] = [:]
        for c in all {
            guard let n = c.number, n >= 0 else { continue }
            if let b = best[n], score(b) <= score(c) { continue }
            best[n] = c
        }
        return all.filter { c in
            guard let n = c.number, n >= 0 else { return true }   // unnumbered: keep
            return best[n] === c
        }
    }
}

@Model
final class Chapter {
    @Attribute(.unique) var key: String
    var url: String
    var name: String
    var number: Double?
    var uploadDate: Date?
    var scanlator: String?
    var read: Bool
    var lastPageRead: Int
    var pageCount: Int
    var lastRead: Date?
    var dateFetched: Date
    /// Mihon extensions-lib 1.6 `SChapter.memo` (JSON string), round-tripped to the extension.
    var memo: String?
    /// Set when the chapter is fully on disk (DownloadStore); nil otherwise.
    var downloadedAt: Date?
    /// Bookmarked by the reader (Mihon's chapter bookmark).
    var bookmark: Bool = false
    /// Position in the source's own chapter list (0 = first listed; Mihon's "By source" sort).
    var sourceOrder: Int = 0
    var manga: Manga?

    /// Sets `lastRead` and keeps `Manga.lastReadAt` in step.
    func touch(_ date: Date = .now) {
        lastRead = date
        if let m = manga, (m.lastReadAt ?? .distantPast) < date { m.lastReadAt = date }
        // Merged-in title: the library entry it belongs to was read too (Last read sort, Continue button).
        if let root = manga?.mergedInto, let ctx = modelContext,
           let r = try? ctx.fetch(FetchDescriptor<Manga>(predicate: #Predicate { $0.key == root })).first,
           (r.lastReadAt ?? .distantPast) < date { r.lastReadAt = date }
    }

    init(manga: Manga, url: String, name: String, number: Double?, uploadDate: Date?, scanlator: String?) {
        self.key = "\(manga.key)|\(url)"
        self.url = url
        self.name = name
        self.number = number
        self.uploadDate = uploadDate
        self.scanlator = scanlator
        self.read = false
        self.lastPageRead = 0
        self.pageCount = 0
        self.dateFetched = .now
        self.manga = manga
    }
}

/// A JS source installed on device (HikariManga format: manifest JSON + script).
@Model
final class InstalledSource {
    @Attribute(.unique) var id: String
    var name: String
    var lang: String
    var version: String
    var baseURL: String
    var iconURL: String?
    var nsfw: Bool
    var pinned: Bool
    var enabled: Bool
    var installedAt: Date
    var scriptFileName: String
    /// "js" (HikariManga-format scraper) or "mihon" (extension running in the embedded JVM).
    var kind: String = "js"
    /// Mihon only: the extension package this source belongs to.
    var extensionPkg: String?

    var isMihon: Bool { kind == "mihon" }

    init(manifest: SourceManifest, scriptFileName: String) {
        self.id = manifest.id
        self.name = manifest.name
        self.lang = manifest.lang
        self.version = manifest.version
        self.baseURL = manifest.baseUrl
        self.iconURL = manifest.icon
        self.nsfw = manifest.nsfw ?? false
        self.pinned = false
        self.enabled = true
        self.installedAt = .now
        self.scriptFileName = scriptFileName
    }

    func update(from m: SourceManifest) {
        name = m.name; lang = m.lang; version = m.version; baseURL = m.baseUrl; iconURL = m.icon; nsfw = m.nsfw ?? false
    }
}

struct SourceManifest: Codable, Hashable, Sendable {
    var id: String
    var name: String
    var lang: String
    var version: String
    var baseUrl: String
    var icon: String?
    var nsfw: Bool?
    /// Script file name (bundled / next to the manifest) or absolute URL.
    var script: String
}

/// A Mihon/Tachiyomi extension jar installed from a repository (plan §3.2).
@Model
final class InstalledExtension {
    @Attribute(.unique) var pkg: String
    var name: String
    var versionName: String
    var versionCode: Int
    var lib: String
    var factoryClass: String
    var jarFileName: String
    var iconURL: String?
    var nsfw: Bool
    var repoURL: String
    var signerSHA256: String
    var installedAt: Date

    init(pkg: String, name: String, versionName: String, versionCode: Int, lib: String, factoryClass: String,
         jarFileName: String, iconURL: String?, nsfw: Bool, repoURL: String, signerSHA256: String) {
        self.pkg = pkg; self.name = name; self.versionName = versionName; self.versionCode = versionCode
        self.lib = lib; self.factoryClass = factoryClass; self.jarFileName = jarFileName; self.iconURL = iconURL
        self.nsfw = nsfw; self.repoURL = repoURL; self.signerSHA256 = signerSHA256; self.installedAt = .now
    }
}


/// A library category (Mihon): a name and its place in the tab order. Titles list their categories in
/// `Manga.categoryIDs`; titles in none are in "Default".
@Model
final class MangaCategory {
    @Attribute(.unique) var id: String
    var name: String
    var order: Int

    init(name: String, order: Int) {
        self.id = UUID().uuidString
        self.name = name
        self.order = order
    }
}
