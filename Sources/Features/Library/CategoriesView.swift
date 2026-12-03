import SwiftUI
import SwiftData

/// Manage library categories (Mihon): add, rename, delete, drag to reorder. Deleting a category moves its titles
/// back to Default if they're in no other.
struct CategoriesView: View {
    @Query(sort: \MangaCategory.order) private var categories: [MangaCategory]
    @Query(filter: #Predicate<Manga> { $0.inLibrary }) private var library: [Manga]
    @Environment(\.modelContext) private var context
    @AppStorage(SettingsKeys.defaultCategory) private var defaultCategory = ""
    @State private var naming: MangaCategory?
    @State private var adding = false
    @State private var name = ""

    var body: some View {
        List {
            Section {
                ForEach(categories) { c in
                    HStack {
                        Text(c.name)
                        Spacer()
                        Text("\(library.filter { $0.categoryIDs.contains(c.id) }.count)").foregroundStyle(.secondary)
                    }
                    .contentShape(.rect)
                    .onTapGesture { name = c.name; naming = c }
                    .swipeActions {
                        Button("Delete", role: .destructive) { delete(c) }
                        Button("Rename") { name = c.name; naming = c }.tint(.orange)
                    }
                }
                .onMove(perform: move)
            } footer: {
                Text(categories.isEmpty ? "Categories group your library into tabs. Titles that aren't in any category are in Default."
                     : "Tap to rename, drag to reorder, swipe to delete. Titles in no category are in Default.")
            }
            if !categories.isEmpty {
                Section {
                    Picker("New titles go to", selection: $defaultCategory) {
                        Text("Default").tag("")
                        ForEach(categories) { Text($0.name).tag($0.id) }
                    }
                }
            }
        }
        .navigationTitle("Categories")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { EditButton().disabled(categories.isEmpty) }
            ToolbarItem(placement: .topBarTrailing) {
                Button { name = ""; adding = true } label: { Image(systemName: "plus") }.accessibilityLabel("Add category")
            }
        }
        .alert("New category", isPresented: $adding) {
            TextField("Name", text: $name)
            Button("Add") { add() }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Rename category", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $name)
            Button("Save") { if let c = naming, !name.trimmingCharacters(in: .whitespaces).isEmpty { c.name = name; try? context.save() } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func add() {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !categories.contains(where: { $0.name.caseInsensitiveCompare(n) == .orderedSame }) else { return }
        context.insert(MangaCategory(name: n, order: (categories.map(\.order).max() ?? -1) + 1))
        try? context.save()
    }

    private func delete(_ c: MangaCategory) {
        for m in library where m.categoryIDs.contains(c.id) { m.categoryIDs.removeAll { $0 == c.id } }
        if defaultCategory == c.id { defaultCategory = "" }
        context.delete(c)
        try? context.save()
    }

    private func move(_ from: IndexSet, _ to: Int) {
        var list = categories
        list.move(fromOffsets: from, toOffset: to)
        for (i, c) in list.enumerated() where c.order != i { c.order = i }
        try? context.save()
    }
}

/// Pick the categories one title is in (title page → Set categories).
struct SetCategoriesSheet: View {
    let manga: Manga
    @Query(sort: \MangaCategory.order) private var categories: [MangaCategory]
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if categories.isEmpty {
                    Text("No categories yet.").foregroundStyle(.secondary)
                }
                ForEach(categories) { c in
                    Toggle(c.name, isOn: Binding(get: { manga.categoryIDs.contains(c.id) }, set: { on in
                        if on { manga.categoryIDs.append(c.id) } else { manga.categoryIDs.removeAll { $0 == c.id } }
                        try? context.save()
                    }))
                }
                Section { NavigationLink("Edit categories") { CategoriesView() } }
            }
            .navigationTitle("Set categories")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}


/// Set categories for several titles at once (library multi-select). A category on some but not all of them shows
/// a dash; tapping adds it to all, tapping again removes it from all.
struct BulkCategoriesSheet: View {
    let titles: [Manga]
    let done: () -> Void
    @Query(sort: \MangaCategory.order) private var categories: [MangaCategory]
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var tick = 0

    var body: some View {
        NavigationStack {
            List {
                if categories.isEmpty { Text("No categories yet.").foregroundStyle(.secondary) }
                ForEach(categories) { c in
                    let n = titles.filter { $0.categoryIDs.contains(c.id) }.count
                    Button {
                        let all = n == titles.count
                        for m in titles {
                            if all { m.categoryIDs.removeAll { $0 == c.id } } else if !m.categoryIDs.contains(c.id) { m.categoryIDs.append(c.id) }
                        }
                        try? context.save(); tick += 1
                    } label: {
                        HStack {
                            Image(systemName: n == titles.count ? "checkmark.square.fill" : n > 0 ? "minus.square.fill" : "square")
                                .foregroundStyle(n > 0 ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                            Text(c.name).foregroundStyle(.primary)
                            Spacer()
                            Text("\(n)/\(titles.count)").foregroundStyle(.secondary).font(.footnote)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                Section { NavigationLink("Edit categories") { CategoriesView() } }
            }
            .id(tick)
            .navigationTitle("\(titles.count) titles")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss(); done() } } }
        }
        .presentationDetents([.medium, .large])
    }
}
