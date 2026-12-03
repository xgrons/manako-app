import SwiftUI
import SwiftData

/// Browse → Migrate (Mihon): sources that have titles in the library, with counts. Pick a source to see its
/// titles, pick a title to move it to another source with its reading progress.
struct MigrateSourcesView: View {
    @Query(filter: #Predicate<Manga> { $0.inLibrary }, sort: \Manga.title) private var library: [Manga]
    @Query(sort: \InstalledSource.name) private var sources: [InstalledSource]

    private var groups: [(id: String, name: String, titles: [Manga])] {
        Dictionary(grouping: library, by: \.sourceId)
            .map { id, titles in
                let s = sources.first { $0.id == id }
                return (id, s.map { "\($0.name) (\($0.lang.uppercased()))" } ?? "\(id) · not installed", titles)
            }
            .sorted { $0.titles.count != $1.titles.count ? $0.titles.count > $1.titles.count : $0.name < $1.name }
    }

    var body: some View {
        List {
            if groups.isEmpty {
                Text("Titles you add to the library appear here, grouped by source.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Section {
                    ForEach(groups, id: \.id) { g in
                        NavigationLink {
                            MigrateTitlesView(sourceName: g.name, titles: g.titles)
                        } label: {
                            HStack {
                                Text(g.name).lineLimit(1)
                                Spacer()
                                Text("\(g.titles.count)").foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                    }
                } footer: {
                    Text("Move titles to another source when one stops updating or goes offline. Reading progress comes along.")
                }
            }
        }
    }
}

private struct MigrateTitlesView: View {
    let sourceName: String
    let titles: [Manga]
    @Environment(TabRouter.self) private var router

    var body: some View {
        List(titles) { m in
            Button { router.push(MigrateRoute(mangaKey: m.key)) } label: {
                HStack(spacing: 12) {
                    RemoteImage(url: m.shownCover, maxPixel: 120)
                        .frame(width: 40, height: 60).clipShape(.rect(cornerRadius: 4))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(m.title).lineLimit(2)
                        let read = m.chapters.filter(\.read).count
                        Text("\(read)/\(m.chapters.count) chapters read").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "arrow.triangle.swap").foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
        }
        .navigationTitle(sourceName)
        .navigationBarTitleDisplayMode(.inline)
    }
}
