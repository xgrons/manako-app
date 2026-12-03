import SwiftUI
import SwiftData

/// Which source languages are shown (Mihon's "Languages" filter). Stored as a comma list.
enum SourceLanguages {
    static let defaultValue = "all,en,ar,ko,ja,zh,zh-Hans,zh-Hant"
    static let choices = ["all", "en", "ar", "ko", "ja", "zh", "zh-Hans", "zh-Hant", "es", "es-419", "fr", "id", "it", "pt-BR", "ru", "th", "tr", "vi", "de", "pl"]
    static func set(_ s: String) -> Set<String> { Set(s.split(separator: ",").map(String.init)) }
    static func includes(_ lang: String, in s: String) -> Bool {
        let st = set(s)
        return st.contains(lang) || st.contains(String(lang.prefix(2)))
    }
    /// Global search order: languages first to last (Arabic, English, Korean, Japanese, then the rest).
    static let searchOrderKey = "searchLanguageOrder"
    static let searchOrderDefault = ["ar", "en", "ko", "ja"]
    /// Every language in search order: the saved order, then any not in it.
    static var searchOrder: [String] {
        let saved = UserDefaults.standard.string(forKey: searchOrderKey).map { $0.split(separator: ",").map(String.init) }
            ?? searchOrderDefault
        return saved + choices.filter { !saved.contains($0) }
    }
    /// Position of a source language in the search order (zh-Hans counts as zh when only zh is listed).
    static func searchRank(_ lang: String, in order: [String]) -> Int {
        order.firstIndex(of: lang) ?? order.firstIndex(of: String(lang.prefix(2))) ?? order.count
    }

    static func name(_ code: String) -> String {
        if code == "all" { return "Multi" }
        return Locale.current.localizedString(forIdentifier: code)?.capitalized ?? code
    }
}

/// Mihon "Browse": Feed / Sources / Extensions / Migrate, with global search.
struct BrowseView: View {
    enum Section: String, CaseIterable, Identifiable { case feed = "Feed", sources = "Sources", extensions = "Extensions", migrate = "Migrate"; var id: String { rawValue } }
    @State private var section: Section = .sources
    @State private var globalQuery = ""
    @Environment(TabRouter.self) private var router
    @Query(sort: \InstalledSource.name) private var allSources: [InstalledSource]
    @Query private var installedExtensions: [InstalledExtension]
    @State private var manager = ExtensionManager.shared

    /// Installed extensions with a newer version in a repo (Mihon badges the Extensions tab with this).
    private var updateCount: Int {
        installedExtensions.filter { e in (manager.available.first { $0.pkg == e.pkg }?.versionCode ?? 0) > e.versionCode }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Section", selection: $section) {
                ForEach(Section.allCases) { s in
                    Text(s == .extensions && updateCount > 0 ? "\(s.rawValue) (\(updateCount))" : s.rawValue).tag(s)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal).padding(.bottom, 8)

            switch section {
            case .feed: FeedView()
            case .sources: SourcesListView()
            case .extensions: ExtensionsListView()
            case .migrate: MigrateSourcesView()
            }
        }
        .navigationTitle("Browse")
        .searchable(text: $globalQuery, prompt: section == .sources ? "Search all sources" : "Search extensions")
        .onSubmit(of: .search) {
            if section == .sources && !globalQuery.isEmpty { router.push(GlobalSearchRoute(query: globalQuery)) }
        }
        .environment(\.extensionFilter, section == .extensions ? globalQuery : "")
        .task {
            #if DEBUG
            if DebugHooks.openFirstSource, let s = allSources.first(where: { DebugHooks.preferMihon ? $0.isMihon && $0.lang == "en" : true }) {
                router.push(SourceRoute(sourceId: s.id))
            }
            if DebugHooks.openExtensions { section = .extensions }
            #endif
        }
    }
}

private struct ExtensionFilterKey: EnvironmentKey { static let defaultValue = "" }
extension EnvironmentValues {
    var extensionFilter: String {
        get { self[ExtensionFilterKey.self] }
        set { self[ExtensionFilterKey.self] = newValue }
    }
}

// MARK: - Sources

private struct SourcesListView: View {
    @Query(sort: \InstalledSource.name) private var sources: [InstalledSource]
    @Environment(\.modelContext) private var context
    @AppStorage(SettingsKeys.sourceLanguages) private var languages = SourceLanguages.defaultValue
    @AppStorage(SettingsKeys.showNSFW) private var showNSFW = false
    @AppStorage("lastUsedSource") private var lastUsed = ""
    @Environment(TabRouter.self) private var router

