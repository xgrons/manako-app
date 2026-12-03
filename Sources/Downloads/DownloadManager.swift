import BackgroundTasks
import Foundation
import SwiftData
import UIKit

/// Chapter download queue (plan M5). One chapter at a time, three pages in parallel, written to `DownloadStore`.
/// Keeps running when the app leaves the foreground: a `BGContinuedProcessingTask` (iOS 26) shows the progress in the
/// system UI and keeps the app alive until the queue is empty; the queue itself survives relaunches.
@MainActor
@Observable
final class DownloadManager {
    static let shared = DownloadManager()

    struct Job: Identifiable, Codable, Hashable {
        var id: String            // Chapter.key
        var mangaKey: String
        var chapterURL: String
        var mangaTitle: String
        var chapterName: String
        var done = 0
        var total = 0
        var error: String?
    }

    enum State: Equatable { case none, queued, downloading(Double), downloaded, failed }

    private(set) var queue: [Job] = [] { didSet { persist() } }
    private(set) var paused = UserDefaults.standard.bool(forKey: "downloadsPaused")
    /// Jobs downloading now (one per source, up to `sourcesAtOnce`).
    private(set) var running: Set<String> = []
    @ObservationIgnored private var context: ModelContext?
    @ObservationIgnored private var workers: [String: Task<Void, Never>] = [:]

    static let sourcesKey = "downloadSourcesAtOnce"
    static let pagesKey = "downloadPagesAtOnce"
    /// Chapters from different sources downloading at the same time (Mihon: concurrent source downloads).
    private var sourcesAtOnce: Int { min(max(UserDefaults.standard.object(forKey: Self.sourcesKey) as? Int ?? 1, 1), 4) }
    /// Pages of one chapter downloading at the same time.
    private var pagesAtOnce: Int { min(max(UserDefaults.standard.object(forKey: Self.pagesKey) as? Int ?? 3, 1), 8) }
    private static func sourceId(_ job: Job) -> String { String(job.mangaKey.prefix { $0 != "|" }) }
    @ObservationIgnored private var bgTask: BGContinuedProcessingTask?
    @ObservationIgnored private var bgID: UIBackgroundTaskIdentifier = .invalid

    static let bgIdentifier = (Bundle.main.bundleIdentifier ?? "manako") + ".downloads"

    // MARK: Setup

