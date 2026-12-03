import SwiftUI
import SwiftData

/// A saved query + filter states for one source (Mihon forks' "saved searches"), shown as chips in Browse.
nonisolated struct SavedSearch: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var query: String
    var filters: [SourceFilter]

    private static func key(_ sourceId: String) -> String { "savedSearches.\(sourceId)" }
    static func load(_ sourceId: String) -> [SavedSearch] {
        guard let d = UserDefaults.standard.data(forKey: key(sourceId)) else { return [] }
        return (try? JSONDecoder().decode([SavedSearch].self, from: d)) ?? []
    }
    static func save(_ list: [SavedSearch], _ sourceId: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: key(sourceId))
    }
}

/// Mihon's filter sheet: the extension's filters (genres, status, sort…), applied to a search.
struct SourceFilterSheet: View {
    @Binding var filters: [SourceFilter]
    let defaults: [SourceFilter]
    let apply: () -> Void
    let saveAs: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        NavigationStack {
            Form {
                if filters.isEmpty {
                    Text("This source has no filters.").foregroundStyle(.secondary)
                }
                FilterRows(filters: $filters)
            }
            .navigationTitle("Filters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Reset") { filters = defaults } }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("Save search…", systemImage: "bookmark") { naming = true }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Filter") { apply(); dismiss() } }
            }
            .alert("Save search", isPresented: $naming) {
                TextField("Name", text: $name)
                Button("Save") { saveAs(name.isEmpty ? "Search" : name); name = "" }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Saves the search text and these filters for this source.") }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Rows for a list of filters; groups open as nested lists.
private struct FilterRows: View {
    @Binding var filters: [SourceFilter]

    var body: some View {
        ForEach(filters.indices, id: \.self) { i in
            row($filters[i])
        }
    }

    @ViewBuilder private func row(_ f: Binding<SourceFilter>) -> some View {
        let v = f.wrappedValue
        switch v.type {
        case .header:
            Text(v.name).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
        case .separator:
            Divider()
        case .select:
            Picker(v.name, selection: Binding(get: { v.int ?? 0 }, set: { f.wrappedValue.int = $0 })) {
                ForEach(Array((v.values ?? []).enumerated()), id: \.offset) { Text($0.element).tag($0.offset) }
            }
        case .text:
            TextField(v.name, text: Binding(get: { v.text ?? "" }, set: { f.wrappedValue.text = $0 }))
                .textInputAutocapitalization(.never).autocorrectionDisabled()
        case .checkbox:
            Toggle(v.name, isOn: Binding(get: { v.bool ?? false }, set: { f.wrappedValue.bool = $0 }))
        case .tristate:
            // Mihon's three-way box: ignore → include → exclude.
            Button {
                f.wrappedValue.int = ((v.int ?? 0) + 1) % 3
            } label: {
                HStack {
                    Image(systemName: v.int == 1 ? "checkmark.square.fill" : v.int == 2 ? "xmark.square.fill" : "square")
                        .foregroundStyle(v.int == 1 ? Color.accentColor : v.int == 2 ? .red : .secondary)
                    Text(v.name).foregroundStyle(.primary)
                    Spacer()
                }
            }
            .accessibilityValue(v.int == 1 ? "Included" : v.int == 2 ? "Excluded" : "Off")
        case .group:
            NavigationLink {
                Form { FilterRows(filters: Binding(get: { f.wrappedValue.children ?? [] }, set: { f.wrappedValue.children = $0 })) }
                    .navigationTitle(v.name)
            } label: {
                LabeledContent(v.name, value: Self.summary(v.children ?? []))
            }
        case .sort:
            Picker(v.name, selection: Binding(get: { v.sort?.index ?? -1 }, set: { i in
                f.wrappedValue.sort = SourceFilter.SortState(index: i, ascending: v.sort?.ascending ?? false)
            })) {
                if v.sort == nil { Text("Default").tag(-1) }
                ForEach(Array((v.values ?? []).enumerated()), id: \.offset) { Text($0.element).tag($0.offset) }
            }
            if v.sort != nil {
                Toggle("Ascending", isOn: Binding(get: { v.sort?.ascending ?? false }, set: { f.wrappedValue.sort?.ascending = $0 }))
            }
        case .unknown:
            EmptyView()
        }
    }

    /// "2 included, 1 excluded" for a group of tri-states / checkboxes.
    static func summary(_ c: [SourceFilter]) -> String {
        let inc = c.filter { $0.int == 1 || $0.bool == true }.count, exc = c.filter { $0.int == 2 }.count
        switch (inc, exc) {
        case (0, 0): return ""
        case (_, 0): return "\(inc) on"
        case (0, _): return "\(exc) excluded"
        default: return "\(inc) on, \(exc) excluded"
        }
    }
}

/// The extension's own settings (image quality, mirror domain, language…), from its preference screen.
struct SourceSettingsView: View {
    let sourceId: String
    @Environment(\.modelContext) private var context
    @State private var prefs: [SourcePreference] = []
    @State private var loading = true
    @State private var error: String?
    @State private var editing: SourcePreference?
    @State private var editText = ""

    private var source: InstalledSource? { MangaRepository.source(id: sourceId, context: context) }

    var body: some View {
        Form {
            if loading { ProgressView() }
            if let error { Text(error).foregroundStyle(.red) }
            if !loading && prefs.isEmpty && error == nil { Text("This source has no settings.").foregroundStyle(.secondary) }
            ForEach(prefs.filter(\.visible)) { p in row(p).disabled(!p.enabled) }
            if !prefs.isEmpty {
                Section { } footer: { Text("Some changes only apply after reopening the source.") }
            }
        }
        .navigationTitle("Source settings")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .alert(editing?.title ?? "", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            TextField("", text: $editText).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Save") { if let p = editing { Task { await set(p, editText) } } }
            Button("Cancel", role: .cancel) {}
        } message: { Text(editing?.summary ?? "") }
    }

    @ViewBuilder private func row(_ p: SourcePreference) -> some View {
        switch p.type {
        case .list:
            Picker(selection: Binding(get: { p.text ?? "" }, set: { v in Task { await set(p, v) } })) {
                ForEach(Array(zip(p.entryValues ?? [], p.entries ?? [])), id: \.0) { Text($0.1).tag($0.0) }
            } label: { label(p) }
        case .multi:
            NavigationLink {
                Form {
                    ForEach(Array(zip(p.entryValues ?? [], p.entries ?? [])), id: \.0) { value, title in
                        Toggle(title, isOn: Binding(get: { (p.set ?? []).contains(value) }, set: { on in
                            var s = Set(p.set ?? [])
                            if on { s.insert(value) } else { s.remove(value) }
                            Task { await set(p, Array(s)) }
                        }))
                    }
                }
                .navigationTitle(p.title)
            } label: { label(p) }
        case .switch:
            Toggle(isOn: Binding(get: { p.bool ?? false }, set: { v in Task { await set(p, v) } })) { label(p) }
        case .text:
            Button { editText = p.text ?? ""; editing = p } label: {
                LabeledContent { Text(p.text ?? "").lineLimit(1) } label: { label(p) }
            }
            .foregroundStyle(.primary)
        case .other:
            label(p)
        }
    }

    private func label(_ p: SourcePreference) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(p.title)
            if !p.summary.isEmpty { Text(p.summary).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func load() async {
        guard let src = source else { loading = false; return }
        do { prefs = try await SourceRouter.preferences(src, context: context) } catch { self.error = error.localizedDescription }
        loading = false
    }

    private func set(_ p: SourcePreference, _ value: Any) async {
        guard let src = source else { return }
        do { prefs = try await SourceRouter.setPreference(src, index: p.index, value: value, context: context) }
        catch { self.error = error.localizedDescription }
    }
}