    private var visible: [InstalledSource] {
        sources.filter { $0.enabled && SourceLanguages.includes($0.lang, in: languages) && (showNSFW || !$0.nsfw || !$0.isMihon) }
    }

    private var grouped: [(String, [InstalledSource])] {
        var groups: [(String, [InstalledSource])] = []
        if let last = visible.first(where: { $0.id == lastUsed }) { groups.append(("Last used", [last])) }
        let pinned = visible.filter(\.pinned)
        if !pinned.isEmpty { groups.append(("Pinned", pinned)) }
        let byLang = Dictionary(grouping: visible.filter { !$0.pinned }, by: \.lang)
        let order = byLang.keys.sorted { a, b in
            a == "all" ? true : b == "all" ? false : SourceLanguages.name(a) < SourceLanguages.name(b)
        }
        for lang in order { groups.append((SourceLanguages.name(lang), byLang[lang]!)) }
        return groups
    }

    var body: some View {
        if visible.isEmpty {
            EmptyStateView(face: "(・_・;)", message: sources.isEmpty
                           ? "No sources installed.\nAdd one from Extensions."
                           : "No sources in your selected languages.\nChange them in Settings → Browse.")
        } else {
            List {
                ForEach(grouped, id: \.0) { title, items in
                    Section(title) {
                        ForEach(items) { s in
                            HStack(spacing: 8) {
                                Button { open(s) } label: {
                                    SourceRow(source: s).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                                Button("Latest") { open(s, latest: true) }
                                    .font(.subheadline.weight(.medium))
                                    .buttonStyle(.borderless)
                                    .fixedSize()
                                Button { s.pinned.toggle(); try? context.save() } label: {
                                    Image(systemName: s.pinned ? "pin.fill" : "pin")
                                        .foregroundStyle(s.pinned ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(s.pinned ? "Unpin" : "Pin")
                            }
                            .contextMenu {
                                Button(s.pinned ? "Unpin" : "Pin", systemImage: s.pinned ? "pin.slash" : "pin") { s.pinned.toggle(); try? context.save() }
                                Button("Disable", systemImage: "eye.slash") { s.enabled = false; try? context.save() }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
        }
    }

    private func open(_ s: InstalledSource, latest: Bool = false) {
        lastUsed = s.id
        router.push(latest ? SourceRoute(sourceId: s.id, initialQuery: "latest") : SourceRoute(sourceId: s.id))
    }
}

struct SourceRow: View {
    let source: InstalledSource
    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(url: source.iconURL, maxPixel: 96, contentMode: .fit)
                .frame(width: 32, height: 32)
                .clipShape(.rect(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 1) {
                Text(source.name).font(.body)
                HStack(spacing: 4) {
                    Text(SourceLanguages.name(source.lang))
                    if !source.isMihon { Text("· JS") }
                    if source.nsfw && source.isMihon { Text("· 18+").foregroundStyle(.red) }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Extensions

private struct ExtensionsListView: View {
    @Query(sort: \InstalledExtension.name) private var installed: [InstalledExtension]
    @Query(filter: #Predicate<InstalledSource> { $0.kind == "js" }, sort: \InstalledSource.name) private var jsSources: [InstalledSource]
    @Environment(\.modelContext) private var context
    @Environment(\.extensionFilter) private var filter
    @AppStorage(SettingsKeys.sourceLanguages) private var languages = SourceLanguages.defaultValue
    @AppStorage(SettingsKeys.showNSFW) private var showNSFW = false
    @State private var manager = ExtensionManager.shared
    @State private var showAddJS = false
    @State private var showAddRepo = false
    @State private var error: String?

    private var installedPkgs: Set<String> { Set(installed.map(\.pkg)) }

    private var availableFiltered: [RepoExtension] {
        manager.available.filter { e in
            !installedPkgs.contains(e.pkg)
            && (showNSFW || !e.isNSFW)
            && e.langs.contains { SourceLanguages.includes($0, in: languages) }
            && (filter.isEmpty || e.displayName.localizedCaseInsensitiveContains(filter))
        }
    }

    private func hasUpdate(_ e: InstalledExtension) -> RepoExtension? {
        guard let latest = manager.available.first(where: { $0.pkg == e.pkg }), latest.versionCode > e.versionCode else { return nil }
        return latest
    }
    private var matches: (InstalledExtension) -> Bool {
        { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }
    }
    private var pending: [InstalledExtension] { installed.filter { hasUpdate($0) != nil && matches($0) } }
    private var upToDate: [InstalledExtension] { installed.filter { hasUpdate($0) == nil && matches($0) } }

    /// Available extensions by language, like Mihon (multi-language extensions under "Multi").
    private var availableByLang: [(String, [RepoExtension])] {
        let g = Dictionary(grouping: availableFiltered) { $0.langs.count == 1 ? $0.langs[0] : "all" }
        return g.keys.sorted { a, b in a == "all" ? true : b == "all" ? false : SourceLanguages.name(a) < SourceLanguages.name(b) }
            .map { (SourceLanguages.name($0), g[$0]!) }
    }

    var body: some View {
        List {
            if MihonHost.shared.bootError != nil || manager.lastError != nil || !MihonHost.shared.isAvailable { runtimeSection }
            if manager.repos.isEmpty {
                Section {
                    Button {
                        Task { await run { try await manager.addRepo(ExtensionManager.keiyoushiRepoURL) } }
                    } label: { Label("Add Keiyoushi repository", systemImage: "plus.circle.fill") }
                    Button { showAddRepo = true } label: { Label("Add repository URL…", systemImage: "link") }
                } header: { Text("Repositories") } footer: {
                    Text("Mihon extension repositories. Each extension is checked against the repository's signing key before it runs.")
                }
            }

            if !pending.isEmpty {
                Section {
                    ForEach(pending) { e in installedRow(e) }
                } header: {
                    HStack {
                        Text("Updates pending")
                        Spacer()
                        Button("Update all") {
                            Task { for e in pending { if let l = hasUpdate(e) { await run { try await manager.install(l, context: context) } } } }
                        }
                        .font(.footnote.weight(.semibold)).textCase(nil)
                    }
                }
            }

            if !upToDate.isEmpty || !jsSources.isEmpty {
                Section("Installed") {
                    ForEach(upToDate) { e in installedRow(e) }
                    ForEach(jsSources.filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }) { s in
                        HStack {
                            SourceRow(source: s)
                            Spacer()
                            Text("v\(s.version)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            Toggle("", isOn: Binding(get: { s.enabled }, set: { s.enabled = $0; try? context.save() })).labelsHidden()
                        }
                        .swipeActions {
                            Button("Uninstall", role: .destructive) {
                                do { try SourceStore.shared.uninstall(s, context: context) } catch { self.error = error.localizedDescription }
                            }
                        }
                    }
                }
            }

            if !manager.repos.isEmpty {
                if manager.loadingIndex && manager.available.isEmpty {
                    Section { HStack { ProgressView(); Text("Loading extensions…").foregroundStyle(.secondary) } }
                }
                ForEach(availableByLang, id: \.0) { lang, items in
                    Section(lang) { ForEach(items) { e in availableRow(e) } }
                }
            }

            Section {
                NavigationLink {
                    RepositoriesView(showAddRepo: $showAddRepo, showAddJS: $showAddJS)
                } label: {
                    Label("Extension repositories", systemImage: "shippingbox")
                        .badge(manager.repos.count)
                }
                if MihonHost.shared.isAvailable && MihonHost.shared.bootError == nil { runtimeSection }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { await manager.refreshIndex() }
        .task { if !manager.repos.isEmpty && manager.available.isEmpty { await manager.refreshIndex() } }
        .sheet(isPresented: $showAddJS) {
            AddURLSheet(title: "Add JS source", placeholder: "https://example.com/source.json") { url in
                _ = try await SourceStore.shared.install(fromManifestURL: url, context: context)
            }
        }
        .sheet(isPresented: $showAddRepo) {
            AddURLSheet(title: "Add repository", placeholder: "https://…/repo.json or …/index.pb") { url in
                try await manager.addRepo(url.absoluteString)
            }
        }
        .alert("Extension error", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    @ViewBuilder private var runtimeSection: some View {
        Section {
            if MihonHost.shared.isAvailable {
                LabeledContent("Mihon runtime") {
                    if MihonHost.shared.isRunning {
                        if let ms = MihonHost.shared.bootMillis {
                            Text("Running · booted in \(String(format: "%.1f", Double(ms) / 1000)) s")
                        } else { Text("Running") }
                    } else if let e = MihonHost.shared.bootError {
                        Text(e).foregroundStyle(.red).lineLimit(2)
                    } else {
                        Text(installed.isEmpty ? "Starts on first install" : "Starting…")
                    }
                }
            } else {
                Label("Mihon extensions run only on a real device (the JVM isn't built for the Simulator).", systemImage: "info.circle")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let e = manager.lastError {
                Text(e).font(.footnote).foregroundStyle(.red)
            }
        }
    }

    private func installedRow(_ e: InstalledExtension) -> some View {
        let latest = manager.available.first { $0.pkg == e.pkg }
        let hasUpdate = (latest?.versionCode ?? 0) > e.versionCode
        return HStack(spacing: 12) {
            RemoteImage(url: e.iconURL, maxPixel: 96, contentMode: .fit)
                .frame(width: 36, height: 36).clipShape(.rect(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(e.name)
                    if e.nsfw { Text("18+").font(.caption2.bold()).foregroundStyle(.red) }
                }
                Text("v\(e.versionName) · lib \(e.lib)\(manager.loadedPkgs.contains(e.pkg) ? " · loaded" : "")")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if manager.busy.contains(e.pkg) { ProgressView() }
            else if hasUpdate, let latest {
                Button("Update") { Task { await run { try await manager.install(latest, context: context) } } }
                    .buttonStyle(.borderedProminent).controlSize(.small)
            }
        }
        .swipeActions {
            Button("Uninstall", role: .destructive) {
                do { try manager.uninstall(e, context: context) } catch { self.error = error.localizedDescription }
            }
        }
    }

    private func availableRow(_ e: RepoExtension) -> some View {
        HStack(spacing: 12) {
            RemoteImage(url: e.iconURL, maxPixel: 96, contentMode: .fit)
                .frame(width: 36, height: 36).clipShape(.rect(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(e.displayName)
                    if e.isNSFW { Text("18+").font(.caption2.bold()).foregroundStyle(.red) }
                }
                Text("v\(e.versionName) · " + (e.langs.count > 3 ? "\(e.langs.count) languages" : e.langs.map(SourceLanguages.name).joined(separator: ", ")))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if manager.busy.contains(e.pkg) { ProgressView() }
            else {
                Button("Install") { Task { await run { try await manager.install(e, context: context) } } }
                    .buttonStyle(.bordered).controlSize(.small)
                    .disabled(!MihonHost.shared.isAvailable || e.jarURL == nil)
            }
        }
    }

    private func run(_ op: () async throws -> Void) async {
        do { try await op() } catch { self.error = error.localizedDescription }
    }
}

/// Repositories and JS-source install, on their own screen (Mihon keeps these in Settings → Browse).
private struct RepositoriesView: View {
    @Binding var showAddRepo: Bool
    @Binding var showAddJS: Bool
    @State private var manager = ExtensionManager.shared

    var body: some View {
        List {
            Section {
                ForEach(manager.repos) { r in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.name)
                        Text(r.url).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        Text("Key \(r.fingerprint.prefix(16))…").font(.caption2.monospaced()).foregroundStyle(.secondary)
                    }
                    .swipeActions { Button("Remove", role: .destructive) { manager.removeRepo(r) } }
                }
                Button { showAddRepo = true } label: { Label("Add repository URL…", systemImage: "link") }
            } footer: {
                Text("Each extension is checked against its repository's signing key before it runs.")
            }
            Section {
                Button { showAddJS = true } label: { Label("Add JS source from URL", systemImage: "plus.circle") }
            } footer: { Text("HikariManga-format JavaScript sources.") }
        }
        .navigationTitle("Repositories")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AddURLSheet: View {
    let title: String
    let placeholder: String
    let action: (URL) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var urlText = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(placeholder, text: $urlText)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                } footer: { if let error { Text(error).foregroundStyle(.red) } }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if working { ProgressView() } else {
                        Button("Add") { Task { await submit() } }
                            .disabled(URL(string: urlText)?.scheme?.hasPrefix("http") != true)
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func submit() async {
        guard let url = URL(string: urlText) else { return }
        working = true; defer { working = false }
        do { try await action(url); dismiss() } catch { self.error = error.localizedDescription }
    }
}
