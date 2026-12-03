import SwiftUI
import SwiftData

/// One source: Popular / Latest / Search results in a paged cover grid.
struct SourceBrowseView: View {
    let route: SourceRoute
    @Environment(\.modelContext) private var context
    @State private var mode: Mode
    @State private var query = ""
    @State private var submittedQuery = ""
    @State private var items: [SMangaItem] = []
    @AppStorage(SettingsKeys.hideInLibrary) private var hideInLibrary = false
    @State private var page = 1
    @State private var hasNext = true
    @State private var loading = false
    @State private var error: Error?
    @Environment(TabRouter.self) private var router
    /// The extension's filters: as the user set them, and as they came (to tell whether any are active).
    @State private var filters: [SourceFilter] = []
    @State private var defaultFilters: [SourceFilter] = []
    @State private var appliedFilters: [SourceFilter]?
    @State private var showFilters = false
    @State private var saved: [SavedSearch] = []

    enum Mode: String, CaseIterable, Identifiable { case popular = "Popular", latest = "Latest"; var id: String { rawValue } }

    init(route: SourceRoute) {
        self.route = route
        _mode = State(initialValue: route.initialQuery == "latest" ? .latest : .popular)
    }

    private var source: InstalledSource? { MangaRepository.source(id: route.sourceId, context: context) }

    var body: some View {
        ScrollView {
            if submittedQuery.isEmpty && appliedFilters == nil {
                Picker("Mode", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
            } else {
                HStack {
                    Text(appliedFilters != nil ? "Filtered results" : "Search results").font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear") { clearSearch() }.font(.footnote)
                }
                .padding(.horizontal)
            }
            if !saved.isEmpty {
                // Saved searches (query + filters) as chips.
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(saved) { sv in
                            Button(sv.name) { run(sv) }
                                .font(.footnote.weight(.medium))
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(.quaternary, in: .capsule)
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button("Delete", systemImage: "trash", role: .destructive) {
                                        saved.removeAll { $0.id == sv.id }; SavedSearch.save(saved, route.sourceId)
                                    }
                                }
                        }
                    }
                    .padding(.horizontal)
                }
            }
            if let error, items.isEmpty {
                ErrorStateView(error: error, source: source) { Task { await reload() } }
                    .frame(minHeight: 400)
            } else if items.isEmpty && !loading {
                EmptyStateView(face: "(・_・)", message: "No results.").frame(minHeight: 400)
            }
            let shown = hideInLibrary ? items.filter { !isInLibrary($0) } : items
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), spacing: 8)], spacing: 8) {
                ForEach(shown) { item in
                    NavigationLink(value: MangaRoute(sourceId: route.sourceId, url: item.url, title: item.title, cover: item.cover, memo: item.memo)) {
                        CoverCard(title: item.title, coverURL: item.cover, referer: source?.baseURL,
                                  inLibrary: isInLibrary(item))
                    }
                    .buttonStyle(.plain)
                    .onAppear { if item == shown.last { Task { await loadMore() } } }
                }
            }
            .padding(.horizontal, 8)
            if loading { ProgressView().padding() }
        }
        .navigationTitle(source?.name ?? "Source")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Search \(source?.name ?? "")")
        .onSubmit(of: .search) { submittedQuery = query; Task { await reload() } }
        .onChange(of: query) { _, new in if new.isEmpty && !submittedQuery.isEmpty { submittedQuery = ""; Task { await reload() } } }
        .onChange(of: mode) { Task { await reload() } }
        .task {
            if items.isEmpty { await reload() }
            #if DEBUG
            if DebugHooks.openFirstManga, let f = items.first {
                router.push(MangaRoute(sourceId: route.sourceId, url: f.url, title: f.title, cover: f.cover, memo: f.memo))
            }
            #endif
        }

        .refreshable { await reload() }
        .toolbar {
            if source?.isMihon == true {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showFilters = true } label: {
                        Image(systemName: appliedFilters != nil ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    }
                    .accessibilityLabel("Filters")
                    .disabled(filters.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Source settings", systemImage: "gearshape") { router.push(SourceSettingsRoute(sourceId: route.sourceId)) }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
        }
        .sheet(isPresented: $showFilters) {
            SourceFilterSheet(filters: $filters, defaults: defaultFilters, apply: applyFilters) { name in
                saved.append(SavedSearch(name: name, query: submittedQuery, filters: filters))
                SavedSearch.save(saved, route.sourceId)
            }
        }
        .task {
            saved = SavedSearch.load(route.sourceId)
            guard filters.isEmpty, let src = source, src.isMihon,
                  let f = try? await SourceRouter.filters(src, context: context) else { return }
            filters = f; defaultFilters = f
        }
    }

    private func applyFilters() {
        appliedFilters = filters == defaultFilters ? nil : filters
        submittedQuery = query
        Task { await reload() }
    }

    private func run(_ sv: SavedSearch) {
        query = sv.query; submittedQuery = sv.query
        if sv.filters.count == defaultFilters.count || defaultFilters.isEmpty { filters = sv.filters }
        appliedFilters = sv.filters == defaultFilters ? nil : sv.filters
        Task { await reload() }
    }

    private func clearSearch() {
        query = ""; submittedQuery = ""; appliedFilters = nil; filters = defaultFilters
        Task { await reload() }
    }

    private func isInLibrary(_ item: SMangaItem) -> Bool {
        MangaRepository.manga(key: Manga.makeKey(sourceId: route.sourceId, url: item.url), context: context)?.inLibrary ?? false
    }

    private func reload() async {
        items = []; page = 1; hasNext = true; error = nil
        await loadMore()
    }

    private func loadMore() async {
        guard !loading, hasNext, let src = source else { return }
        loading = true; defer { loading = false }
        do {
            let r = submittedQuery.isEmpty && appliedFilters == nil
                ? try await SourceRouter.home(src, latest: mode == .latest, page: page, context: context)
                : try await SourceRouter.search(src, query: submittedQuery, page: page, filters: appliedFilters, context: context)
            let known = Set(items.map(\.url))
            items += r.items.filter { !known.contains($0.url) }
            hasNext = r.hasNext && !r.items.isEmpty
            page += 1
        } catch {
            self.error = error
            hasNext = false
        }
    }
}

