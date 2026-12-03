import SwiftUI
import SwiftData

/// Global search results kept while the app runs, per search (text + mode), so opening a result and coming back
/// shows them again instead of searching every source from scratch. The last 6 searches, for 30 minutes.
@MainActor
final class GlobalSearchCache {
    static let shared = GlobalSearchCache()

    struct Entry {
        var results: [String: Result<[SMangaItem], Error>] = [:]
        var matchedAs: [String: String] = [:]
        var alternates: [String]?
        var date = Date.now
    }

    private var entries: [String: Entry] = [:]

    func entry(_ key: String) -> Entry? {
        guard let e = entries[key], e.date.timeIntervalSinceNow > -1800 else { entries[key] = nil; return nil }
        return e
    }

    func store(_ key: String, _ update: (inout Entry) -> Void) {
        var e = entries[key] ?? Entry()
        update(&e)
        e.date = .now
        entries[key] = e
        if entries.count > 6, let oldest = entries.min(by: { $0.value.date < $1.value.date })?.key { entries[oldest] = nil }
    }
}

/// Chapter counts ("Ch 230 · 245") for search results, fetched when a result comes on screen, four at a time,
/// remembered for the session (Mihon shows none; Tachimanga-style badge).
@MainActor
@Observable
final class ChapterCountStore {
    static let shared = ChapterCountStore()

    /// "sourceId|url" → summary; "…" while loading.
    private(set) var info: [String: String] = [:]
    @ObservationIgnored private var queue: [(InstalledSource, SMangaItem, String)] = []
    @ObservationIgnored private var running = 0
    @ObservationIgnored private var failed: Set<String> = []

    static func key(_ s: InstalledSource, _ item: SMangaItem) -> String { "\(s.id)|\(item.url)" }

    func request(_ s: InstalledSource, _ item: SMangaItem) {
        let k = Self.key(s, item)
        guard info[k] == nil, !failed.contains(k), !queue.contains(where: { $0.2 == k }) else { return }
        queue.append((s, item, k))
        pump()
    }

    private func pump() {
        while running < 4, !queue.isEmpty {
            // Newest request first: what just scrolled on screen.
            let (s, item, k) = queue.removeLast()
            running += 1
            info[k] = "…"
            Task {
                let context = ManakoApp.sharedContainer.mainContext
                if let (_, chs) = try? await SourceRouter.update(s, url: item.url, title: item.title, memo: item.memo, details: false, context: context) {
                    info[k] = GlobalSearchView.summary(chs.map(\.number))
                } else {
                    info[k] = nil; failed.insert(k)
                }
                running -= 1
                pump()
            }
        }
    }
}
