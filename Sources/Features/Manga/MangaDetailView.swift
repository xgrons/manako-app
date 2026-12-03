import SwiftUI
import SwiftData

/// Mihon-style manga screen: cover header, actions, description, genres, chapter list, Start/Resume.
struct MangaDetailView: View {
    let route: MangaRoute
    @Environment(\.modelContext) private var context
    @Environment(\.openURL) private var openURL
    @State private var manga: Manga?
    @State private var showCategories = false
    @State private var loading = false
    @State private var error: Error?
    @State private var expanded = false
    @State private var reader: ReaderRoute?
    @AppStorage("chapterSortDefault") private var sortDefault = "number-desc"
    @AppStorage("chapterDisplayDefault") private var displayDefault = "name"
    /// This title's sort ("number"/"date"/"source" + "-asc"/"-desc"), else the default.
    private var sortSetting: String { manga?.chapterSort ?? sortDefault }
    private var sortKey: String { String(sortSetting.prefix { $0 != "-" }) }
    private var descending: Bool { !sortSetting.hasSuffix("-asc") }
    private var showNumbers: Bool { (manga?.chapterDisplay ?? displayDefault) == "number" }
    private func setSort(_ key: String? = nil, descending d: Bool? = nil) {
        manga?.chapterSort = "\(key ?? sortKey)-\((d ?? descending) ? "desc" : "asc")"
        try? context.save()
    }
    @State private var chapterQuery = ""
    @State private var searchingChapters = false
    @State private var unreadOnly = false
    @State private var bookmarkedOnly = false
    /// Chapter multi-select (Mihon): keys of the selected chapters; selecting while non-empty.
    @State private var selected: Set<String> = []
    @AppStorage(SettingsKeys.downloadedOnly) private var downloadedOnly = false
    @AppStorage(SettingsKeys.swipeLeftAction) private var swipeLeft = ChapterSwipe.read.rawValue
    @State private var editingInfo = false
    /// Cover colours (F11): backdrop behind the header, tint for buttons.
    @State private var coverColors: (backdrop: Color, accent: Color)?
    /// Duplicate warning: library titles with this name from other sources.
    @State private var duplicates: [Manga] = []
    @AppStorage(SettingsKeys.swipeRightAction) private var swipeRight = ChapterSwipe.download.rawValue
    private var downloads: DownloadManager { .shared }
    @Environment(TabRouter.self) private var router

    private var source: InstalledSource? { MangaRepository.source(id: route.sourceId, context: context) }

    private var chapters: [Chapter] {
        var list = manga?.readingChapters ?? []
        if unreadOnly { list = list.filter { !$0.read } }
        if bookmarkedOnly { list = list.filter(\.bookmark) }
        if downloadedOnly { list = list.filter { $0.downloadedAt != nil } }
        let q = chapterQuery.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty { list = list.filter { $0.name.localizedCaseInsensitiveContains(q) } }
        // `readingChapters` is by number, newest first.
        switch sortKey {
        case "date": list.sort { ($0.uploadDate ?? $0.dateFetched) > ($1.uploadDate ?? $1.dateFetched) }
        case "source" where manga?.mergedKeys.isEmpty ?? true: list.sort { $0.sourceOrder < $1.sourceOrder }
        default: break
        }
        return descending ? list : list.reversed()
    }
    private var totalChapters: Int { manga?.readingChapters.count ?? 0 }
    /// Every chapter of this title and its merged sources (marking read/unread covers all of them).
    private var allChapters: [Chapter] { (manga?.chapters ?? []) + (manga?.mergedTitles.flatMap(\.chapters) ?? []) }
    /// Source names by title key, when merged (shown on each chapter).
    private var mergedSourceNames: [String: String]? {
        guard let m = manga, !m.mergedKeys.isEmpty else { return nil }
        var out: [String: String] = [:]
        for t in [m] + m.mergedTitles { out[t.key] = MangaRepository.source(id: t.sourceId, context: context)?.name ?? t.sourceId }
        return out
    }
    private var duplicateTitle: String {
        guard let d = duplicates.first else { return "" }
        return "“\(d.title)” is already in your library from \(MangaRepository.source(id: d.sourceId, context: context)?.name ?? d.sourceId)"
    }
    private var webURL: URL? {
        guard let s = source else { return nil }
        return URL(string: manga?.url ?? route.url, relativeTo: URL(string: s.baseURL))?.absoluteURL
    }

