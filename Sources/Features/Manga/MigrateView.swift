import SwiftUI
import SwiftData

/// Migration (Mihon): search the other sources for this title, pick the matching entry, then move to it with
/// the reading progress. The search text starts as the title and can be edited (titles differ between sources).
struct MigrateView: View {
    let route: MigrateRoute
    @Environment(\.modelContext) private var context
    @Environment(TabRouter.self) private var router
    @State private var query = ""
    @State private var editing = ""
    @State private var picked: (source: InstalledSource, item: SMangaItem)?
    @State private var copyProgress = true
    @State private var removeOld = true
    @State private var working = false
    @State private var error: String?

    private var manga: Manga? { MangaRepository.manga(key: route.mangaKey, context: context) }

    /// "Now: Ch 229 · 230 on Team X · read up to Ch 200" — what the other sources' counts are compared with.
    private var currentSummary: String? {
        guard let m = manga else { return nil }
        let src = MangaRepository.source(id: m.sourceId, context: context)?.name ?? "current source"
        var s = "Now: \(GlobalSearchView.summary(m.chapters.map(\.number))) on \(src)"
        if let last = m.chapters.filter(\.read).compactMap(\.number).max() {
            s += " · read to Ch \(last.rounded() == last ? String(Int(last)) : String(last))"
        }
        return s
    }

    var body: some View {
        GlobalSearchView(query: query, excluding: manga?.sourceId, onPick: { s, item in picked = (s, item) }, current: currentSummary)
            .id(query)
            .searchable(text: $editing, prompt: "Search other sources")
            .onSubmit(of: .search) { if !editing.isEmpty { query = editing } }
            .onAppear { if query.isEmpty { query = manga?.title ?? ""; editing = query } }
            .sheet(isPresented: Binding(get: { picked != nil }, set: { if !$0 { picked = nil } })) { confirm }
            .overlay { if working { ProgressView("Migrating…").padding().background(.regularMaterial, in: .rect(cornerRadius: 12)) } }
            .alert("Migration failed", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(error ?? "") }
    }

    private var confirm: some View {
        NavigationStack {
            Form {
                if let p = picked {
                    Section {
                        LabeledContent("From", value: manga?.title ?? "")
                        LabeledContent("To", value: "\(p.item.title) · \(p.source.name)")
                    }
                }
                Section {
                    Toggle("Copy reading progress", isOn: $copyProgress)
                    Toggle("Remove the old entry from the library", isOn: $removeOld)
                } footer: {
                    Text("Chapters up to the last one you read are marked as read on the new source, matched by chapter number.")
                }
            }
            .navigationTitle("Migrate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { picked = nil } }
                ToolbarItem(placement: .confirmationAction) { Button("Migrate") { Task { await migrate() } } }
            }
        }
        .presentationDetents([.medium])
    }

    private func migrate() async {
        guard let old = manga, let p = picked else { return }
        picked = nil
        working = true
        defer { working = false }
        do {
            let new = try await MangaRepository.migrate(old, to: p.source, item: p.item, copyProgress: copyProgress,
                                                        removeOld: removeOld, context: context)
            // Replace the migration screen and the old title with the new one.
            router.popToRoot()
            router.push(MangaRoute(sourceId: new.sourceId, url: new.url, title: new.title, cover: new.coverURL, memo: new.memo))
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Merge sources (TachiyomiSY): search the other sources for this title and add one as another source of it.
/// Chapters the title's sources are missing come from the added one.
struct MergeView: View {
    let route: MergeRoute
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var editing = ""
    @State private var picked: (source: InstalledSource, item: SMangaItem)?
    @State private var working = false
    @State private var error: String?

    private var manga: Manga? { MangaRepository.manga(key: route.mangaKey, context: context) }

    var body: some View {
        GlobalSearchView(query: query, excluding: manga?.sourceId, onPick: { s, item in picked = (s, item) },
                         current: manga.map { "Now: \(GlobalSearchView.summary($0.readingChapters.map(\.number)))" })
            .id(query)
            .navigationTitle("Merge")
            .searchable(text: $editing, prompt: "Search other sources")
            .onSubmit(of: .search) { if !editing.isEmpty { query = editing } }
            .onAppear { if query.isEmpty { query = manga?.title ?? ""; editing = query } }
            .confirmationDialog(picked.map { "Add \($0.item.title) from \($0.source.name)?" } ?? "",
                                isPresented: Binding(get: { picked != nil }, set: { if !$0 { picked = nil } }),
                                titleVisibility: .visible) {
                Button("Merge") { Task { await merge() } }
                Button("Cancel", role: .cancel) { picked = nil }
            } message: {
                Text("Its chapters fill the ones \(manga?.title ?? "this title") is missing. Unmerge any time from the title's ⋯ menu.")
            }
            .overlay { if working { ProgressView("Merging…").padding().background(.regularMaterial, in: .rect(cornerRadius: 12)) } }
            .alert("Merge failed", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(error ?? "") }
    }

    private func merge() async {
        guard let root = manga, let p = picked else { return }
        picked = nil
        working = true
        defer { working = false }
        do {
            try await MangaRepository.merge(root, with: p.source, item: p.item, context: context)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct MergeRoute: Hashable { let mangaKey: String }
