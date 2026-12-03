import SwiftUI
import SwiftData

struct AniListRoute: Hashable { let id: Int }
/// A whole Discover list ("Trending now ›").
struct AniListListRoute: Hashable { let list: AniList.List; let country: AniList.Country }

/// The Discover tab: its own search (AniList) over the Discover lists.
struct DiscoverTab: View {
    @State private var text = ""
    @State private var submitted = ""
    var body: some View {
        DiscoverView(query: submitted)
            .navigationTitle("Discover")
            .searchable(text: $text, prompt: "Search AniList")
            .onSubmit(of: .search) { submitted = text }
            .onChange(of: text) { _, q in if q.isEmpty { submitted = "" } }
    }
}

/// One Discover list in full, as a grid that loads more as you scroll.
struct DiscoverListView: View {
    let route: AniListListRoute
    @AppStorage(SettingsKeys.showNSFW) private var showNSFW = false
    @State private var items: [AniList.Media] = []
    @State private var page = 1
    @State private var more = true
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), spacing: 8)], spacing: 8) {
                ForEach(items) { m in
                    NavigationLink(value: AniListRoute(id: m.id)) {
                        CoverCard(title: m.displayTitle, coverURL: m.coverImage?.large,
                                  badge: m.averageScore.map { String(format: "★ %.1f", Double($0) / 10) })
                    }
                    .buttonStyle(.plain)
                    .onAppear { if m == items.last { Task { await load() } } }
                }
            }
            .padding(.horizontal, 8)
            if loading { ProgressView().padding() }
            if let error { Text(error).font(.footnote).foregroundStyle(.red).padding() }
        }
        .navigationTitle("\(route.list.label) · \(route.country.label)")
        .navigationBarTitleDisplayMode(.inline)
        .task { if items.isEmpty { await load() } }
    }

    private func load() async {
        guard more, !loading else { return }
        loading = true; defer { loading = false }
        do {
            let next = try await AniList.list(route.list, country: route.country, adult: showNSFW, page: page)
            let known = Set(items.map(\.id))
            items += next.filter { !known.contains($0.id) }
            more = next.count >= 30
            page += 1
        } catch { self.error = "AniList: \(error.localizedDescription)" }
    }
}

/// Kenmei-style Discover (K1), from AniList: trending, popular, highest rated and new releases, for manhwa,
/// manga, manhua or all. Tapping a title opens its AniList page; from there "Find in my sources" searches every
/// installed source with all its names.
struct DiscoverView: View {
    /// Text submitted in Browse's search field while Discover is showing.
    var query: String
    @AppStorage("discoverCountry") private var country: AniList.Country = .manhwa
    @AppStorage(SettingsKeys.showNSFW) private var showNSFW = false
    @State private var lists: [AniList.List: [AniList.Media]] = [:]
    @State private var results: [AniList.Media]?
    @State private var error: String?

    var body: some View {
        ScrollView {
            Picker("Type", selection: $country) { ForEach(AniList.Country.allCases) { Text($0.label).tag($0) } }
                .pickerStyle(.segmented).padding(.horizontal)
            if let error { Text(error).font(.footnote).foregroundStyle(.red).padding() }
            if let results {
                grid(results, title: "AniList results for “\(query)”")
            } else {
                LazyVStack(alignment: .leading, spacing: 20) {
                    ForEach(AniList.List.allCases) { l in
                        VStack(alignment: .leading, spacing: 8) {
                            NavigationLink(value: AniListListRoute(list: l, country: country)) {
                                HStack(spacing: 4) {
                                    Text(l.label).font(.headline)
                                    Image(systemName: "chevron.forward").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                                    Spacer()
                                    Text("See all").font(.subheadline).foregroundStyle(.tint)
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal)
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 10) {
                                    if let items = lists[l] {
                                        ForEach(items) { m in card(m).frame(width: 112) }
                                    } else {
                                        ForEach(0..<5, id: \.self) { _ in
                                            RoundedRectangle(cornerRadius: Theme.coverRadius).fill(.quaternary)
                                                .aspectRatio(Theme.coverAspect, contentMode: .fit).frame(width: 112)
                                        }
                                    }
                                }
                                .padding(.horizontal)
                            }
                        }
                    }
                    Text("Lists from AniList.").font(.caption2).foregroundStyle(.secondary).padding(.horizontal)
                }
                .padding(.vertical, 8)
            }
        }
        .task(id: country) { await loadLists() }
        .task(id: query) { await search() }
        .refreshable { lists = [:]; await loadLists() }
    }

    private func grid(_ items: [AniList.Media], title: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).padding(.horizontal)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), spacing: 8)], spacing: 8) {
                ForEach(items) { card($0) }
            }
            .padding(.horizontal, 8)
        }
    }

    private func card(_ m: AniList.Media) -> some View {
        NavigationLink(value: AniListRoute(id: m.id)) {
            CoverCard(title: m.displayTitle, coverURL: m.coverImage?.large,
                      badge: m.averageScore.map { String(format: "★ %.1f", Double($0) / 10) })
        }
        .buttonStyle(.plain)
    }

    private func loadLists() async {
        error = nil
        for l in AniList.List.allCases {
            do { lists[l] = try await AniList.list(l, country: country, adult: showNSFW) }
            catch { self.error = "AniList: \(error.localizedDescription)" }
        }
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { results = nil; return }
        do { results = try await AniList.search(q, limit: 30) } catch { self.error = "AniList: \(error.localizedDescription)" }
    }
}