/// Search every enabled source in parallel, with cancellation (plan §5).
struct GlobalSearchView: View {
    let query: String
    /// Other names for the title (AniList). Sources that find nothing for `query` are tried with these, in order.
    var alternatives: [String] = []
    /// Leave this source out (migration searches every source but the current one).
    var excluding: String? = nil
    /// When set, tapping a result calls this instead of opening the title (migration).
    var onPick: ((InstalledSource, SMangaItem) -> Void)? = nil
    @Query(filter: #Predicate<InstalledSource> { $0.enabled }, sort: \InstalledSource.name) private var allSources: [InstalledSource]
    @Environment(\.modelContext) private var context
    @AppStorage(SettingsKeys.sourceLanguages) private var languages = SourceLanguages.defaultValue
    /// In the search language order (More › Search order), then by name.
    private var sources: [InstalledSource] {
        let order = SourceLanguages.searchOrder
        return allSources.filter { $0.id != excluding && SourceLanguages.includes($0.lang, in: languages) }
            .sorted {
                let a = SourceLanguages.searchRank($0.lang, in: order), b = SourceLanguages.searchRank($1.lang, in: order)
                return a != b ? a < b : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
    }
    @State private var results: [String: Result<[SMangaItem], Error>] = [:]
    /// Sources whose results came from another name of the title (shown under the source name).
    @State private var matchedAs: [String: String] = [:]
    @State private var alternates: [String]?
    private var counts: ChapterCountStore { .shared }
    /// This search in `GlobalSearchCache`.
    private var cacheKey: String { "\(query)|\(excluding ?? "")|\(onPick != nil)|\(alternatives.joined(separator: ","))" }
    /// Migration: shown above the results so the counts have something to compare with.
    var current: String? = nil

    /// The title's other names: the ones given, else AniList's for its best match (only when that match really
    /// carries this name, so an unrelated series isn't searched for).
    static func otherNames(_ query: String, given: [String]) async -> [String] {
        if !given.isEmpty { return given }
        guard let m = await AniList.bestMatch(query) else { return [] }
        return m.allTitles.filter { AniList.normalized($0) != AniList.normalized(query) }
    }

    /// Latest chapter number + distinct chapter count (several groups' releases of one number count once).
    static func summary(_ all: [Double?]) -> String {
        guard !all.isEmpty else { return "No chapters" }
        let numbers = Set(all.compactMap { $0 }.filter { $0 >= 0 })
        let count = numbers.isEmpty ? all.count : numbers.count
        guard let top = numbers.max() else { return "\(count) ch" }
        let n = top.rounded() == top ? String(Int(top)) : String(top)
        return "Ch \(n) · \(count)"
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if let current {
                    Label(current, systemImage: "book").font(.subheadline).foregroundStyle(.secondary).padding(.horizontal)
                }
                ForEach(sources) { s in
                    VStack(alignment: .leading, spacing: 8) {
                        NavigationLink(value: SourceRoute(sourceId: s.id, initialQuery: nil)) {
                            HStack { Text(s.name).font(.headline); Image(systemName: "chevron.forward").font(.caption) }
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal)
                        if let alt = matchedAs[s.id] {
                            Text("Found as “\(alt)”").font(.caption).foregroundStyle(.secondary).padding(.horizontal)
                        }
                        switch results[s.id] {
                        case nil: ProgressView().padding(.horizontal)
                        case .failure(let e): Text(e.localizedDescription).font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
                        case .success(let items) where items.isEmpty: Text("No results").font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
                        case .success(let items):
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 8) {
                                    ForEach(items.prefix(20)) { item in
                                        let card = CoverCard(title: item.title, coverURL: item.cover, referer: s.baseURL,
                                                             badge: counts.info[ChapterCountStore.key(s, item)]).frame(width: 110)
                                            .onAppear { counts.request(s, item) }
                                        if let onPick {
                                            Button { onPick(s, item) } label: { card }
                                                .buttonStyle(.plain)
                                        } else {
                                            NavigationLink(value: MangaRoute(sourceId: s.id, url: item.url, title: item.title, cover: item.cover, memo: item.memo)) {
                                                card
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                                .padding(.horizontal)
                            }
                        }
                    }
                }
            }
            .padding(.vertical)
        }
        .navigationTitle(onPick == nil ? "“\(query)”" : "Migrate")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: query) {
            // Coming back from a result: show what was found and only search the sources that hadn't answered.
            let key = cacheKey
            let cached = GlobalSearchCache.shared.entry(key)
            results = cached?.results ?? [:]
            matchedAs = cached?.matchedAs ?? [:]
            alternates = cached?.alternates ?? (alternatives.isEmpty ? nil : alternatives)
            // Sequential for now: the engine keeps at most 2 web view islands alive (plan §3.3).
            for s in sources where results[s.id] == nil {
                if Task.isCancelled { break }
                do {
                    var items = try await SourceRouter.search(s, query: query, page: 1, context: context).items
                    if Task.isCancelled { break }
                    // K2: nothing under this name? Try the title's other names (Arabic and Korean sites often
                    // list a series under its English, romanised or Korean name).
                    if items.isEmpty {
                        if alternates == nil { alternates = await Self.otherNames(query, given: alternatives) }
                        for alt in (alternates ?? []).prefix(4) where !Task.isCancelled {
                            if let found = try? await SourceRouter.search(s, query: alt, page: 1, context: context).items, !found.isEmpty {
                                items = found; matchedAs[s.id] = alt; break
                            }
                        }
                    }
                    if Task.isCancelled { break }
                    results[s.id] = .success(items)
                } catch {
                    if Task.isCancelled || error is CancellationError { break }
                    results[s.id] = .failure(error)
                }
                let (r, m, a) = (results, matchedAs, alternates)
                GlobalSearchCache.shared.store(key) { $0.results = r; $0.matchedAs = m; $0.alternates = a }
            }
        }
    }
}
