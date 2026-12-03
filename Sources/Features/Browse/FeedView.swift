import SwiftUI
import SwiftData

/// One row of the Feed (TachiyomiSY / Komikku): a source's Latest or Popular list, or one of its saved searches.
nonisolated struct FeedEntry: Codable, Identifiable, Hashable, Sendable {
    enum Kind: Codable, Hashable, Sendable { case latest, popular, saved(UUID) }
    var id = UUID()
    var sourceId: String
    var kind: Kind

    static let key = "feedEntries"
    static func load() -> [FeedEntry] {
        guard let d = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([FeedEntry].self, from: d)) ?? []
    }
    static func save(_ e: [FeedEntry]) {
        if let d = try? JSONEncoder().encode(e) { UserDefaults.standard.set(d, forKey: key) }
    }

    func label(_ saved: [SavedSearch]) -> String {
        switch kind {
        case .latest: "Latest"
        case .popular: "Popular"
        case .saved(let id): saved.first { $0.id == id }?.name ?? "Saved search"
        }
    }
}

/// Results kept while the app runs, so switching tabs doesn't reload the feed (10 minutes).
@MainActor
private enum FeedCache {
    static var results: [UUID: (Date, Result<[SMangaItem], Error>)] = [:]
    static func fresh(_ id: UUID) -> Result<[SMangaItem], Error>? {
        guard let (date, r) = results[id], date.timeIntervalSinceNow > -600 else { return nil }
        return r
    }
}

struct FeedView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \InstalledSource.name) private var allSources: [InstalledSource]
    @State private var entries = FeedEntry.load()
    @State private var results: [UUID: Result<[SMangaItem], Error>] = [:]
    @State private var editing = false
    @AppStorage(SettingsKeys.hideInLibrary) private var hideInLibrary = false
    @Query(filter: #Predicate<Manga> { $0.inLibrary }) private var library: [Manga]

    var body: some View {
        Group {
            if entries.isEmpty {
                VStack(spacing: 12) {
                    EmptyStateView(face: "(・_・)", message: "Your feed is empty.\nAdd the Latest lists or saved searches of the sources you follow.")
                    Button("Add to feed") { editing = true }.buttonStyle(.borderedProminent)
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        ForEach(entries) { e in row(e) }
                    }
                    .padding(.vertical)
                }
                .refreshable { await load(force: true) }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { editing = true } label: { Image(systemName: "slider.horizontal.3") }.accessibilityLabel("Edit feed")
            }
        }
        .sheet(isPresented: $editing, onDismiss: {
            entries = FeedEntry.load()
            Task { await load(force: false) }
        }) { FeedEditor(sources: allSources) }
        .task { await load(force: false) }
    }

    private func source(_ id: String) -> InstalledSource? { allSources.first { $0.id == id } }

    @ViewBuilder private func row(_ e: FeedEntry) -> some View {
        if let s = source(e.sourceId) {
            VStack(alignment: .leading, spacing: 8) {
                NavigationLink(value: SourceRoute(sourceId: s.id, initialQuery: nil)) {
                    HStack(spacing: 6) {
                        Text(s.name).font(.headline)
                        Text(e.label(SavedSearch.load(s.id))).font(.subheadline).foregroundStyle(.secondary)
                        Image(systemName: "chevron.forward").font(.caption)
                    }
                }
                .buttonStyle(.plain)
                .padding(.horizontal)
                switch results[e.id] {
                case nil: ProgressView().padding(.horizontal).frame(height: 60)
                case .failure(let err): Text(err.localizedDescription).font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
                case .success(let items) where items.isEmpty: Text("Nothing here").font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
                case .success(let items):
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 8) {
                            let keys = hideInLibrary ? Set(library.map(\.key)) : []
                            ForEach(items.filter { !keys.contains(Manga.makeKey(sourceId: s.id, url: $0.url)) }.prefix(24)) { item in
                                NavigationLink(value: MangaRoute(sourceId: s.id, url: item.url, title: item.title, cover: item.cover, memo: item.memo)) {
                                    CoverCard(title: item.title, coverURL: item.cover, referer: s.baseURL).frame(width: 110)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal)
                    }
                }
            }
        }
    }

    /// Two rows at a time, top first (sources behind web views can't all load at once).
    private func load(force: Bool) async {
        var todo: [FeedEntry] = []
        for e in entries {
            if !force, let r = FeedCache.fresh(e.id) { results[e.id] = r } else { if force { results[e.id] = nil }; todo.append(e) }
        }
        // Lane 0 takes rows 0, 2, 4…; lane 1 takes 1, 3, 5…
        async let a: Void = lane(todo, from: 0)
        async let b: Void = lane(todo, from: 1)
        _ = await (a, b)
    }

    private func lane(_ todo: [FeedEntry], from start: Int) async {
        for i in stride(from: start, to: todo.count, by: 2) where !Task.isCancelled { await fetch(todo[i]) }
    }

    private func fetch(_ e: FeedEntry) async {
        guard let s = source(e.sourceId) else { return }
        let r: Result<[SMangaItem], Error>
        do {
            switch e.kind {
            case .latest: r = .success(try await SourceRouter.home(s, latest: true, page: 1, context: context).items)
            case .popular: r = .success(try await SourceRouter.home(s, latest: false, page: 1, context: context).items)
            case .saved(let id):
                guard let saved = SavedSearch.load(s.id).first(where: { $0.id == id }) else { r = .success([]); break }
                r = .success(try await SourceRouter.search(s, query: saved.query, page: 1,
                                                           filters: saved.filters.isEmpty ? nil : saved.filters, context: context).items)
            }
        } catch { r = .failure(error) }
        FeedCache.results[e.id] = (.now, r)
        results[e.id] = r
    }
}

/// Add, remove and reorder feed rows.
private struct FeedEditor: View {
    let sources: [InstalledSource]
    @Environment(\.dismiss) private var dismiss
    @State private var entries = FeedEntry.load()
    @State private var adding: InstalledSource?

    var body: some View {
        NavigationStack {
            List {
                Section("In your feed") {
                    if entries.isEmpty { Text("Nothing yet").foregroundStyle(.secondary) }
                    ForEach(entries) { e in
                        VStack(alignment: .leading) {
                            Text(sources.first { $0.id == e.sourceId }?.name ?? e.sourceId)
                            Text(e.label(SavedSearch.load(e.sourceId))).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .onDelete { entries.remove(atOffsets: $0); FeedEntry.save(entries) }
                    .onMove { entries.move(fromOffsets: $0, toOffset: $1); FeedEntry.save(entries) }
                }
                Section("Add from a source") {
                    ForEach(sources.filter { $0.enabled }) { s in
                        Button { adding = s } label: {
                            HStack { Text(s.name).foregroundStyle(.primary); Spacer(); Text(SourceLanguages.name(s.lang)).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            .navigationTitle("Feed")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .confirmationDialog(adding?.name ?? "", isPresented: Binding(get: { adding != nil }, set: { if !$0 { adding = nil } }),
                                titleVisibility: .visible) {
                if let s = adding {
                    Button("Latest") { add(s, .latest) }
                    Button("Popular") { add(s, .popular) }
                    ForEach(SavedSearch.load(s.id)) { saved in
                        Button("Saved search: \(saved.name)") { add(s, .saved(saved.id)) }
                    }
                }
            }
        }
    }

    private func add(_ s: InstalledSource, _ kind: FeedEntry.Kind) {
        if !entries.contains(where: { $0.sourceId == s.id && $0.kind == kind }) {
            entries.append(FeedEntry(sourceId: s.id, kind: kind))
            FeedEntry.save(entries)
        }
        adding = nil
    }
}
