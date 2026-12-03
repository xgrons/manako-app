import SwiftUI
import SwiftData

/// Mihon "Updates": newly fetched chapters of library titles, grouped by day.
struct UpdatesView: View {
    /// The newest 400 chapters of library titles. This used to load every chapter (26k after an import) and
    /// re-ran on every save during a library refresh, which froze the app.
    @Query private var chapters: [Chapter]
    @Query(filter: #Predicate<Manga> { $0.inLibrary }) private var library: [Manga]

    init() {
        var d = FetchDescriptor<Chapter>(predicate: #Predicate { $0.manga?.inLibrary == true },
                                         sortBy: [SortDescriptor(\.dateFetched, order: .reverse)])
        d.fetchLimit = 400
        _chapters = Query(d)
    }
    @Environment(\.modelContext) private var context
    @Environment(TabRouter.self) private var router
    @State private var reader: ReaderRoute?
    /// Expanded title groups ("day|title key").
    @State private var expanded: Set<String> = []

    /// Only chapters that appeared after the title was added (i.e. real updates).
    private var updates: [Chapter] {
        chapters.filter { ch in
            guard let m = ch.manga, m.inLibrary, let added = m.dateAdded else { return false }
            return ch.dateFetched > added.addingTimeInterval(5)
        }
        .prefix(300).map { $0 }
    }

    private var grouped: [(Date, [Chapter])] {
        let g = Dictionary(grouping: updates) { Calendar.current.startOfDay(for: $0.dateFetched) }
        return g.sorted { $0.key > $1.key }
    }

    var body: some View {
        Group {
            if updates.isEmpty {
                EmptyStateView(face: "(・o・;)", message: "No recent updates.\nPull to check your library for new chapters.")
                    .refreshable { await refresh() }
            } else {
                List {
                    LibraryLastUpdatedHeader().listRowSeparator(.hidden)
                    ForEach(grouped, id: \.0) { day, items in
                        Section(day.relativeShort) {
                            // J2K/Komikku: several new chapters of one title in one row (tap to expand).
                            ForEach(Self.byTitle(items), id: \.key) { group in
                                let id = "\(day.timeIntervalSince1970)|\(group.key)"
                                if group.chapters.count == 1 {
                                    Button { open(group.chapters[0]) } label: { UpdateRow(chapter: group.chapters[0]) }
                                        .buttonStyle(.plain)
                                } else {
                                    Button { open(group.chapters.last { !$0.read } ?? group.chapters[0]) } label: {
                                        UpdateRow(chapter: group.chapters[0], groupCount: group.chapters.count,
                                                  range: Self.range(group.chapters), expanded: expanded.contains(id)) {
                                            if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    if expanded.contains(id) {
                                        ForEach(group.chapters) { ch in
                                            Button { open(ch) } label: {
                                                Text(ch.name).font(.footnote).lineLimit(1).padding(.leading, 56)
                                                    .opacity(ch.read ? 0.45 : 1)
                                                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .refreshable { await refresh() }
            }
        }
        .overlay(alignment: .top) { LibraryRefreshPanel() }
        .navigationTitle("Updates")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { router.push(UpcomingRoute()) } label: { Image(systemName: "calendar") }
                    .accessibilityLabel("Upcoming")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await refresh() } } label: {
                    if LibraryRefresh.shared.running { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                }.disabled(LibraryRefresh.shared.running)
            }
        }
        .fullScreenCover(item: $reader) { ReaderView(route: $0) }
    }

    /// A merged-in source's chapters open through the title they belong to (its full chapter list).
    private func open(_ ch: Chapter) {
        guard let m = ch.manga else { return }
        reader = ReaderRoute(mangaKey: m.mergedInto ?? m.key, chapterURL: ch.url)
    }

    /// One day's chapters by title (merged sources under their title), newest chapter first in each.
    private static func byTitle(_ items: [Chapter]) -> [(key: String, chapters: [Chapter])] {
        var order: [String] = []
        var groups: [String: [Chapter]] = [:]
        for ch in items {
            guard let m = ch.manga else { continue }
            let k = m.mergedInto ?? m.key
            if groups[k] == nil { order.append(k) }
            groups[k, default: []].append(ch)
        }
        return order.map { k in (k, groups[k]!.sorted { ($0.number ?? -1) > ($1.number ?? -1) }) }
    }

    /// "Ch 50–52" for a group.
    private static func range(_ chs: [Chapter]) -> String? {
        let n = chs.compactMap(\.number)
        guard let lo = n.min(), let hi = n.max() else { return nil }
        func f(_ x: Double) -> String { x.rounded() == x ? String(Int(x)) : String(x) }
        return lo == hi ? "Ch \(f(lo))" : "Ch \(f(lo))–\(f(hi))"
    }

    private func refresh() async {
        await LibraryRefresh.shared.run(context)
    }
}

private struct UpdateRow: View {
    let chapter: Chapter
    /// Grouped row: how many new chapters, their range, and the expand button.
    var groupCount = 1
    var range: String? = nil
    var expanded = false
    var onExpand: (() -> Void)? = nil
    @Environment(\.modelContext) private var context
    /// The title shown: a merged-in source shows the title it belongs to.
    private var shownManga: Manga? {
        guard let m = chapter.manga, let root = m.mergedInto else { return chapter.manga }
        return MangaRepository.manga(key: root, context: context) ?? m
    }

    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(url: shownManga?.shownCover,
                        referer: chapter.manga.flatMap { MangaRepository.source(id: $0.sourceId, context: context)?.baseURL },
                        maxPixel: 120)
                .frame(width: 44, height: 44)
                .clipShape(.rect(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(shownManga?.title ?? "").font(.subheadline.weight(.semibold)).lineLimit(1)
                if groupCount > 1 {
                    Text("\(groupCount) new chapters\(range.map { " · \($0)" } ?? "")").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Text(chapter.name).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if let onExpand {
                Button(action: onExpand) {
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary).frame(width: 36, height: 36).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(expanded ? "Collapse" : "Show chapters")
            }
        }
        .opacity(chapter.read ? 0.45 : 1)
        .contentShape(.rect)
    }
}
