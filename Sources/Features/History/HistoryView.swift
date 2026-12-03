import SwiftUI
import SwiftData

/// Mihon "History": last read chapter per title, newest first, with resume.
struct HistoryView: View {
    /// One row per title, from `Manga.lastReadAt`. Querying every read chapter (22k after an import) and sorting
    /// them on the main thread froze the app whenever anything saved.
    @Query(filter: #Predicate<Manga> { $0.lastReadAt != nil }, sort: \Manga.lastReadAt, order: .reverse)
    private var titles: [Manga]
    @Environment(\.modelContext) private var context
    @State private var search = ""
    @State private var reader: ReaderRoute?
    @State private var confirmClear = false

    private var entries: [Manga] {
        search.isEmpty ? titles : titles.filter { $0.title.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        Group {
            if entries.isEmpty {
                EmptyStateView(face: "(・_・)", message: "Nothing read recently.")
            } else {
                List {
                    ForEach(entries) { m in
                        HistoryRow(manga: m) { reader = $0 }
                            .swipeActions {
                                Button("Remove", role: .destructive) { clear(m) }
                            }
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("History")
        .searchable(text: $search)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { confirmClear = true } label: { Image(systemName: "trash") }
                    .disabled(entries.isEmpty)
            }
        }
        .confirmationDialog("Clear all history?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear history", role: .destructive) { for m in titles { clear(m, save: false) }; try? context.save() }
        }
        .fullScreenCover(item: $reader) { ReaderView(route: $0) }
    }

    private func clear(_ manga: Manga, save: Bool = true) {
        for c in manga.chapters where c.lastRead != nil { c.lastRead = nil }
        manga.lastReadAt = nil
        if save { try? context.save() }
    }
}

/// A History row: the title and its most recently read chapter (looked up only for rows on screen).
private struct HistoryRow: View {
    let manga: Manga
    let open: (ReaderRoute) -> Void
    @Environment(\.modelContext) private var context

    var body: some View {
        let ch = manga.chapters.max { ($0.lastRead ?? .distantPast) < ($1.lastRead ?? .distantPast) }
        HStack(spacing: 12) {
            NavigationLink(value: MangaRoute(sourceId: manga.sourceId, url: manga.url, title: manga.title, cover: manga.coverURL)) {
                HStack(spacing: 12) {
                    RemoteImage(url: manga.shownCover,
                                referer: MangaRepository.source(id: manga.sourceId, context: context)?.baseURL,
                                maxPixel: 160)
                        .frame(width: 52, height: 78)
                        .clipShape(.rect(cornerRadius: 6))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(manga.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                        Text("\(ch?.name ?? "") · \(manga.lastReadAt.map(AppDate.dateTime) ?? "")")
                            .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            if let ch {
                Button { open(ReaderRoute(mangaKey: manga.key, chapterURL: ch.url)) } label: {
                    Image(systemName: "play.fill")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Resume")
            }
        }
    }
}
