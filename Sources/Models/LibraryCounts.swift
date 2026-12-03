import Foundation
import SwiftData

/// Unread and downloaded counts for library titles, computed in the background with one database query each
/// (Mihon reads these from a database view). Reading `manga.chapters` for every cover on every redraw loaded
/// every chapter of the library on the main thread; during a library refresh that was 12 of every 20 seconds.
/// Recomputed shortly after any save.
@MainActor
@Observable
final class LibraryCounts {
    static let shared = LibraryCounts()

    /// Unread chapters per `Manga.key`.
    private(set) var unread: [String: Int] = [:]
    /// Keys of titles with at least one downloaded chapter.
    private(set) var downloaded: Set<String> = []
    /// Per title (library sheet sorts and filters): chapters, newest upload and fetch dates, bookmarks.
    private(set) var total: [String: Int] = [:]
    private(set) var latestUpload: [String: Date] = [:]
    private(set) var latestFetch: [String: Date] = [:]
    private(set) var bookmarked: Set<String> = []

    @ObservationIgnored private var container: ModelContainer?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var observer: NSObjectProtocol?

    func start(_ container: ModelContainer) {
        self.container = container
        observer = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { LibraryCounts.shared.schedule() }
        }
        schedule(delay: 0)
    }

    /// Coalesces bursts of saves (a refresh saves often) into one recount.
    func schedule(delay: Double = 0.4) {
        guard let container, pending == nil else { return }
        pending = Task {
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            let r = await Self.compute(container)
            pending = nil
            if r.unread != unread { unread = r.unread }
            if r.downloaded != downloaded { downloaded = r.downloaded }
            if r.total != total { total = r.total }
            if r.latestUpload != latestUpload { latestUpload = r.latestUpload }
            if r.latestFetch != latestFetch { latestFetch = r.latestFetch }
            if r.bookmarked != bookmarked { bookmarked = r.bookmarked }
        }
    }

    private struct Result: Sendable {
        var unread: [String: Int] = [:], downloaded = Set<String>(), total: [String: Int] = [:]
        var latestUpload: [String: Date] = [:], latestFetch: [String: Date] = [:], bookmarked = Set<String>()
    }

    /// One pass over the library's chapters on a background context.
    @concurrent nonisolated private static func compute(_ container: ModelContainer) async -> Result {
        let ctx = ModelContext(container)
        var r = Result()
        var q = FetchDescriptor<Chapter>(predicate: #Predicate { $0.manga?.inLibrary == true })
        q.relationshipKeyPathsForPrefetching = [\.manga]
        // Merged sources count under the title they belong to, one chapter per number.
        var rootOf: [String: String] = [:]
        for m in (try? ctx.fetch(FetchDescriptor<Manga>(predicate: #Predicate { $0.mergedInto != nil }))) ?? [] {
            if let root = m.mergedInto { rootOf[m.key] = root }
        }
        let mergedRoots = Set(rootOf.values)
        var numbers: [String: Set<Double>] = [:], readNumbers: [String: Set<Double>] = [:]
        var loose: [String: (total: Int, unread: Int)] = [:]
        for c in (try? ctx.fetch(q)) ?? [] {
            guard let own = c.manga?.key else { continue }
            let k = rootOf[own] ?? own
            if mergedRoots.contains(k) {
                if let n = c.number, n >= 0 {
                    numbers[k, default: []].insert(n)
                    if c.read { readNumbers[k, default: []].insert(n) }
                } else if own == k {
                    loose[k, default: (0, 0)].total += 1
                    if !c.read { loose[k, default: (0, 0)].unread += 1 }
                }
            } else {
                r.total[k, default: 0] += 1
                if !c.read { r.unread[k, default: 0] += 1 }
            }
            if c.downloadedAt != nil { r.downloaded.insert(k) }
            if c.bookmark { r.bookmarked.insert(k) }
            if let u = c.uploadDate, u > (r.latestUpload[k] ?? .distantPast) { r.latestUpload[k] = u }
            if c.dateFetched > (r.latestFetch[k] ?? .distantPast) { r.latestFetch[k] = c.dateFetched }
        }
        for k in mergedRoots {
            let all = numbers[k] ?? [], read = readNumbers[k] ?? []
            r.total[k] = all.count + (loose[k]?.total ?? 0)
            let unread = all.subtracting(read).count + (loose[k]?.unread ?? 0)
            if unread > 0 { r.unread[k] = unread }
        }
        return r
    }

}