    func attach(_ context: ModelContext) {
        guard self.context == nil else { return }
        self.context = context
        if let d = UserDefaults.standard.data(forKey: "downloadQueue"), let q = try? JSONDecoder().decode([Job].self, from: d) {
            queue = q.map { var j = $0; j.done = 0; j.error = nil; return j }
        }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.bgIdentifier, using: .main) { task in
            guard let task = task as? BGContinuedProcessingTask else { task.setTaskCompleted(success: false); return }
            Task { @MainActor in DownloadManager.shared.adopt(task) }
        }
        pump()
    }

    private func persist() {
        if let d = try? JSONEncoder().encode(queue) { UserDefaults.standard.set(d, forKey: "downloadQueue") }
    }

    // MARK: Queries

    func state(_ ch: Chapter) -> State {
        if ch.downloadedAt != nil { return .downloaded }
        guard let j = queue.first(where: { $0.id == ch.key }) else { return .none }
        if j.error != nil { return .failed }
        if running.contains(j.id) { return .downloading(j.total == 0 ? 0 : Double(j.done) / Double(j.total)) }
        return .queued
    }

    // MARK: Actions

    func enqueue(_ chapters: [Chapter]) {
        let have = Set(queue.map(\.id))
        for ch in chapters where ch.downloadedAt == nil && !have.contains(ch.key) {
            guard let m = ch.manga else { continue }
            queue.append(Job(id: ch.key, mangaKey: m.key, chapterURL: ch.url, mangaTitle: m.title, chapterName: ch.name))
        }
        pump()
    }

    func cancel(_ id: String) {
        queue.removeAll { $0.id == id }
        workers[id]?.cancel()
    }

    func clearQueue() {
        queue.removeAll()
        workers.values.forEach { $0.cancel() }
    }

    func setPaused(_ p: Bool) {
        paused = p
        UserDefaults.standard.set(p, forKey: "downloadsPaused")
        if p { workers.values.forEach { $0.cancel() } } else { pump() }
    }

    func retryFailed() {
        for i in queue.indices { queue[i].error = nil }
        pump()
    }

    func delete(_ ch: Chapter) {
        guard let m = ch.manga else { return }
        cancel(ch.key)
        DownloadStore.delete(mangaKey: m.key, chapterURL: ch.url)
        ch.downloadedAt = nil
        try? context?.save()
    }

    func deleteAll(_ manga: Manga) {
        for ch in manga.chapters { cancel(ch.key); ch.downloadedAt = nil }
        DownloadStore.deleteAll(mangaKey: manga.key)
        try? context?.save()
    }

    // MARK: Worker

    /// Starts queued chapters until `sourcesAtOnce` are downloading, at most one per source (sites throttle or
    /// block parallel downloads from one client).
    private func pump() {
        guard !paused, context != nil else { if workers.isEmpty { finishBackground() }; return }
        while workers.count < sourcesAtOnce {
            let busy = Set(queue.filter { running.contains($0.id) }.map(Self.sourceId))
            guard let next = queue.first(where: { $0.error == nil && !running.contains($0.id) && !busy.contains(Self.sourceId($0)) })
            else { break }
            startBackground()
            running.insert(next.id)
            workers[next.id] = Task { @MainActor in
                do {
                    try await download(next)
                } catch is CancellationError {
                } catch {
                    if let i = queue.firstIndex(where: { $0.id == next.id }) { queue[i].error = error.localizedDescription }
                }
                running.remove(next.id)
                workers[next.id] = nil
                updateBackgroundProgress()
                pump()
            }
        }
        if workers.isEmpty && (queue.allSatisfy { $0.error != nil } || paused) { finishBackground() }
    }

    private func download(_ job: Job) async throws {
        guard let context else { return }
        let key = job.id
        guard let ch = try context.fetch(FetchDescriptor<Chapter>(predicate: #Predicate { $0.key == key })).first,
              let m = ch.manga, let src = MangaRepository.source(id: m.sourceId, context: context)
        else { queue.removeAll { $0.id == job.id }; return }

        let pages = try await SourceRouter.pages(src, chapterURL: ch.url, memo: ch.memo, context: context)
        guard !pages.isEmpty else { throw SourceError.scraper("This chapter has no pages.") }
        setProgress(job.id, done: 0, total: pages.count)

        let dir = DownloadStore.chapterDir(mangaKey: m.key, chapterURL: ch.url)
        let tmp = dir.deletingLastPathComponent().appendingPathComponent(dir.lastPathComponent + ".part", isDirectory: true)
        try? FileManager.default.removeItem(at: tmp)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let ref = PageImageLoader.SourceRef(id: src.id, isMihon: src.isMihon, baseURL: src.baseURL)
        // `pagesAtOnce` lanes over the pages, nearest first; files are named by page index so order is kept.
        final class Progress { var files: [String]; var done = 0; init(_ n: Int) { files = Array(repeating: "", count: n) } }
        let prog = Progress(pages.count)
        let total = pages.count, jobID = job.id
        let width = pagesAtOnce
        let lanes = (0..<min(width, total)).map { lane in
            Task { @MainActor () throws -> Void in
                for i in stride(from: lane, to: total, by: width) {
                    try Task.checkCancellation()
                    let (data, ext) = try await PageImageLoader.data(pages[i], source: ref)
                    let name = String(format: "%04d.%@", i + 1, ext)
                    try data.write(to: tmp.appendingPathComponent(name), options: .atomic)
                    prog.files[i] = name; prog.done += 1
                    self.setProgress(jobID, done: prog.done, total: total)
                }
            }
        }
        try await withTaskCancellationHandler {
            do { for l in lanes { try await l.value } } catch { for l in lanes { l.cancel() }; throw error }
        } onCancel: {
            for l in lanes { l.cancel() }
        }
        let files = prog.files
        try DownloadStore.write(.init(manga: m.title, chapter: ch.name, files: files), to: tmp)
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.moveItem(at: tmp, to: dir)
        ch.downloadedAt = .now
        ch.pageCount = pages.count
        try? context.save()
        queue.removeAll { $0.id == job.id }
    }

    private func setProgress(_ id: String, done: Int, total: Int) {
        if let i = queue.firstIndex(where: { $0.id == id }) { queue[i].done = done; queue[i].total = total }
        updateBackgroundProgress()
    }

    // MARK: Background execution

    private func startBackground() {
        if bgID == .invalid {
            bgID = UIApplication.shared.beginBackgroundTask(withName: "downloads") { [weak self] in
                Task { @MainActor in self?.endShortBackground() }
            }
        }
        guard bgTask == nil else { return }
        let req = BGContinuedProcessingTaskRequest(identifier: Self.bgIdentifier, title: "Downloading chapters",
                                                   subtitle: "\(queue.count) in queue")
        req.strategy = .fail
        try? BGTaskScheduler.shared.submit(req)
    }

    private func adopt(_ task: BGContinuedProcessingTask) {
        bgTask = task
        task.expirationHandler = { Task { @MainActor in DownloadManager.shared.expired() } }
        updateBackgroundProgress()
        if workers.isEmpty && queue.isEmpty { finishBackground() }
    }

    private func expired() {
        workers.values.forEach { $0.cancel() }
        bgTask?.setTaskCompleted(success: false)
        bgTask = nil
    }

    private func updateBackgroundProgress() {
        guard let t = bgTask else { return }
        let remaining = queue.filter { $0.error == nil }
        let cur = remaining.first { running.contains($0.id) }
        t.progress.totalUnitCount = Int64(max(1, remaining.count * 100))
        t.progress.completedUnitCount = Int64(cur.map { $0.total == 0 ? 0 : $0.done * 100 / $0.total } ?? 0)
        t.updateTitle("Downloading chapters", subtitle: cur.map { "\($0.mangaTitle) · \($0.chapterName)" } ?? "\(remaining.count) left")
    }

    private func finishBackground() {
        bgTask?.setTaskCompleted(success: true)
        bgTask = nil
        endShortBackground()
    }

    private func endShortBackground() {
        if bgID != .invalid { UIApplication.shared.endBackgroundTask(bgID); bgID = .invalid }
    }
}
