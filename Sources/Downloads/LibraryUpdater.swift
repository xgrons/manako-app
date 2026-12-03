import BackgroundTasks
import Foundation
import SwiftData
import UserNotifications

/// Library update (plan M5): checks library titles for new chapters, in the background via `BGAppRefreshTask`
/// (iOS decides when, roughly a few times a day) and on pull-to-refresh. New chapters → a local notification per
/// title, and optionally queued for download.
@MainActor
enum LibraryUpdater {
    static let refreshID = (Bundle.main.bundleIdentifier ?? "manako") + ".library-refresh"
    static let alertsKey = "newChapterAlerts"
    static let autoDownloadKey = "autoDownloadNew"
    static let skipCompletedKey = "skipCompletedUpdates"
    /// Smart update (default on): skip titles whose next chapter isn't expected yet.
    static let smartUpdateKey = "smartUpdate"
    static let skipUnreadKey = "skipUnreadUpdates"
    static let skipNotStartedKey = "skipNotStartedUpdates"

    /// Call from the App's init (BGTaskScheduler requires registration before launch finishes).
    static func register(container: ModelContainer) {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshID, using: .main) { task in
            Task { @MainActor in await run(task, container: container) }
        }
    }

    static func schedule() {
        let req = BGAppRefreshTaskRequest(identifier: refreshID)
        req.earliestBeginDate = Date(timeIntervalSinceNow: 3 * 3600)
        try? BGTaskScheduler.shared.submit(req)
    }

    private static func run(_ task: BGTask, container: ModelContainer) async {
        schedule()   // keep the chain going
        let work = Task { @MainActor in
            _ = await update(context: container.mainContext, notify: true)
        }
        task.expirationHandler = { work.cancel() }
        _ = await work.value
        task.setTaskCompleted(success: !work.isCancelled)
    }

    /// Refresh library titles (oldest check first, so an interrupted run still makes progress), up to three
    /// sources at a time (each source one title at a time, to be gentle with the sites). Live progress is in
    /// `LibraryRefresh.shared`. Returns (title, new chapter count) for titles that got new chapters.
    @discardableResult
    static func update(context: ModelContext, notify: Bool, category: String? = nil) async -> [(Manga, Int)] {
        let p = LibraryRefresh.shared
        let started = Date()
        await ExtensionManager.shared.loadInstalled(context: context)
        let d = UserDefaults.standard
        let skipCompleted = d.object(forKey: skipCompletedKey) as? Bool ?? true
        let smart = d.object(forKey: smartUpdateKey) as? Bool ?? true
        let skipUnread = d.bool(forKey: skipUnreadKey), skipNotStarted = d.bool(forKey: skipNotStartedKey)
        // A title counts as due when its next chapter is expected within the next 12 hours (Mihon's window).
        let dueBy = Date().addingTimeInterval(12 * 3600)
        let unread = LibraryCounts.shared.unread
        var notDue = 0
        let library = ((try? context.fetch(FetchDescriptor<Manga>(predicate: #Predicate { $0.inLibrary }))) ?? [])
            // One category only (pull-to-refresh on a library tab); "" = Default (titles in no category).
            .filter { m in category.map { $0.isEmpty ? m.categoryIDs.isEmpty : m.categoryIDs.contains($0) } ?? true }
            .filter { !skipCompleted || !["completed", "publishing finished", "cancelled"].contains(($0.status ?? "").lowercased()) }
            .filter { !skipUnread || (unread[$0.key] ?? 0) == 0 }
            .filter { !skipNotStarted || $0.lastReadAt != nil }
            .filter { m in
                guard smart, let next = m.nextUpdate, next > dueBy else { return true }
                notDue += 1
                return false
            }
            .sorted { ($0.lastUpdateCheck ?? .distantPast) < ($1.lastUpdateCheck ?? .distantPast) }
        p.notDue = notDue
        let names = Dictionary(((try? context.fetch(FetchDescriptor<InstalledSource>())) ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        p.begin(library.map { (sourceId: $0.sourceId, sourceName: names[$0.sourceId] ?? "Unknown source") })
        // Four lanes (the JVM has four workers); at most three titles of one source at a time, to be gentle with sites.
        // Titles interleaved across sources so a big source doesn't finish last on its own.
        final class Work {
            var pending: [Manga]; var active: [String: Int] = [:]; var found: [(Manga, Int)] = []; var unsaved = 0
            init(_ p: [Manga]) { pending = p }
            func next() -> Manga? {
                guard let i = pending.firstIndex(where: { (active[$0.sourceId] ?? 0) < 3 }) else { return nil }
                let m = pending.remove(at: i); active[m.sourceId, default: 0] += 1; return m
            }
        }
        var bySource = Dictionary(grouping: library, by: \.sourceId).values.map { $0 }
        var interleaved: [Manga] = []
        while bySource.contains(where: { !$0.isEmpty }) {
            for i in bySource.indices where !bySource[i].isEmpty { interleaved.append(bySource[i].removeFirst()) }
        }
        let work = Work(interleaved)
        let lanes = (0..<min(4, library.count)).map { _ in
            Task { @MainActor in
                while !work.pending.isEmpty {
                    guard let m = work.next() else { try? await Task.sleep(for: .milliseconds(100)); continue }
                    if Task.isCancelled { return }
                    p.started(m)
                    do {
                        // Saved in batches: every save makes the Library and Updates screens re-read their data.
                        let d = UserDefaults.standard
                        let n = try await MangaRepository.refresh(m, details: d.bool(forKey: SettingsKeys.updateDetails),
                                                                  keepTitle: !d.bool(forKey: SettingsKeys.updateTitles), save: false, context: context)
                        if n > 0 || work.unsaved >= 10 { try? context.save(); work.unsaved = 0 } else { work.unsaved += 1 }
                        if n > 0 { work.found.append((m, n)) }
                        p.finished(m, new: n, error: nil)
                    } catch {
                        p.finished(m, new: 0, error: error.localizedDescription)
                    }
                    work.active[m.sourceId, default: 1] -= 1
                }
            }
        }
        await withTaskCancellationHandler {
            for l in lanes { await l.value }
        } onCancel: { for l in lanes { l.cancel() } }
        let found = work.found
        try? context.save()
        p.end(cancelled: Task.isCancelled)
        if UserDefaults.standard.bool(forKey: autoDownloadKey) {
            let fresh = found.flatMap { m, _ in m.visibleChapters.filter { $0.dateFetched >= started && !$0.read } }
            DownloadManager.shared.enqueue(fresh.reversed())
        }
        if notify, UserDefaults.standard.bool(forKey: alertsKey) { await post(found) }
        return found
    }

    private static func post(_ found: [(Manga, Int)]) async {
        let center = UNUserNotificationCenter.current()
        for (m, n) in found.prefix(8) {
            let c = UNMutableNotificationContent()
            c.title = m.title
            let newest = m.visibleChapters.first?.name ?? ""
            c.body = n == 1 ? "New chapter: \(newest)" : "\(n) new chapters · latest: \(newest)"
            c.sound = .default
            c.threadIdentifier = "updates"
            c.userInfo = ["mangaKey": m.key]
            try? await center.add(UNNotificationRequest(identifier: "new-\(m.key)-\(Int(Date().timeIntervalSince1970))", content: c, trigger: nil))
        }
        if found.count > 8 {
            let c = UNMutableNotificationContent()
            c.title = "Library updated"
            c.body = "\(found.count - 8) more titles have new chapters."
            c.threadIdentifier = "updates"
            try? await center.add(UNNotificationRequest(identifier: "new-more-\(Int(Date().timeIntervalSince1970))", content: c, trigger: nil))
        }
    }

    /// Ask for notification permission (when the user turns alerts on).
    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }
}


/// Live state of a library refresh, for the progress panel (Library / Updates tabs).
@MainActor
@Observable
final class LibraryRefresh {
    static let shared = LibraryRefresh()

    struct Item: Identifiable { var id: String; var title: String; var cover: String?; var sourceId: String }
    struct SourceProgress: Identifiable { var id: String; var name: String; var total: Int; var done = 0; var failed = 0 }
    struct Update: Identifiable { var id: String; var title: String; var cover: String?; var new: Int; var sourceId: String; var url: String }

    private(set) var running = false
    private(set) var total = 0
    private(set) var done = 0
    private(set) var current: [Item] = []
    private(set) var sources: [SourceProgress] = []
    private(set) var startedAt: Date?
    private(set) var finishedAt: Date?
    private(set) var newChapters = 0
    private(set) var updated: [Update] = []
    private(set) var failures: [(title: String, error: String)] = []
    private(set) var cancelled = false
    /// Titles smart update skipped this run (next chapter not expected yet).
    fileprivate(set) var notDue = 0
    var visible = false
    var expanded = false
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Start a refresh (no-op while one runs) and wait for it to finish.
    func run(_ context: ModelContext, category: String? = nil) async {
        if let task { await task.value; return }
        let t = Task { @MainActor in _ = await LibraryUpdater.update(context: context, notify: false, category: category) }
        task = t
        await t.value
        task = nil
    }

    func cancel() { task?.cancel() }

    var fraction: Double { total == 0 ? 0 : Double(done) / Double(total) }

    /// Seconds left, from the average time per title so far.
    func eta(now: Date) -> TimeInterval? {
        guard let s = startedAt, done > 0, total > done else { return nil }
        return now.timeIntervalSince(s) / Double(done) * Double(total - done)
    }

    /// Titles per minute so far.
    func rate(now: Date) -> Double? {
        guard let s = startedAt, done > 0 else { return nil }
        return Double(done) / max(1, (finishedAt ?? now).timeIntervalSince(s)) * 60
    }

    fileprivate func begin(_ titles: [(sourceId: String, sourceName: String)]) {
        running = true; visible = true; cancelled = false
        total = titles.count; done = 0; current = []; newChapters = 0; updated = []; failures = []
        var by: [String: SourceProgress] = [:]
        for t in titles { by[t.sourceId, default: .init(id: t.sourceId, name: t.sourceName, total: 0)].total += 1 }
        sources = by.values.sorted { $0.total > $1.total }
        startedAt = .now; finishedAt = nil
    }
    fileprivate func started(_ m: Manga) { current.append(.init(id: m.key, title: m.title, cover: m.shownCover, sourceId: m.sourceId)) }
    fileprivate func finished(_ m: Manga, new: Int, error: String?) {
        current.removeAll { $0.id == m.key }
        done += 1
        if let i = sources.firstIndex(where: { $0.id == m.sourceId }) {
            sources[i].done += 1
            if error != nil { sources[i].failed += 1 }
        }
        if new > 0 {
            newChapters += new
            updated.append(.init(id: m.key, title: m.title, cover: m.shownCover, new: new, sourceId: m.sourceId, url: m.url))
        }
        if let error { failures.append((m.title, error)) }
    }
    fileprivate func end(cancelled: Bool) {
        if !cancelled { Self.lastUpdated = .now }
        running = false; current = []; finishedAt = .now; self.cancelled = cancelled
    }
}