    /// Mihon's rule: resume the last-read chapter if unfinished, else the next unread one.
    private var nextChapter: Chapter? {
        let asc = (manga?.readingChapters ?? []).reversed()
        if let inProgress = asc.filter({ !$0.read && $0.lastPageRead > 0 }).max(by: { ($0.lastRead ?? .distantPast) < ($1.lastRead ?? .distantPast) }) {
            return inProgress
        }
        return asc.first { !$0.read } ?? asc.last
    }

    var body: some View {
        List {
            Section {
                header
                actions
                description
                if let manga { AniListSection(manga: manga) }
                if let manga, let source { SourceRelatedSection(manga: manga, source: source) }
                continueButton
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))

            Section {
                if loading && chapters.isEmpty {
                    HStack { Spacer(); ProgressView(); Spacer() }
                } else if let error, chapters.isEmpty {
                    ErrorStateView(error: error, source: source) { Task { await refresh() } }
                } else if totalChapters == 0 {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("No readable chapters from this source. It may be licensed or hosted elsewhere.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("Find it on another source") { migrate() }.font(.footnote.weight(.semibold))
                    }
                    .padding(.vertical, 8)
                } else if chapters.isEmpty {
                    Text(unreadOnly ? "No unread chapters." : "No chapters match “\(chapterQuery)”.")
                        .font(.footnote).foregroundStyle(.secondary).padding(.vertical, 8)
                } else {
                    let names = mergedSourceNames
                    ForEach(chapters) { ch in
                        ChapterRow(chapter: ch, state: downloads.state(ch), selected: selecting ? selected.contains(ch.key) : nil,
                                   sourceName: ch.manga.flatMap { m in names?[m.key] }, numberOnly: showNumbers) { downloadTapped(ch) }
                            .contentShape(.rect)
                            .onTapGesture { selecting ? toggleSelect(ch) : open(ch) }
                            .swipeActions(edge: .trailing) { swipeButton(ChapterSwipe(rawValue: swipeLeft) ?? .read, ch) }
                            .swipeActions(edge: .leading) { swipeButton(ChapterSwipe(rawValue: swipeRight) ?? .download, ch) }
                            .contextMenu {
                                Button("Select", systemImage: "checkmark.circle") { selected = [ch.key] }
                                Button(ch.bookmark ? "Remove bookmark" : "Bookmark", systemImage: ch.bookmark ? "bookmark.slash" : "bookmark") {
                                    ch.bookmark.toggle(); try? context.save()
                                }
                                Button(ch.read ? "Mark as unread" : "Mark as read") { toggleRead(ch) }
                                Button("Mark previous as read") { markPrevious(ch) }
                                Divider()
                                if ch.downloadedAt != nil {
                                    Button("Delete download", role: .destructive) { downloads.delete(ch) }
                                } else {
                                    Button("Download") { downloads.enqueue([ch]) }
                                }
                            }
                            .swipeActions(edge: .leading) {
                                Button("Previous read") { markPrevious(ch) }.tint(.gray)
                            }
                    }
                }
            } header: {
                chapterHeader
            }
        }
        .listStyle(.plain)
        .refreshable { await refresh() }
        .sheet(isPresented: $editingInfo) { if let manga { EditInfoView(manga: manga) } }
        .confirmationDialog(duplicateTitle, isPresented: Binding(get: { !duplicates.isEmpty }, set: { if !$0 { duplicates = [] } }),
                            titleVisibility: .visible) {
            if let dup = duplicates.first, let manga {
                let srcName = MangaRepository.source(id: dup.sourceId, context: context)?.name ?? dup.sourceId
                Button("Merge into the one from \(srcName)") {
                    MangaRepository.attach(manga, to: dup, context: context); duplicates = []
                    router.push(MangaRoute(sourceId: dup.sourceId, url: dup.url, title: dup.title, cover: dup.coverURL, memo: dup.memo))
                }
                Button("Move it here (migrate)") {
                    MangaRepository.moveProgress(from: dup, to: manga, copyProgress: true, removeOld: true, context: context); duplicates = []
                }
                Button("Open the one from \(srcName)") {
                    duplicates = []
                    router.push(MangaRoute(sourceId: dup.sourceId, url: dup.url, title: dup.title, cover: dup.coverURL, memo: dup.memo))
                }
                Button("Add anyway") { MangaRepository.toggleLibrary(manga, context: context); duplicates = [] }
                Button("Cancel", role: .cancel) { duplicates = [] }
            }
        } message: {
            Text("Merge adds this source's chapters to the title you have; migrate moves your progress here.")
        }
        .navigationTitle(manga?.title ?? route.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { Task { await refresh() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    Button { migrate() } label: { Label("Migrate", systemImage: "arrow.triangle.swap") }
                    if manga?.mergedInto == nil {
                        Button { if let manga { router.push(MergeRoute(mangaKey: manga.key)) } } label: {
                            Label("Merge with another source", systemImage: "arrow.triangle.merge")
                        }
                    }
                    if let m = manga, !m.mergedKeys.isEmpty {
                        Menu {
                            ForEach(m.mergedTitles, id: \.key) { t in
                                Button(role: .destructive) { MangaRepository.unmerge(t.key, from: m, context: context) } label: {
                                    Text("Unmerge \(MangaRepository.source(id: t.sourceId, context: context)?.name ?? t.sourceId)")
                                }
                            }
                        } label: { Label("Merged sources (\(m.mergedKeys.count + 1))", systemImage: "square.stack.3d.up") }
                    }
                    if manga?.inLibrary == true {
                        Button { showCategories = true } label: { Label("Set categories", systemImage: "folder") }
                    }
                    Button { editingInfo = true } label: { Label("Edit info", systemImage: "pencil") }
                    if let u = webURL { ShareLink(item: u) { Label("Share", systemImage: "square.and.arrow.up") } }
                    Menu {
                        Button("Next chapter") { download(unread: 1) }
                        Button("Next 5 chapters") { download(unread: 5) }
                        Button("Next 10 chapters") { download(unread: 10) }
                        Button("All unread") { download(unread: .max) }
                        Button("All chapters") { downloads.enqueue((manga?.readingChapters ?? []).reversed()) }
                        if manga?.chapters.contains(where: { $0.downloadedAt != nil }) == true {
                            Divider()
                            Button("Delete all downloads", role: .destructive) { if let manga { downloads.deleteAll(manga) } }
                        }
                    } label: { Label("Download", systemImage: "arrow.down.circle") }
                    Divider()
                    Button { markAll(read: true) } label: { Label("Mark all as read", systemImage: "checkmark.circle") }
                    Button { markAll(read: false) } label: { Label("Mark all as unread", systemImage: "circle") }
                } label: { Image(systemName: "ellipsis") }
                .accessibilityLabel("More")
            }
        }
        .safeAreaInset(edge: .bottom) { if selecting { selectionBar } }
        .scrollContentBackground(coverColors == nil ? .automatic : .hidden)
        .background(alignment: .top) {
            if let c = coverColors {
                LinearGradient(colors: [c.backdrop.opacity(0.5), c.backdrop.opacity(0.12), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 520).ignoresSafeArea()
                    .transition(.opacity)
            }
        }
        .tint(coverColors?.accent ?? Theme.accent)
        .animation(.easeInOut(duration: 0.4), value: coverColors == nil)
        .task(id: manga?.shownCover ?? route.cover) {
            coverColors = await CoverTint.colors(cover: manga?.shownCover ?? route.cover, referer: source?.baseURL)
        }
        .task { await load() }
        .sheet(isPresented: $showCategories) { if let manga { SetCategoriesSheet(manga: manga) } }
        .fullScreenCover(item: $reader) { ReaderView(route: $0) }
    }

