import SwiftUI
import SwiftData

struct BatchMigrateRoute: Hashable { let keys: [String] }

/// Batch migration (J2K, SY): many titles at once. Pick target sources in priority order; each title goes to the
/// first of them that has it (same name, or one of its other names from AniList) with chapters. Either moves the
/// reading progress there or adds it as a merged source.
struct BatchMigrateView: View {
    let route: BatchMigrateRoute
    @Environment(\.modelContext) private var context
    @Query(filter: #Predicate<InstalledSource> { $0.enabled }, sort: \InstalledSource.name) private var sources: [InstalledSource]
    @AppStorage("batchMigrateTargets") private var savedTargets = ""
    @AppStorage("batchMigrateMerge") private var merge = false
    @State private var targets: [String] = []
    @State private var copyProgress = true
    @State private var removeOld = true
    @State private var status: [String: Status] = [:]
    @State private var running = false
    @State private var started = false

    enum Status: Equatable {
        case waiting, searching(String), done(String), notFound, failed(String)
        var text: String {
            switch self {
            case .waiting: "Waiting"
            case .searching(let s): "Searching \(s)…"
            case .done(let s): s
            case .notFound: "Not found on the chosen sources"
            case .failed(let e): e
            }
        }
    }

    private var titles: [Manga] { route.keys.compactMap { MangaRepository.manga(key: $0, context: context) } }

    var body: some View {
        List {
            if !started {
                Section {
                    Picker("Mode", selection: $merge) {
                        Text("Move to the new source").tag(false)
                        Text("Add as a merged source").tag(true)
                    }
                    if !merge {
                        Toggle("Copy reading progress", isOn: $copyProgress)
                        Toggle("Remove the old entries", isOn: $removeOld)
                    }
                } footer: {
                    Text(merge ? "Each title keeps its source and gets the match's chapters added (Merge sources)."
                               : "Each title moves to the first source below that has it with chapters.")
                }
                Section {
                    ForEach(targets, id: \.self) { id in
                        HStack {
                            Text(name(id))
                            Spacer()
                            Button { targets.removeAll { $0 == id }; save() } label: { Image(systemName: "minus.circle.fill").foregroundStyle(.red) }
                                .buttonStyle(.plain)
                        }
                    }
                    .onMove { targets.move(fromOffsets: $0, toOffset: $1); save() }
                    Menu {
                        ForEach(sources.filter { !targets.contains($0.id) }) { s in
                            Button("\(s.name) (\(SourceLanguages.name(s.lang)))") { targets.append(s.id); save() }
                        }
                    } label: { Label("Add a source", systemImage: "plus.circle") }
                } header: { Text("Target sources, first to last") } footer: {
                    Text("Drag to change the order. A title's own source is skipped.")
                }
            }
            Section("\(titles.count) titles") {
                ForEach(titles, id: \.key) { m in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(m.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        HStack(spacing: 6) {
                            Text(name(m.sourceId))
                            if let s = status[m.key] { Text("· \(s.text)").foregroundStyle(color(s)) }
                        }
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
        }
        .environment(\.editMode, .constant(started ? .inactive : .active))
        .navigationTitle("Migrate \(titles.count) titles")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if running { ProgressView() } else if !started {
                    Button("Start") { Task { await run() } }.disabled(targets.isEmpty)
                }
            }
        }
        .onAppear {
            if targets.isEmpty { targets = savedTargets.split(separator: ",").map(String.init).filter { id in sources.contains { $0.id == id } } }
        }
    }

    private func name(_ id: String) -> String { sources.first { $0.id == id }?.name ?? MangaRepository.source(id: id, context: context)?.name ?? id }
    private func save() { savedTargets = targets.joined(separator: ",") }
    private func color(_ s: Status) -> Color {
        switch s { case .done: .green; case .notFound, .failed: .orange; default: .secondary }
    }

    private func run() async {
        started = true; running = true
        defer { running = false }
        let list = titles
        for m in list { status[m.key] = .waiting }
        for m in list {
            var names = [m.title]
            var triedAlternates = false
            var moved = false
            for id in targets where id != m.sourceId && !m.mergedKeys.contains(where: { $0.hasPrefix(id + "|") }) {
                guard let src = sources.first(where: { $0.id == id }) else { continue }
                status[m.key] = .searching(src.name)
                var hit: SMangaItem?
                var i = 0
                while i < names.count, hit == nil, !Task.isCancelled {
                    let q = names[i]
                    if let items = try? await SourceRouter.search(src, query: q, page: 1, context: context).items {
                        hit = items.first { item in names.contains { AniList.sameTitle(item.title, $0) } }
                    }
                    i += 1
                    // Nothing under the title: also try its other names (Arabic and Korean sites often use them).
                    if i == names.count, hit == nil, !triedAlternates {
                        triedAlternates = true
                        names += await GlobalSearchView.otherNames(m.title, given: []).prefix(3)
                    }
                }
                guard let item = hit else { continue }
                do {
                    let target = MangaRepository.upsert(sourceId: src.id, url: item.url, title: item.title, cover: item.cover, memo: item.memo, context: context)
                    try await MangaRepository.refresh(target, details: false, save: false, context: context)
                    guard !target.chapters.isEmpty else { continue }
                    let summary = GlobalSearchView.summary(target.chapters.map(\.number))
                    if merge {
                        MangaRepository.attach(target, to: m, context: context)
                        status[m.key] = .done("Merged \(src.name) · \(summary)")
                    } else {
                        MangaRepository.moveProgress(from: m, to: target, copyProgress: copyProgress, removeOld: removeOld, context: context)
                        status[m.key] = .done("Moved to \(src.name) · \(summary)")
                    }
                    moved = true
                    break
                } catch {
                    status[m.key] = .failed("\(src.name): \(error.localizedDescription)")
                }
            }
            if !moved, case .searching = status[m.key] ?? .waiting { status[m.key] = .notFound }
            if !moved, status[m.key] == .waiting { status[m.key] = .notFound }
        }
        try? context.save()
    }
}