/// One AniList title: score, status, tags, synopsis, its other names, similar series (K3/K4) and
/// "Find in my sources" (K2: every source searched with all its names).
struct AniListDetailView: View {
    let id: Int
    @State private var media: AniList.Media?
    @State private var error: String?
    @State private var showAllTags = false
    @Environment(TabRouter.self) private var router

    var body: some View {
        ScrollView {
            if let m = media {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 14) {
                        RemoteImage(url: m.coverImage?.large, maxPixel: 360)
                            .aspectRatio(Theme.coverAspect, contentMode: .fit).frame(width: 120)
                            .clipShape(.rect(cornerRadius: Theme.coverRadius))
                        VStack(alignment: .leading, spacing: 6) {
                            Text(m.displayTitle).font(.title3.weight(.bold)).textSelection(.enabled)
                            AniListFacts(media: m)
                        }
                    }
                    Button {
                        router.push(GlobalSearchRoute(query: m.allTitles.first ?? m.displayTitle, alternatives: Array(m.allTitles.dropFirst())))
                    } label: {
                        Label("Find in my sources", systemImage: "magnifyingglass").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    AniListTagsView(media: m)
                    if !m.plainDescription.isEmpty {
                        Text(m.plainDescription).font(.callout).foregroundStyle(.secondary)
                    }
                    if m.allTitles.count > 1 {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Also known as").font(.headline)
                            ForEach(m.allTitles.dropFirst(), id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled) }
                        }
                    }
                    SimilarStrip(items: m.similar)
                }
                .padding()
            } else if let error {
                Text(error).foregroundStyle(.red).padding()
            } else {
                ProgressView().padding(40)
            }
        }
        .navigationTitle(media?.displayTitle ?? "AniList")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do { media = try await AniList.media(id) } catch { self.error = "AniList: \(error.localizedDescription)" }
        }
    }
}

/// Score · status · chapters · type.
struct AniListFacts: View {
    let media: AniList.Media
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let s = media.averageScore {
                Label("\(Double(s) / 10, specifier: "%.1f") / 10 on AniList", systemImage: "star.fill").foregroundStyle(.orange)
            }
            Text([media.kind, media.status.map { $0.replacingOccurrences(of: "_", with: " ").capitalized },
                  media.chapters.map { "\($0) chapters" }].compactMap { $0 }.joined(separator: " · "))
                .foregroundStyle(.secondary)
        }
        .font(.footnote)
    }
}

/// Genres and the strongest non-spoiler tags.
struct AniListTagsView: View {
    let media: AniList.Media
    var body: some View {
        let tags = (media.genres ?? []) + (media.tags ?? []).filter { $0.isMediaSpoiler != true && ($0.rank ?? 0) >= 60 }.map(\.name)
        if !tags.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(tags.prefix(14), id: \.self) { t in
                        Text(t).font(.caption).padding(.horizontal, 10).padding(.vertical, 5).background(.quaternary, in: .capsule)
                    }
                }
            }
        }
    }
}

/// "Similar series" (AniList recommendations).
struct SimilarStrip: View {
    let items: [AniList.Media]
    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Similar series").font(.headline)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(items) { m in
                            NavigationLink(value: AniListRoute(id: m.id)) {
                                CoverCard(title: m.displayTitle, coverURL: m.coverImage?.large,
                                          badge: m.averageScore.map { String(format: "★ %.1f", Double($0) / 10) })
                                    .frame(width: 100)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }
}


/// On a title page (K3/K4): its AniList score, tags and similar series, matched once by name and remembered.
struct AniListSection: View {
    let manga: Manga
    @Environment(\.modelContext) private var context
    @State private var media: AniList.Media?

    var body: some View {
        Group {
            if let m = media {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        AniListFacts(media: m)
                        Spacer()
                        Menu {
                            NavigationLink(value: AniListRoute(id: m.id)) { Label("Open AniList page", systemImage: "info.circle") }
                            Button("Not this title", systemImage: "xmark.circle", role: .destructive) {
                                manga.anilistId = -1; try? context.save(); media = nil
                            }
                        } label: { Image(systemName: "ellipsis.circle").foregroundStyle(.secondary) }
                    }
                    AniListTagsView(media: m)
                    SimilarStrip(items: m.similar)
                }
                .padding(.vertical, 6)
            }
        }
        .task(id: manga.key) { await load() }
    }

    private func load() async {
        if manga.anilistId == -1 { return }
        if manga.anilistId == nil {
            guard let hit = await AniList.bestMatch(manga.title) else {
                if manga.inLibrary { manga.anilistId = -1; try? context.save() }   // don't search again for library titles
                return
            }
            manga.anilistId = hit.id
            if manga.inLibrary { try? context.save() }
        }
        if let id = manga.anilistId, id > 0 { media = try? await AniList.media(id) }
    }
}
