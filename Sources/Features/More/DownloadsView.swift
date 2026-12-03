import SwiftUI
import SwiftData

/// Download queue + what's on disk (Mihon's "Download queue", with storage per title).
struct DownloadsView: View {
    @Environment(\.modelContext) private var context
    @Query(filter: #Predicate<Chapter> { $0.downloadedAt != nil }) private var downloaded: [Chapter]
    private var dm: DownloadManager { .shared }
    @State private var sizes: [String: Int64] = [:]

    private var byManga: [(Manga, [Chapter])] {
        Dictionary(grouping: downloaded.filter { $0.manga != nil }, by: { $0.manga!.key })
            .compactMap { _, chs in chs.first?.manga.map { ($0, chs.sorted { ($0.number ?? 0) < ($1.number ?? 0) }) } }
            .sorted { $0.0.title < $1.0.title }
    }

    var body: some View {
        List {
            if !dm.queue.isEmpty {
                Section {
                    ForEach(dm.queue) { job in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(job.mangaTitle).font(.subheadline.weight(.medium)).lineLimit(1)
                            Text(job.chapterName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            if let e = job.error {
                                Text(e).font(.caption2).foregroundStyle(.red).lineLimit(2)
                            } else if dm.running.contains(job.id) {
                                ProgressView(value: Double(job.done), total: Double(max(job.total, 1)))
                                Text(job.total == 0 ? "Getting pages…" : "\(job.done) / \(job.total) pages")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .swipeActions { Button("Cancel", role: .destructive) { dm.cancel(job.id) } }
                    }
                } header: {
                    HStack {
                        Text("Queue (\(dm.queue.count))")
                        Spacer()
                        if dm.queue.contains(where: { $0.error != nil }) { Button("Retry failed") { dm.retryFailed() }.font(.caption) }
                    }
                }
            }
            Section("On this iPhone") {
                if byManga.isEmpty {
                    Text("No downloaded chapters. Download from a title's chapter list or its ⋯ menu.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(byManga, id: \.0.key) { manga, chs in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(manga.title).font(.subheadline.weight(.medium)).lineLimit(1)
                            Text("\(chs.count) chapter\(chs.count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let s = sizes[manga.key] {
                            Text(ByteCountFormatter.string(fromByteCount: s, countStyle: .file)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions { Button("Delete", role: .destructive) { dm.deleteAll(manga); sizes[manga.key] = nil } }
                }
            }
            if let total = sizes.values.reduce(0, +) as Int64?, total > 0 {
                Section { LabeledContent("Total", value: ByteCountFormatter.string(fromByteCount: total, countStyle: .file)) }
            }
        }
        .navigationTitle("Downloads")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button(dm.paused ? "Resume" : "Pause") { dm.setPaused(!dm.paused) }
                    Button("Clear queue", role: .destructive) { dm.clearQueue() }.disabled(dm.queue.isEmpty)
                } label: { Image(systemName: dm.paused ? "play.circle" : "pause.circle") }
            }
        }
        .task(id: downloaded.count) {
            let keys = byManga.map(\.0.key)
            sizes = await Task.detached {
                Dictionary(uniqueKeysWithValues: keys.map { ($0, DownloadStore.size(of: DownloadStore.mangaDir($0))) })
            }.value
        }
    }
}
