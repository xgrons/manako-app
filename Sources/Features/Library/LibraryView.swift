import SwiftUI
import SwiftData

struct LibraryView: View {
    /// Merged-in sources are shown through the title they belong to.
    @Query(filter: #Predicate<Manga> { $0.inLibrary && $0.mergedInto == nil }, sort: \Manga.title) private var library: [Manga]
    @Environment(\.modelContext) private var context
    @AppStorage(SettingsKeys.libraryColumns) private var columns = 3
    @State private var search = ""
    // Remembered across launches (and included in backups).
    @AppStorage(SettingsKeys.librarySort) private var sort: LibrarySort = .alphabetical
    @AppStorage(SettingsKeys.libraryUnreadOnly) private var unreadOnly = false
    @AppStorage(SettingsKeys.downloadedOnly) private var downloadedOnly = false
    @AppStorage(SettingsKeys.libFilterDownloaded) private var fDownloaded = 0
    @AppStorage(SettingsKeys.libFilterUnread) private var fUnread = 0
    @AppStorage(SettingsKeys.libFilterStarted) private var fStarted = 0
    @AppStorage(SettingsKeys.libFilterBookmarked) private var fBookmarked = 0
    @AppStorage(SettingsKeys.libFilterCompleted) private var fCompleted = 0
    @AppStorage(SettingsKeys.librarySortAscending) private var ascending = true
    @AppStorage(SettingsKeys.libraryDisplay) private var display: Display = .compact
    @AppStorage(SettingsKeys.libBadgeUnread) private var badgeUnread = true
    @AppStorage(SettingsKeys.libBadgeDownloaded) private var badgeDownloaded = false
    @AppStorage(SettingsKeys.libBadgeLanguage) private var badgeLanguage = false
    @AppStorage(SettingsKeys.libShowTabs) private var showTabs = true
    @AppStorage(SettingsKeys.libShowTabCounts) private var showTabCounts = true
    @AppStorage(SettingsKeys.libContinueButton) private var continueButton = false
    @State private var showSheet = false
    /// Multi-select (Mihon): keys of the selected titles.
    @State private var selection: Set<String> = []
    @State private var bulkCategories = false
    @State private var confirmRemove = false
    @State private var reader: ReaderRoute?
    private var counts: LibraryCounts { LibraryCounts.shared }
    /// Last filtered and sorted list. The library stays alive under the reader, and every save while reading
    /// redrew it: re-filtering and re-sorting it there cost 30–40 ms frames. While a reader is open, reuse this.
    @State private var memo = Memo()
    final class Memo { var items: [Manga]? ; var tab: String?? }
    private var shownItems: [Manga] {
        if ReaderView.openCount > 0, let m = memo.items { return m }
        let i = items; memo.items = i; return i
    }
    private var shownTab: String? {
        if ReaderView.openCount > 0, let t = memo.tab { return t }
        let t = currentTab; memo.tab = .some(t); return t
    }
    @Query(sort: \MangaCategory.order) private var categories: [MangaCategory]
    /// Selected tab: a category id, "" = Default (titles in no category).
    @AppStorage(SettingsKeys.libraryCategory) private var tab = ""
    @Environment(TabRouter.self) private var router

    /// Tabs like Mihon: Default first (only while it has titles), then the categories in order.
    private var tabs: [(id: String, name: String, count: Int)] {
        guard !categories.isEmpty else { return [] }
        var t: [(String, String, Int)] = []
        let uncategorised = library.filter { $0.categoryIDs.isEmpty }.count
        if uncategorised > 0 { t.append(("", "Default", uncategorised)) }
        for c in categories { t.append((c.id, c.name, library.filter { $0.categoryIDs.contains(c.id) }.count)) }
        return t
    }
    /// The tab actually shown (falls back to the first when the saved one is gone).
    private var currentTab: String? {
        let t = tabs
        guard !t.isEmpty else { return nil }
        return t.contains { $0.id == tab } ? tab : t[0].id
    }

    /// Raw values are what's stored (the first four predate the library sheet).
    enum LibrarySort: String, CaseIterable, Identifiable {
        case alphabetical = "Alphabetically", totalChapters = "Total chapters", lastRead = "Last read",
             lastUpdated = "Last update check", unread = "Unread count", latestChapter = "Latest chapter",
             chapterFetch = "Chapter fetch date", dateAdded = "Date added"
        var id: String { rawValue }
        var label: String { rawValue }
        /// A–Z ascending; counts and dates newest/biggest first.
        var defaultAscending: Bool { self == .alphabetical }
    }

    enum Display: String, CaseIterable, Identifiable {
        case compact, comfortable, list
        var id: String { rawValue }
        var label: String { self == .compact ? "Compact grid" : self == .comfortable ? "Comfortable grid" : "List" }
    }

    private var items: [Manga] {
        var list = library
        if let c = currentTab, search.isEmpty { list = list.filter { c.isEmpty ? $0.categoryIDs.isEmpty : $0.categoryIDs.contains(c) } }
        if !search.isEmpty { list = list.filter { $0.title.localizedCaseInsensitiveContains(search) } }
        func tri(_ state: Int, _ has: (Manga) -> Bool) {
            if state == 1 { list = list.filter(has) } else if state == 2 { list = list.filter { !has($0) } }
        }
        tri(fDownloaded) { counts.downloaded.contains($0.key) }
        tri(fUnread) { (counts.unread[$0.key] ?? 0) > 0 }
        tri(fStarted) { $0.lastReadAt != nil }
        tri(fBookmarked) { counts.bookmarked.contains($0.key) }
        tri(fCompleted) { ["completed", "publishing finished"].contains(($0.status ?? "").lowercased()) }
        // Sorted ascending by the key, then reversed when descending (titles break ties).
        func by<T: Comparable>(_ key: (Manga) -> T) { list.sort { let a = key($0), b = key($1); return a == b ? $0.title < $1.title : a < b } }
        switch sort {
        case .alphabetical: by { $0.title.lowercased() }
        case .totalChapters: by { counts.total[$0.key] ?? 0 }
        case .lastRead: by { $0.lastReadAt ?? .distantPast }
        case .lastUpdated: by { $0.lastUpdateCheck ?? .distantPast }
        case .unread: by { counts.unread[$0.key] ?? 0 }
        case .latestChapter: by { counts.latestUpload[$0.key] ?? .distantPast }
        case .chapterFetch: by { counts.latestFetch[$0.key] ?? .distantPast }
        case .dateAdded: by { $0.dateAdded ?? .distantPast }
        }
        if !ascending { list.reverse() }
        return list
    }

    var body: some View {
        Group {
            if library.isEmpty {
                EmptyStateView(face: "(´･ω･`)", message: "Your library is empty.\nAdd titles from Browse.")
            } else {
                ScrollView {
                    if let current = shownTab, search.isEmpty, showTabs {
                        categoryTabs(current)
                    }
                    if display == .list {
                        LazyVStack(spacing: 0) {
                            ForEach(shownItems) { m in
                                selectable(m) { listRow(m) }
                                Divider().padding(.leading, 76)
                            }
                        }
                    } else {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
                            ForEach(shownItems) { m in
                                selectable(m) { cover(m) }
                            }
                        }
                        .padding(.horizontal, 8)
                    }
                }
                .refreshable { await updateLibrary() }
            }
        }
        .overlay(alignment: .top) { LibraryRefreshPanel() }
        .sheet(isPresented: $showSheet) { LibrarySettingsSheet() }
        .sheet(isPresented: $bulkCategories) {
            BulkCategoriesSheet(titles: library.filter { selection.contains($0.key) }) { selection = [] }
        }
        .safeAreaInset(edge: .bottom) { if !selection.isEmpty { selectionBar } }
        .confirmationDialog("Remove \(selection.count) titles from the library?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                LibraryRemoval.shared.remove(library.filter { selection.contains($0.key) }, context: context)
                try? context.save(); selection = []
            }
        } message: {
            Text(UserDefaults.standard.object(forKey: LibraryRemoval.deleteKey) as? Bool ?? true
                 ? "Their downloads are deleted too (you can undo for a few seconds). Reading history is kept."
                 : "Reading history and downloads are kept.")
        }
        .fullScreenCover(item: $reader) { ReaderView(route: $0) }
        .onAppear {
            // The old "Unread only" / "Downloaded only" switches become the sheet's filters, once.
            if unreadOnly { fUnread = 1; unreadOnly = false }
            if downloadedOnly { fDownloaded = 1; downloadedOnly = false }
        }
        .navigationTitle("Library")
        .searchable(text: $search, prompt: "Search library")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showSheet = true } label: {
                    Image(systemName: filtering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
                .accessibilityLabel("Filter, sort and display")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Edit categories", systemImage: "folder") { router.push(CategoriesRoute()) }
                } label: { Image(systemName: "ellipsis") }
                .accessibilityLabel("More")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await updateLibrary() } } label: {
                    if LibraryRefresh.shared.running { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                }
                .disabled(LibraryRefresh.shared.running || library.isEmpty)
            }
        }
    }

    /// A cover or row that opens the title, or toggles it while selecting; long-press → Select.
    @ViewBuilder private func selectable<V: View>(_ m: Manga, @ViewBuilder _ content: () -> V) -> some View {
        let picked = selection.contains(m.key)
        Group {
            if selection.isEmpty {
                NavigationLink(value: route(m)) { content() }.buttonStyle(.plain)
            } else {
                Button { if picked { selection.remove(m.key) } else { selection.insert(m.key) } } label: { content() }.buttonStyle(.plain)
            }
        }
        .overlay(alignment: .topTrailing) {
            if !selection.isEmpty {
                Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundStyle(picked ? AnyShapeStyle(.tint) : AnyShapeStyle(.white))
                    .shadow(radius: 2).padding(6)
            }
        }
        .opacity(!selection.isEmpty && !picked ? 0.6 : 1)
        .contextMenu {
            Button("Select", systemImage: "checkmark.circle") { selection.insert(m.key) }
        }
    }

    private var selectionBar: some View {
        VStack(spacing: 8) {
            HStack {
                Text("\(selection.count) selected").font(.subheadline.weight(.semibold))
                Spacer()
                Button("All") { selection = Set(items.map(\.key)) }
                Button("Done") { selection = [] }.fontWeight(.semibold)
            }
            HStack(spacing: 0) {
                bar("Categories", "folder") { bulkCategories = true }
                bar("Read", "checkmark.circle") { markSelected(read: true) }
                bar("Unread", "circle") { markSelected(read: false) }
                bar("Download", "arrow.down.circle") {
                    let titles = library.filter { selection.contains($0.key) }
                    DownloadManager.shared.enqueue(titles.flatMap { $0.readingChapters.reversed().filter { !$0.read && $0.downloadedAt == nil } })
                    selection = []
                }
                bar("Migrate", "arrow.triangle.swap") {
                    let keys = items.map(\.key).filter { selection.contains($0) }
                    selection = []
                    router.push(BatchMigrateRoute(keys: keys))
                }
                bar("Remove", "trash") { confirmRemove = true }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.bar)
    }

    private func bar(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) { Image(systemName: icon).font(.title3); Text(title).font(.caption2) }.frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderless)
    }

    private func markSelected(read: Bool) {
        for m in library where selection.contains(m.key) {
            for c in m.chapters where c.read != read { c.read = read; if !read { c.lastPageRead = 0 } }
        }
        try? context.save(); selection = []
    }

    private var filtering: Bool { fDownloaded + fUnread + fStarted + fBookmarked + fCompleted > 0 }

    private func route(_ m: Manga) -> MangaRoute { MangaRoute(sourceId: m.sourceId, url: m.url, title: m.title, cover: m.coverURL) }

    private func badges(_ m: Manga) -> [String] {
        var b: [String] = []
        if badgeUnread, let n = counts.unread[m.key], n > 0 { b.append("\(n)") }
        if badgeDownloaded, counts.downloaded.contains(m.key) { b.append("↓") }
        if badgeLanguage, let l = MangaRepository.source(id: m.sourceId, context: context)?.lang, !["all", "multi", ""].contains(l) { b.append(l.uppercased()) }
        return b
    }

    @ViewBuilder private func cover(_ m: Manga) -> some View {
        let card = CoverCard(title: m.title, coverURL: m.shownCover,
                             referer: MangaRepository.source(id: m.sourceId, context: context)?.baseURL,
                             badge: badges(m).isEmpty ? nil : badges(m).joined(separator: " · "),
                             titleBelow: display == .comfortable)
        card.overlay(alignment: display == .comfortable ? .topTrailing : .bottomTrailing) {
            if continueButton, (counts.unread[m.key] ?? 0) > 0 || m.lastReadAt != nil {
                Button { resume(m) } label: {
                    Image(systemName: "play.fill").font(.caption.weight(.bold)).foregroundStyle(.white)
                        .frame(width: 28, height: 28).background(Theme.accent, in: .circle)
                }
                .buttonStyle(.plain)
                .padding(6)
                .accessibilityLabel("Continue reading")
            }
        }
    }

    private func listRow(_ m: Manga) -> some View {
        HStack(spacing: 12) {
            RemoteImage(url: m.shownCover, referer: MangaRepository.source(id: m.sourceId, context: context)?.baseURL, maxPixel: 160)
                .frame(width: 48, height: 72).clipShape(.rect(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 3) {
                Text(m.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(MangaRepository.source(id: m.sourceId, context: context)?.name ?? "").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            ForEach(badges(m), id: \.self) { b in
                Text(b).font(.caption2.weight(.bold)).padding(.horizontal, 6).padding(.vertical, 3)
                    .background(Theme.accent, in: .rect(cornerRadius: 4)).foregroundStyle(.white)
            }
            if continueButton {
                Button { resume(m) } label: { Image(systemName: "play.fill") }.buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
        .contentShape(.rect)
    }

    /// Mihon's rule: the unfinished chapter last read, else the next unread one.
    private func resume(_ m: Manga) {
        let asc = Array(m.readingChapters.reversed())
        let ch = asc.filter { !$0.read && $0.lastPageRead > 0 }.max { ($0.lastRead ?? .distantPast) < ($1.lastRead ?? .distantPast) }
            ?? asc.first { !$0.read } ?? asc.last
        if let ch { reader = ReaderRoute(mangaKey: m.key, chapterURL: ch.url) }
    }

    /// Pull-to-refresh / refresh button: the tab you're on (Mihon), or everything without categories.
    private func updateLibrary() async {
        await LibraryRefresh.shared.run(context, category: currentTab)
    }

    private func categoryTabs(_ current: String) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(tabs, id: \.id) { t in
                    Button { tab = t.id } label: {
                        HStack(spacing: 4) {
                            Text(t.name)
                            if showTabCounts { Text("\(t.count)").foregroundStyle(t.id == current ? .white.opacity(0.8) : .secondary) }
                        }
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(t.id == current ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary), in: .capsule)
                        .foregroundStyle(t.id == current ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
        }
        .padding(.bottom, 4)
    }
}
