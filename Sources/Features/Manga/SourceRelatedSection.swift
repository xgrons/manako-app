import SwiftUI
import SwiftData

/// Similar titles on the title's own source (Komikku's related titles; extensions have no API for it):
/// AniList's similar series looked up on this source, so they open ready to read, and the source searched with this
/// title's name, which finds other seasons and spin-offs. Loads when opened; kept for the session.
struct SourceRelatedSection: View {
    let manga: Manga
    let source: InstalledSource
    @Environment(\.modelContext) private var context
    @State private var open = false
    @State private var result: SourceRelated.Found?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation { open.toggle() }
            } label: {
                HStack {
                    Label("More on \(source.name)", systemImage: "sparkles.rectangle.stack").font(.subheadline.weight(.semibold))
                    Spacer()
                    Image(systemName: open ? "chevron.up" : "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if open {
                if let r = result {
                    if r.similar.isEmpty && r.related.isEmpty {
                        Text("Nothing found on \(source.name).").font(.footnote).foregroundStyle(.secondary)
                    }
                    strip("Similar", r.similar)
                    strip("Same name", r.related)
                } else {
                    HStack(spacing: 8) { ProgressView(); Text("Searching \(source.name)…").font(.footnote).foregroundStyle(.secondary) }
                }
            }
        }
        .padding(.vertical, 4)
        .task(id: open) {
            guard open, result == nil else { return }
            result = await SourceRelated.find(manga, source: source, context: context)
        }
    }

    @ViewBuilder private func strip(_ title: String, _ items: [SMangaItem]) -> some View {
        if !items.isEmpty {
            Text(title).font(.caption).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(items) { item in
                        NavigationLink(value: MangaRoute(sourceId: source.id, url: item.url, title: item.title, cover: item.cover, memo: item.memo)) {
                            CoverCard(title: item.title, coverURL: item.cover, referer: source.baseURL).frame(width: 96)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

@MainActor
enum SourceRelated {
    struct Found { var similar: [SMangaItem]; var related: [SMangaItem] }
    private static var cache: [String: Found] = [:]

    static func find(_ manga: Manga, source: InstalledSource, context: ModelContext) async -> Found {
        if let f = cache[manga.key] { return f }
        var found = Found(similar: [], related: [])
        // Same name: the title without season/part numbers and brackets.
        let base = manga.title
            .replacingOccurrences(of: #"\(.*?\)|\[.*?\]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\b(season|part|s)\s*\d+\b|\d+$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if base.count >= 2, let items = try? await SourceRouter.search(source, query: base, page: 1, context: context).items {
            found.related = items.filter { $0.url != manga.url }.prefix(12).map { $0 }
        }
        // Similar: AniList's recommendations that this source has.
        if let id = manga.anilistId, id > 0, let media = try? await AniList.media(id) {
            for rec in media.similar.prefix(8) where !Task.isCancelled {
                let names = rec.allTitles
                guard let query = rec.title.english ?? rec.title.romaji else { continue }
                if let items = try? await SourceRouter.search(source, query: query, page: 1, context: context).items,
                   let hit = items.first(where: { item in names.contains { AniList.sameTitle(item.title, $0) } }),
                   !found.similar.contains(where: { $0.url == hit.url }) {
                    found.similar.append(hit)
                }
            }
        }
        found.related.removeAll { r in found.similar.contains { $0.url == r.url } }
        cache[manga.key] = found
        return found
    }
}