    // MARK: Sections

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            RemoteImage(url: manga?.shownCover ?? route.cover, referer: source?.baseURL, maxPixel: 400)
                .frame(width: 110, height: 165)
                .clipShape(.rect(cornerRadius: Theme.coverRadius))
                .shadow(radius: 4, y: 2)
            VStack(alignment: .leading, spacing: 6) {
                Text(manga?.title ?? route.title).font(.title3.weight(.bold)).lineLimit(4).textSelection(.enabled)
                if let a = manga?.author, !a.isEmpty {
                    Label(a, systemImage: "person").font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
                HStack(spacing: 6) {
                    if let s = manga?.status { Label(s.capitalized, systemImage: statusIcon(s)); Text("·") }
                    Text(source.map { "\($0.name) (\($0.lang.uppercased()))" } ?? route.sourceId)
                }
                .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                if let m = manga, m.inLibrary, m.fetchInterval > 0, let next = m.nextUpdate {
                    // Smart update: how often chapters come out and when the next check is due.
                    Label("Every \(m.fetchInterval == 1 ? "day" : "\(m.fetchInterval) days") · next \(Self.nextText(next))",
                          systemImage: "calendar.badge.clock")
                        .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
                if let u = webURL {
                    Link(u.absoluteString, destination: u)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Button {
                    router.push(GlobalSearchRoute(query: manga?.title ?? route.title))
                } label: {
                    Label("Global Search", systemImage: "magnifyingglass").font(.footnote.weight(.medium))
                }
                .buttonStyle(.borderless)
                .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 12)
        .padding(.top, 8)
        .background(alignment: .bottom) {
            // Cover artwork behind the header, full width, fading into the page (Mihon / Tachimanga style).
            RemoteImage(url: manga?.shownCover ?? route.cover, referer: source?.baseURL, maxPixel: 600)
                .blur(radius: 3)
                .overlay { Color.black.opacity(0.45) }
                .frame(height: 420)
                .clipped()
                .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.55),
                                             .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
                .padding(.horizontal, -16)
                .offset(y: 40)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var actions: some View {
        HStack {
            actionButton(manga?.inLibrary == true ? "In library" : "Add to library",
                         icon: manga?.inLibrary == true ? "heart.fill" : "heart") {
                guard let manga else { return }
                if manga.inLibrary {
                    LibraryRemoval.shared.remove([manga], context: context)
                } else {
                    let d = DuplicateCheck.duplicates(of: manga, context: context)
                    if d.isEmpty { MangaRepository.toggleLibrary(manga, context: context) } else { duplicates = d }
                }
            }
            .foregroundStyle(manga?.inLibrary == true ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            actionButton("Migrate", icon: "arrow.triangle.swap") { migrate() }
                .foregroundStyle(.secondary)
            actionButton("WebView", icon: "globe") {
                if let u = webURL { openURL(u) }
            }
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
    }

    private func actionButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.title3)
                Text(title).font(.caption)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderless)
    }

    @ViewBuilder private var description: some View {
        if let d = manga?.summary, !d.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(d).font(.subheadline).lineLimit(expanded ? nil : 3)
                    .onTapGesture { withAnimation { expanded.toggle() } }
                Button { withAnimation { expanded.toggle() } } label: {
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.footnote.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderless).foregroundStyle(.secondary)
                .accessibilityLabel(expanded ? "Show less" : "Show more")
                if let genres = manga?.genres, !genres.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(genres, id: \.self) { g in
                                Text(g).font(.caption)
                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(Theme.placeholder, in: .capsule)
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 6)
        }
    }

    @ViewBuilder private var continueButton: some View {
        if let next = nextChapter {
            Button { open(next) } label: {
                Text(next.lastPageRead > 0 || next.read ? "Continue reading \(next.name)" : "Start reading \(next.name)")
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .padding(.vertical, 8)
        }
    }

    private var chapterHeader: some View {
        VStack(spacing: 8) {
            HStack(spacing: 18) {
                Text("\(totalChapters) chapters").font(.headline).foregroundStyle(.primary)
                Spacer()
                Button { withAnimation { searchingChapters.toggle(); if !searchingChapters { chapterQuery = "" } } } label: {
                    Image(systemName: "magnifyingglass")
                }
                .accessibilityLabel("Search chapters")
                Button { setSort(descending: !descending) } label: { Image(systemName: descending ? "arrow.down" : "arrow.up") }
                    .accessibilityLabel(descending ? "Newest first" : "Oldest first")
                Menu {
                    Picker("Sort", selection: Binding(get: { sortKey }, set: { setSort($0) })) {
                        Text("By chapter number").tag("number")
                        Text("By upload date").tag("date")
                        Text("By source order").tag("source")
                    }
                    Picker("Show", selection: Binding(get: { showNumbers ? "number" : "name" },
                                                       set: { manga?.chapterDisplay = $0; try? context.save() })) {
                        Text("Chapter names").tag("name")
                        Text("Chapter numbers").tag("number")
                    }
                    Button("Use for all titles", systemImage: "square.on.square") {
                        sortDefault = sortSetting
                        displayDefault = showNumbers ? "number" : "name"
                        // Titles with their own choice follow the new default too.
                        let all = (try? context.fetch(FetchDescriptor<Manga>(predicate: #Predicate { $0.chapterSort != nil || $0.chapterDisplay != nil }))) ?? []
                        for m in all { m.chapterSort = nil; m.chapterDisplay = nil }
                        try? context.save()
                    }
                    Divider()
                    Toggle("Unread only", isOn: $unreadOnly)
                    Toggle("Bookmarked only", isOn: $bookmarkedOnly)
                    if let m = manga, m.scanlators.count > 1 {
                        Picker("Translation group", selection: Binding(
                            get: { m.scanlatorPref ?? "" },
                            set: { m.scanlatorPref = $0.isEmpty ? nil : $0; try? context.save() })) {
                            Text("Automatic").tag("")
                            ForEach(m.scanlators, id: \.name) { s in Text("\(s.name) (\(s.count))").tag(s.name) }
                            Text("Show all releases").tag(Manga.allScanlators)
                        }
                        .pickerStyle(.inline)
                    }
                } label: {
                    Image(systemName: unreadOnly || bookmarkedOnly || manga?.scanlatorPref != nil ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
                }
                .accessibilityLabel("Filter chapters")
            }
            .font(.body)
            if searchingChapters {
                TextField("Chapter name or number", text: $chapterQuery)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
            }
        }
        .textCase(nil)
        .padding(.vertical, 4)
    }

    private func statusIcon(_ s: String) -> String {
        switch s.lowercased() {
        case "ongoing": "clock"
        case "completed": "checkmark.circle"
        case "hiatus": "pause.circle"
        case "cancelled": "xmark.circle"
        default: "questionmark.circle"
        }
    }

    // MARK: Actions

    private func load() async {
        let m = MangaRepository.upsert(sourceId: route.sourceId, url: route.url, title: route.title, cover: route.cover, memo: route.memo, context: context)
        manga = m
        if m.chapters.isEmpty || m.summary == nil { await refresh() }
    }

    private func refresh() async {
        guard let manga else { return }
        loading = true; error = nil
        defer { loading = false }
        do { try await MangaRepository.refresh(manga, context: context) } catch { self.error = error }
        // Merged sources: their chapters too (a failing one doesn't stop the others).
        for other in manga.mergedTitles { _ = try? await MangaRepository.refresh(other, details: false, context: context) }
    }

    private func open(_ ch: Chapter) {
        guard let manga else { return }
        reader = ReaderRoute(mangaKey: manga.key, chapterURL: ch.url)
    }

    /// Queue the next `n` unread chapters in reading order.
    private func download(unread n: Int) {
        let asc = (manga?.readingChapters ?? []).reversed().filter { !$0.read && $0.downloadedAt == nil }
        downloads.enqueue(Array(asc.prefix(n)))
    }

    private func downloadTapped(_ ch: Chapter) {
        switch downloads.state(ch) {
        case .none: downloads.enqueue([ch])
        case .queued, .downloading, .failed: downloads.cancel(ch.key)
        case .downloaded: break   // delete via the context menu, not a stray tap
        }
    }

    // MARK: Multi-select

    private var selecting: Bool { !selected.isEmpty }
    private var selectedChapters: [Chapter] { chapters.filter { selected.contains($0.key) } }

    private func toggleSelect(_ ch: Chapter) {
        if selected.contains(ch.key) { selected.remove(ch.key) } else { selected.insert(ch.key) }
    }

    /// Everything between the first and last selected chapter in the list (Mihon's range select).
    private func selectRange() {
        let idx = chapters.indices.filter { selected.contains(chapters[$0].key) }
        guard let lo = idx.min(), let hi = idx.max() else { return }
        for i in lo...hi { selected.insert(chapters[i].key) }
    }

    private var selectionBar: some View {
        VStack(spacing: 8) {
            HStack {
                Text("\(selected.count) selected").font(.subheadline.weight(.semibold))
                Spacer()
                Button("Range") { selectRange() }.disabled(selected.count < 2)
                Button("All") { selected = Set(chapters.map(\.key)) }
                Button("Done") { selected = [] }.fontWeight(.semibold)
            }
            HStack(spacing: 0) {
                barButton("Read", "checkmark.circle") { let chs = selectedChapters; apply { ReadMarking.markRead($0) }; ReadingDownloads.deleteRead(chs, manual: true) }
                barButton("Unread", "circle") { apply { $0.read = false; $0.lastPageRead = 0 } }
                barButton("Bookmark", "bookmark") { apply { $0.bookmark = true } }
                barButton("Unmark", "bookmark.slash") { apply { $0.bookmark = false } }
                barButton("Download", "arrow.down.circle") { downloads.enqueue(selectedChapters.reversed()); selected = [] }
                barButton("Delete", "trash") { for c in selectedChapters where c.downloadedAt != nil { downloads.delete(c) }; selected = [] }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.bar)
    }

    private func barButton(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) { Image(systemName: icon).font(.title3); Text(title).font(.caption2) }
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(title)
    }

    private func apply(_ change: (Chapter) -> Void) {
        for c in selectedChapters { change(c) }
        try? context.save()
        selected = []
    }

    /// The action a chapter swipe runs (chosen in More › Settings › Chapters).
    @ViewBuilder private func swipeButton(_ action: ChapterSwipe, _ ch: Chapter) -> some View {
        switch action {
        case .none: EmptyView()
        case .read: Button(ch.read ? "Unread" : "Read") { toggleRead(ch) }.tint(Theme.accent)
        case .bookmark: Button(ch.bookmark ? "Unmark" : "Bookmark") { ch.bookmark.toggle(); try? context.save() }.tint(.orange)
        case .download:
            if ch.downloadedAt != nil {
                Button("Delete", role: .destructive) { downloads.delete(ch) }
            } else {
                Button("Download") { downloads.enqueue([ch]) }.tint(.blue)
            }
        case .previousRead: Button("Previous read") { markPrevious(ch) }.tint(.green)
        }
    }

    private func toggleRead(_ ch: Chapter) {
        if ch.read { ch.read = false; ch.lastPageRead = 0 } else { ReadMarking.markRead(ch) }
        try? context.save()
        if ch.read { ReadingDownloads.deleteRead([ch], manual: true) }
    }

    private func migrate() {
        guard let manga else { return }
        router.push(MigrateRoute(mangaKey: manga.key))
    }

    private func markAll(read: Bool) {
        for c in allChapters { c.read = read; if !read { c.lastPageRead = 0 } }
        try? context.save()
        if read { ReadingDownloads.deleteRead(allChapters, manual: true) }
    }

    private func markPrevious(_ ch: Chapter) {
        guard let n = ch.number else { return }
        let earlier = allChapters.filter { ($0.number ?? .infinity) < n }
        for c in earlier { c.read = true }
        try? context.save()
        ReadingDownloads.deleteRead(earlier, manual: true)
    }
}

private struct ChapterRow: View {
    let chapter: Chapter
    var state: DownloadManager.State = .none
    /// nil when not selecting; else whether this row is selected.
    var selected: Bool? = nil
    /// Merged titles: which source this chapter comes from.
    var sourceName: String? = nil
    /// "Chapter 12" instead of the source's chapter name.
    var numberOnly = false
    private var title: String {
        guard numberOnly, let n = chapter.number, n >= 0 else { return chapter.name }
        return "Chapter \(n.rounded() == n ? String(Int(n)) : String(n))"
    }
    var onDownload: () -> Void = {}
    var body: some View {
        HStack(spacing: 12) {
            if let selected {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    if chapter.bookmark { Image(systemName: "bookmark.fill").font(.caption).foregroundStyle(.orange).accessibilityLabel("Bookmarked") }
                    Text(title).font(.subheadline.weight(chapter.read ? .regular : .medium)).lineLimit(2)
                }
                HStack(spacing: 4) {
                    if let d = chapter.uploadDate { Text(ChapterSwipe.dateText(d)) }
                    if !chapter.read && chapter.lastPageRead > 0 { Text("· Page \(chapter.lastPageRead + 1)") }
                    if let s = chapter.scanlator, !s.isEmpty { Text("· \(s)").lineLimit(1) }
                    if let sourceName { Text("· \(sourceName)").lineLimit(1) }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            .opacity(chapter.read ? 0.5 : 1)
            Spacer(minLength: 0)
            if chapter.read {
                Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(.secondary)
                    .accessibilityLabel("Read")
            }
            DownloadIndicator(state: state).onTapGesture(perform: onDownload)
        }
        .padding(.vertical, 6)
    }
}

/// Mihon-style download state on a chapter row: tap to download, tap again to cancel.
struct DownloadIndicator: View {
    let state: DownloadManager.State
    var body: some View {
        Group {
            switch state {
            case .none: Image(systemName: "arrow.down.circle").foregroundStyle(.secondary)
            case .queued: Image(systemName: "circle.dashed").foregroundStyle(.secondary)
            case .downloading(let p):
                ZStack {
                    Circle().stroke(.secondary.opacity(0.3), lineWidth: 2.5)
                    Circle().trim(from: 0, to: max(0.03, p)).stroke(Theme.accent, style: .init(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 20, height: 20)
                .animation(.easeOut(duration: 0.2), value: p)
            case .downloaded: Image(systemName: "arrow.down.circle.fill").foregroundStyle(Theme.accent)
            case .failed: Image(systemName: "exclamationmark.circle").foregroundStyle(.red)
            }
        }
        .font(.title3)
        .frame(width: 30, height: 30)
        .contentShape(.rect)
        .accessibilityLabel(label)
    }
    private var label: String {
        switch state {
        case .none: "Download"
        case .queued: "Queued, tap to cancel"
        case .downloading(let p): "Downloading \(Int(p * 100)) percent, tap to cancel"
        case .downloaded: "Downloaded"
        case .failed: "Download failed, tap to remove"
        }
    }
}

extension MangaDetailView {
    /// "today", "tomorrow", "in 3 days", "in 2 weeks".
    static func nextText(_ date: Date) -> String {
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: .now),
                                                   to: Calendar.current.startOfDay(for: date)).day ?? 0
        switch days {
        case ..<1: return "update due"
        case 1: return "tomorrow"
        case 2..<14: return "in \(days) days"
        default: return "in \(days / 7) weeks"
        }
    }
}

/// What swiping a chapter row does (Mihon: "Chapter on swipe to left/right").
enum ChapterSwipe: String, CaseIterable, Identifiable {
    case none, read, bookmark, download, previousRead
    var id: String { rawValue }
    var label: String {
        switch self {
        case .none: "Nothing"
        case .read: "Mark read / unread"
        case .bookmark: "Bookmark"
        case .download: "Download / delete"
        case .previousRead: "Mark previous as read"
        }
    }

    /// Upload date: "2 days ago" within a week when Relative dates is on, else the date.
    static func dateText(_ d: Date) -> String {
        let relative = UserDefaults.standard.object(forKey: SettingsKeys.relativeDates) as? Bool ?? true
        if relative, d.timeIntervalSinceNow > -7 * 86400 {
            if Calendar.current.isDateInToday(d) { return String(localized: "Today") }
            let f = RelativeDateTimeFormatter(); f.unitsStyle = .full
            return f.localizedString(for: Calendar.current.startOfDay(for: d), relativeTo: Calendar.current.startOfDay(for: .now))
        }
        return AppDate.date(d)
    }
}
