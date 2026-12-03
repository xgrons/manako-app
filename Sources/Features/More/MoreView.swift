import SwiftUI
import SwiftData

/// Mihon "More": quick toggles, then app sections.
struct MoreView: View {
    /// Same setting as the library sheet's Downloaded filter (1 = only downloaded).
    @AppStorage(SettingsKeys.libFilterDownloaded) private var downloadedFilter = 0
    @AppStorage(SettingsKeys.incognito) private var incognito = false

    var body: some View {
        List {
            Section {
                VStack(spacing: 6) {
                    Text("ま")
                        .font(.system(size: 40, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                        .frame(width: 72, height: 72)
                        .background(Theme.navy, in: .rect(cornerRadius: 16))
                        .overlay(alignment: .bottom) {
                            Capsule().fill(Theme.accent).frame(width: 40, height: 7).padding(.bottom, 8)
                        }
                    Text("Manako").font(.headline)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            .listRowBackground(Color.clear)

            Section {
                Toggle(isOn: Binding(get: { downloadedFilter == 1 }, set: { downloadedFilter = $0 ? 1 : 0 })) {
                    Label { VStack(alignment: .leading) { Text("Downloaded only"); Text("Filters all titles in your library").font(.caption).foregroundStyle(.secondary) } }
                    icon: { Image(systemName: "icloud.slash") }
                }
                Toggle(isOn: $incognito) {
                    Label { VStack(alignment: .leading) { Text("Incognito mode"); Text("Pauses reading history").font(.caption).foregroundStyle(.secondary) } }
                    icon: { Image(systemName: "eyeglasses") }
                }
            }

            Section {
                NavigationLink { HistoryView() } label: { Label("History", systemImage: "clock.arrow.circlepath") }
                NavigationLink { DownloadsView() } label: {
                    LabeledContent { if !DownloadManager.shared.queue.isEmpty { Text("\(DownloadManager.shared.queue.count)") } }
                    label: { Label("Downloads", systemImage: "arrow.down.circle") }
                }
                NavigationLink { CategoriesView() } label: { Label("Categories", systemImage: "folder") }
                NavigationLink { StatsView() } label: { Label("Statistics", systemImage: "chart.bar") }
                NavigationLink { BackupView() } label: { Label("Backup & restore", systemImage: "externaldrive") }
                NavigationLink { StorageView() } label: { Label("Storage and data", systemImage: "internaldrive") }
                NavigationLink { SecuritySettingsView() } label: { Label("Security", systemImage: "lock") }
            }

            Section {
                NavigationLink { SettingsView() } label: { Label("Settings", systemImage: "gearshape") }
                NavigationLink { AboutView() } label: { Label("About", systemImage: "info.circle") }
            }
        }
        .navigationTitle("More")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct SettingsView: View {
    @AppStorage(SettingsKeys.layoutDirection) private var layoutDirection = LayoutDirectionSetting.system.rawValue
    @AppStorage(SettingsKeys.theme) private var theme = ThemeSetting.system.rawValue
    @AppStorage(SettingsKeys.translationTarget) private var target = "ar"
    @AppStorage(SettingsKeys.autoTranslate) private var autoTranslate = false
    @AppStorage(SettingsKeys.arabicPolish) private var arabicPolish = false
    @AppStorage(SettingsKeys.showNSFW) private var showNSFW = false
    @AppStorage(SettingsKeys.defaultReadingMode) private var defaultMode = ReadingMode.webtoon.rawValue
    @AppStorage(SettingsKeys.keepScreenOn) private var keepScreenOn = true
    @AppStorage(LibraryUpdater.alertsKey) private var alerts = false
    @AppStorage(LibraryUpdater.autoDownloadKey) private var autoDownload = false
    @AppStorage(LibraryUpdater.skipCompletedKey) private var skipCompleted = true
    @AppStorage(LibraryUpdater.smartUpdateKey) private var smartUpdate = true
    @AppStorage(LibraryUpdater.skipUnreadKey) private var skipUnread = false
    @AppStorage(LibraryUpdater.skipNotStartedKey) private var skipNotStarted = false
    @AppStorage(ReadingDownloads.aheadKey) private var downloadAhead = 0
    @AppStorage(ReadingDownloads.wifiOnlyKey) private var aheadWifiOnly = true
    @AppStorage(ReadingDownloads.deleteAfterReadKey) private var deleteAfterRead = false
    @AppStorage(ReadingDownloads.deleteManualKey) private var deleteManual = false
    @AppStorage(ReadingDownloads.deleteBookmarkedKey) private var deleteBookmarked = false
    @AppStorage(SettingsKeys.markDuplicatesRead) private var markDuplicates = true
    @AppStorage(SettingsKeys.relativeDates) private var relativeDates = true
    @AppStorage(SettingsKeys.swipeLeftAction) private var swipeLeft = ChapterSwipe.read.rawValue
    @AppStorage(SettingsKeys.swipeRightAction) private var swipeRight = ChapterSwipe.download.rawValue
    @AppStorage(SettingsKeys.hideInLibrary) private var hideInLibrary = false
    @AppStorage(AppDate.dateKey) private var dateFormat = AppDate.DateStyle.system.rawValue
    @AppStorage(AppDate.timeKey) private var timeFormat = AppDate.TimeStyle.system.rawValue
    @AppStorage(DownloadManager.sourcesKey) private var sourcesAtOnce = 1
    @AppStorage(DownloadManager.pagesKey) private var pagesAtOnce = 3
    @AppStorage(SettingsKeys.updateDetails) private var updateDetails = false
    @AppStorage(SettingsKeys.updateTitles) private var updateTitles = false

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Theme", selection: $theme) {
                    ForEach(ThemeSetting.allCases) { Text($0.label).tag($0.rawValue) }
                }
                Picker("Layout direction", selection: $layoutDirection) {
                    ForEach(LayoutDirectionSetting.allCases) { Text($0.label).tag($0.rawValue) }
                }
                Toggle("Tint title pages with the cover's colour", isOn: Binding(
                    get: { UserDefaults.standard.object(forKey: CoverTint.key) as? Bool ?? true },
                    set: { UserDefaults.standard.set($0, forKey: CoverTint.key) }))
                Picker("Date format", selection: $dateFormat) {
                    ForEach(AppDate.DateStyle.allCases) { s in
                        Text(s == .system ? "System (\(AppDate.date(.now, style: s)))" : AppDate.date(.now, style: s)).tag(s.rawValue)
                    }
                }
                Picker("Time format", selection: $timeFormat) {
                    ForEach(AppDate.TimeStyle.allCases) { s in
                        Text(s == .system ? "System (\(AppDate.time(.now, style: s)))" : AppDate.time(.now, style: s)).tag(s.rawValue)
                    }
                }
            }
            Section {
                Toggle("New chapter alerts", isOn: Binding(get: { alerts }, set: { on in
                    if on { Task { alerts = await LibraryUpdater.requestPermission() } } else { alerts = false }
                }))
                Toggle("Download new chapters", isOn: $autoDownload)
                Toggle("Smart update", isOn: $smartUpdate)
                Toggle("Skip completed titles", isOn: $skipCompleted)
                Toggle("Skip titles with unread chapters", isOn: $skipUnread)
                Toggle("Skip titles not started", isOn: $skipNotStarted)
                Toggle("Refresh covers and details", isOn: $updateDetails)
                Toggle("Update titles to match source", isOn: $updateTitles)
            } header: { Text("Library updates") } footer: {
                Text("Smart update skips titles whose next chapter isn't expected yet, from how often chapters came out before (shown on each title's page). iOS checks your library in the background a few times a day; pull down in Library or Updates to check now.")
            }
            Section {
                Stepper("Sources at once: \(sourcesAtOnce)", value: $sourcesAtOnce, in: 1...4)
                Stepper("Pages at once: \(pagesAtOnce)", value: $pagesAtOnce, in: 1...8)
                Picker("Download ahead", selection: $downloadAhead) {
                    Text("Off").tag(0)
                    ForEach([2, 3, 5, 10], id: \.self) { Text("\($0) chapters").tag($0) }
                }
                if downloadAhead > 0 { Toggle("Only on Wi-Fi", isOn: $aheadWifiOnly) }
                Toggle("Delete after reading", isOn: $deleteAfterRead)
                Toggle("Delete when marked read by hand", isOn: $deleteManual)
                Toggle("Delete when removed from library", isOn: Binding(
                    get: { UserDefaults.standard.object(forKey: LibraryRemoval.deleteKey) as? Bool ?? true },
                    set: { UserDefaults.standard.set($0, forKey: LibraryRemoval.deleteKey) }))
                if deleteAfterRead || deleteManual {
                    Toggle("Delete bookmarked chapters too", isOn: $deleteBookmarked)
                    NavigationLink("Never delete in categories") { DeleteExclusionsView() }
                }
            } header: { Text("Downloads") } footer: {
                Text("Sources at once: chapters from different sources download side by side (one per source, so sites don't block you); pages at once is per chapter. Download ahead queues the next unread chapters of library titles when you open a chapter. Delete after reading removes a chapter's download once it's read and you close the reader; marked read by hand covers the title page's read buttons.")
            }
            Section {
                Toggle("Mark duplicate chapters read", isOn: $markDuplicates)
                Toggle("Relative dates", isOn: $relativeDates)
                Picker("Swipe left", selection: $swipeLeft) { ForEach(ChapterSwipe.allCases) { Text($0.label).tag($0.rawValue) } }
                Picker("Swipe right", selection: $swipeRight) { ForEach(ChapterSwipe.allCases) { Text($0.label).tag($0.rawValue) } }
            } header: { Text("Chapters") } footer: {
                Text("Mark duplicate chapters read: reading a chapter marks its other releases (other groups, merged sources) read too. Relative dates show this week's chapters as “2 days ago”.")
            }
            Section {
                Picker("Translate into", selection: $target) {
                    Text("Arabic").tag("ar")
                    Text("English").tag("en")
                }
                Toggle("Translate pages", isOn: $autoTranslate)
                NavigationLink {
                    TranslationServiceView()
                } label: {
                    LabeledContent("Translation service", value: TranslationService.current == .deepl ? "DeepL" : "Apple")
                }
            } header: { Text("Translation") } footer: {
                Text("From Korean, English, Japanese and Chinese. You can also turn translation on and off in the reader.")
            }
            if !BenchStore.load().isEmpty {
                Section {
                    NavigationLink("Rate translations") { RateTranslationsView() }
                } footer: { Text("Benchmark: rate the sampled bubbles 1–5.") }
            }
            Section {
                Toggle("Polish Arabic with Apple Intelligence", isOn: $arabicPolish)
                    .disabled(target != "ar")
            } header: { Text("Experimental") } footer: {
                Text(ArabicRewriter.statusText + " Each page's bubbles are rewritten together into more natural dialogue after translating. Apple doesn't officially support Arabic for this yet: most lines read better, some get worse, and a page takes a few seconds longer. Pages translated before keep their old text.")
            }
            Section {
                NavigationLink("Source languages") { LanguagesView() }
                NavigationLink("Global search order") { SearchOrderView() }
                Toggle("Show 18+ sources and extensions", isOn: $showNSFW)
                Toggle("Hide titles already in library", isOn: $hideInLibrary)
            } header: { Text("Browse") }
            Section {
                Picker("Default reading mode", selection: $defaultMode) {
                    Text("Automatic").tag("auto")
                    ForEach(ReadingMode.allCases) { Text($0.label).tag($0.rawValue) }
                }
                Toggle("Keep screen on while reading", isOn: $keepScreenOn)
            } header: { Text("Reader") } footer: {
                Text("Webtoon (vertical scroll) is the default. Automatic picks paged right-to-left for Japanese manga. Each series can override this from the reader.")
            }
        }
        .navigationTitle("Settings")
    }
}

/// Statistics (Mihon): library, chapters, reading time and the most-read titles.
private struct StatsView: View {
    @Query(filter: #Predicate<Manga> { $0.inLibrary }) private var library: [Manga]
    @Query(filter: #Predicate<Manga> { $0.readSeconds > 0 }, sort: \Manga.readSeconds, order: .reverse) private var timed: [Manga]
    @Query private var categories: [MangaCategory]
    @Environment(\.modelContext) private var context
    @State private var readCount = 0
    @State private var total = 0
    @State private var bookmarks = 0
    @State private var downloaded = 0
    private var counts: LibraryCounts { LibraryCounts.shared }

    private static func duration(_ s: Double) -> String {
        let f = DateComponentsFormatter()
        f.allowedUnits = s >= 86400 ? [.day, .hour] : [.hour, .minute]
        f.unitsStyle = .abbreviated
        return f.string(from: s) ?? "0m"
    }

    var body: some View {
        List {
            Section("Library") {
                LabeledContent("Titles", value: "\(library.count)")
                LabeledContent("Started", value: "\(library.filter { $0.lastReadAt != nil }.count)")
                LabeledContent("Completed", value: "\(library.filter { ["completed", "publishing finished"].contains(($0.status ?? "").lowercased()) }.count)")
                LabeledContent("Categories", value: "\(categories.count)")
                LabeledContent("Sources", value: "\(Set(library.map(\.sourceId)).count)")
            }
            Section("Chapters") {
                LabeledContent("Total", value: "\(total)")
                LabeledContent("Read", value: "\(readCount)")
                LabeledContent("Unread in library", value: "\(counts.unread.values.reduce(0, +))")
                LabeledContent("Downloaded", value: "\(downloaded)")
                LabeledContent("Bookmarked", value: "\(bookmarks)")
            }
            Section {
                LabeledContent("Total", value: Self.duration(timed.reduce(0) { $0 + $1.readSeconds }))
                ForEach(timed.prefix(5)) { m in
                    LabeledContent { Text(Self.duration(m.readSeconds)) } label: { Text(m.title).lineLimit(1) }
                }
            } header: { Text("Reading time") } footer: {
                Text("Counted while a chapter is open, since this version. Incognito reading isn't counted.")
            }
        }
        .navigationTitle("Statistics")
        .task {
            readCount = (try? context.fetchCount(FetchDescriptor<Chapter>(predicate: #Predicate { $0.read }))) ?? 0
            total = (try? context.fetchCount(FetchDescriptor<Chapter>())) ?? 0
            bookmarks = (try? context.fetchCount(FetchDescriptor<Chapter>(predicate: #Predicate { $0.bookmark }))) ?? 0
            downloaded = (try? context.fetchCount(FetchDescriptor<Chapter>(predicate: #Predicate { $0.downloadedAt != nil }))) ?? 0
        }
    }
}

private struct AboutView: View {
    var body: some View {
        List {
            LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
            LabeledContent("Build", value: "Personal (sideloaded)")
            Text("Manako: a manga & manhwa reader for iOS with Mihon extensions and on-device translation. Content comes from third-party sources.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .navigationTitle("About")
    }
}

struct PlaceholderView: View {
    let title: String
    let milestone: String
    var body: some View {
        EmptyStateView(face: "(￣▽￣)ノ", message: "\(title) is planned for \(milestone).")
            .navigationTitle(title)
    }
}

/// Drag languages into the order global search goes through its sources.
private struct SearchOrderView: View {
    @AppStorage(SettingsKeys.sourceLanguages) private var languages = SourceLanguages.defaultValue
    @AppStorage(SourceLanguages.searchOrderKey) private var saved = SourceLanguages.searchOrderDefault.joined(separator: ",")
    @State private var order: [String] = []

    var body: some View {
        List {
            Section {
                ForEach(order, id: \.self) { code in Text(SourceLanguages.name(code)) }
                    .onMove { order.move(fromOffsets: $0, toOffset: $1); saved = order.joined(separator: ",") }
            } footer: {
                Text("Global search shows sources in this order, and searches them in this order. Only the languages turned on in Source languages are listed.")
            }
            Section {
                Button("Reset to Arabic, English, Korean, Japanese") {
                    saved = SourceLanguages.searchOrderDefault.joined(separator: ",")
                    order = visible()
                }
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Global search order")
        .onAppear { order = visible() }
    }

    /// The full order with the languages that are turned on; moving them keeps the others' places at the end.
    private func visible() -> [String] {
        _ = saved
        return SourceLanguages.searchOrder.filter { SourceLanguages.set(languages).contains($0) }
    }
}

/// Categories whose downloads delete-after-reading leaves alone.
private struct DeleteExclusionsView: View {
    @Query(sort: \MangaCategory.order) private var categories: [MangaCategory]
    @AppStorage(ReadingDownloads.deleteExcludedKey) private var excluded = ""
    var body: some View {
        List {
            if categories.isEmpty { Text("No categories yet (Library › ⋯ › Edit categories).").foregroundStyle(.secondary) }
            ForEach(categories) { c in
                let ids = Set(excluded.split(separator: ",").map(String.init))
                Button {
                    var s = ids
                    if s.contains(c.id) { s.remove(c.id) } else { s.insert(c.id) }
                    excluded = s.sorted().joined(separator: ",")
                } label: {
                    HStack {
                        Text(c.name).foregroundStyle(.primary)
                        Spacer()
                        if ids.contains(c.id) { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                    }
                }
            }
        }
        .navigationTitle("Never delete in")
    }
}

private struct LanguagesView: View {
    @AppStorage(SettingsKeys.sourceLanguages) private var languages = SourceLanguages.defaultValue
    var body: some View {
        List(SourceLanguages.choices, id: \.self) { code in
            let on = SourceLanguages.set(languages).contains(code)
            Button {
                var st = SourceLanguages.set(languages)
                if on { st.remove(code) } else { st.insert(code) }
                languages = st.sorted().joined(separator: ",")
            } label: {
                HStack {
                    Text(SourceLanguages.name(code)).foregroundStyle(.primary)
                    Spacer()
                    if on { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                }
            }
        }
        .navigationTitle("Source languages")
    }
}


/// Apple (on device) or DeepL (online, the owner's API key in the Keychain), with the month's DeepL usage.
private struct TranslationServiceView: View {
    @AppStorage(SettingsKeys.translationService) private var service = TranslationService.apple.rawValue
    @State private var keyText = ""
    @State private var hasKey = DeepLClient.key != nil
    @State private var usage: DeepLClient.Usage?
    @State private var status: String?
    @State private var checking = false

    var body: some View {
        Form {
            Section {
                Picker("Service", selection: $service) {
                    ForEach(TranslationService.allCases) { Text($0.label).tag($0.rawValue) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } footer: {
                Text("DeepL translates each page's bubbles together, using the rest of the page as context, and usually reads more naturally. It needs internet; without it, or when the month's characters run out, pages use Apple's translator. Pages translated before keep their text.")
            }
            Section {
                if hasKey {
                    LabeledContent("API key", value: "Saved")
                    Button("Remove key", role: .destructive) {
                        DeepLClient.key = nil; hasKey = false; usage = nil; status = nil
                    }
                } else {
                    SecureField("DeepL API key", text: $keyText)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Save key") {
                        DeepLClient.key = keyText; keyText = ""; hasKey = DeepLClient.key != nil
                        Task { await refresh() }
                    }
                    .disabled(keyText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } header: { Text("DeepL") } footer: {
                Text("Get a free key at deepl.com (DeepL API Free, 500,000 characters a month). It's stored in this iPhone's Keychain.")
            }
            if hasKey {
                Section("This month") {
                    if let u = usage {
                        LabeledContent("Characters used", value: "\(u.character_count.formatted()) of \(u.character_limit.formatted())")
                        ProgressView(value: Double(u.character_count), total: Double(max(u.character_limit, 1)))
                    } else if checking {
                        ProgressView()
                    }
                    if let status { Text(status).font(.footnote).foregroundStyle(.red) }
                    if let e = TranslationCoordinator.shared.lastDeepLError {
                        Text("Last page used Apple: \(e)").font(.footnote).foregroundStyle(.secondary)
                    }
                    Button("Check key and usage") { Task { await refresh() } }
                }
            }
        }
        .navigationTitle("Translation service")
        .navigationBarTitleDisplayMode(.inline)
        .task { if hasKey { await refresh() } }
    }

    private func refresh() async {
        checking = true; defer { checking = false }
        do { usage = try await DeepLClient.usage(); status = nil }
        catch { status = error.localizedDescription }
    }
}
