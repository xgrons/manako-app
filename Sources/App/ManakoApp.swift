import SwiftUI
import SwiftData

@main
struct ManakoApp: App {
    static let sharedContainer: ModelContainer = {
        do {
            return try ModelContainer(for: Manga.self, Chapter.self, InstalledSource.self, InstalledExtension.self, MangaCategory.self)
        } catch {
            fatalError("SwiftData container failed: \(error)")
        }
    }()
    var container: ModelContainer { Self.sharedContainer }

    init() {
        // Background tasks must be registered before launch finishes.
        LibraryUpdater.register(container: Self.sharedContainer)
        DownloadManager.shared.attach(Self.sharedContainer.mainContext)
        Diagnostics.shared.start()
        HistoryBackfill.runOnce(Self.sharedContainer)
        LibraryCounts.shared.start(Self.sharedContainer)
    }

    @AppStorage(SettingsKeys.layoutDirection) private var layoutDirection = LayoutDirectionSetting.system.rawValue
    @AppStorage(SettingsKeys.theme) private var theme = ThemeSetting.system.rawValue
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(\.layoutDirection, resolvedDirection)
                .preferredColorScheme(ThemeSetting(rawValue: theme)?.colorScheme)
                .tint(Theme.accent)
                .onChange(of: scenePhase) { _, p in AppLock.shared.scenePhaseChanged(p) }
                .task {
                    AppLock.shared.start()
                    DiskCache.pruneAll()
                    _ = ReadingDownloads.Network.shared   // starts watching the connection (download ahead: Wi-Fi only)
                    SourceStore.shared.bootstrap(context: container.mainContext)
                    await ExtensionManager.shared.loadInstalled(context: container.mainContext)
                    LibraryUpdater.schedule()
                    if UserDefaults.standard.object(forKey: "autoBackup") as? Bool ?? true { BackupService.autoBackupIfDue(container.mainContext) }
                    #if DEBUG
                    await DebugHooks.selfTestIfRequested(context: container.mainContext)
                    await DebugHooks.mihonTestIfRequested(context: container.mainContext)
                    await DebugHooks.translateTestIfRequested(context: container.mainContext)
                    await DebugHooks.benchIfRequested(context: container.mainContext)
                    await DebugHooks.downloadTestIfRequested(context: container.mainContext)
                    await DebugHooks.backupTestIfRequested()
                    await DebugHooks.refreshTestIfRequested(context: container.mainContext)
                    await DebugHooks.aheadTestIfRequested(context: container.mainContext)
                    await DebugHooks.renderCheckIfRequested(context: container.mainContext)
                    await DebugHooks.rewriteProbeIfRequested()
                    await DebugHooks.m4BenchIfRequested(context: container.mainContext)
                    await DebugHooks.pageCheckIfRequested(context: container.mainContext)
                    await DebugHooks.strategyCheckIfRequested()
                    await DebugHooks.deepLCheckIfRequested()
                    await DebugHooks.filterCheckIfRequested(context: container.mainContext)
                    await DebugHooks.aniListCheckIfRequested(context: container.mainContext)
                    DebugHooks.mergeCheckIfRequested()
                    await DebugHooks.demoLibraryIfRequested(context: container.mainContext)
                    #endif
                }
        }
        .modelContainer(container)
    }

    private var resolvedDirection: LayoutDirection {
        #if DEBUG
        if DebugHooks.forceRTL { return .rightToLeft }
        #endif
        return switch LayoutDirectionSetting(rawValue: layoutDirection) ?? .system {
        case .rtl: .rightToLeft
        case .ltr: .leftToRight
        case .system: Locale.current.language.characterDirection == .rightToLeft ? .rightToLeft : .leftToRight
        }
    }
}

enum SettingsKeys {
    static let layoutDirection = "layoutDirection"
    static let theme = "theme"
    static let incognito = "incognito"
    static let downloadedOnly = "downloadedOnly"
    static let translationTarget = "translationTarget"
    static let autoTranslate = "autoTranslate"
    /// Experimental: rewrite Arabic translations with Apple's on-device model (`ArabicRewriter`).
    static let arabicPolish = "arabicPolish"
    /// `TranslationService.rawValue`.
    static let translationService = "translationService"
    /// Category new library titles go into ("" = Default).
    static let defaultCategory = "defaultCategory"
    /// Library tab last shown ("" = Default).
    static let libraryCategory = "libraryCategory"
    /// Library sheet (Mihon): tri-state filters (0 off, 1 only, 2 exclude), sort direction, display.
    static let libFilterDownloaded = "libFilterDownloaded"
    static let libFilterUnread = "libFilterUnread"
    static let libFilterStarted = "libFilterStarted"
    static let libFilterBookmarked = "libFilterBookmarked"
    static let libFilterCompleted = "libFilterCompleted"
    static let librarySortAscending = "librarySortAscending"
    static let libraryDisplay = "libraryDisplay"
    static let libBadgeUnread = "libBadgeUnread"
    static let libBadgeDownloaded = "libBadgeDownloaded"
    static let libBadgeLanguage = "libBadgeLanguage"
    static let libShowTabs = "libShowTabs"
    static let libShowTabCounts = "libShowTabCounts"
    static let libContinueButton = "libContinueButton"
    static let libraryColumns = "libraryColumns"
    static let librarySort = "librarySort"
    static let libraryUnreadOnly = "libraryUnreadOnly"
    static let sourceLanguages = "sourceLanguages"
    static let extensionRepos = "extensionRepos"
    static let showNSFW = "showNSFW"
    static let defaultReadingMode = "defaultReadingMode"
    static let keepScreenOn = "keepScreenOn"
    static let continuousChapters = "continuousChapters"
    /// Webtoon autoscroll, points per second.
    static let autoscrollSpeed = "autoscrollSpeed"
    /// Reader backdrop takes the page's edge colour.
    static let smartBackground = "smartBackground"
    /// Next/previous chapter skips read chapters / other releases of the same number (Mihon reader settings).
    static let skipReadChapters = "skipReadChapters"
    static let skipDuplicateChapters = "skipDuplicateChapters"
    /// Reading a chapter marks the other releases of its number read too (other groups, merged sources).
    static let markDuplicatesRead = "markDuplicatesRead"
    /// Page number at the bottom while the reader bars are hidden.
    static let showPageNumber = "showPageNumber"
    /// Webtoon side margins, as a fraction of the screen width on each side (0–0.25).
    static let webtoonSidePadding = "webtoonSidePadding"
    /// Chapter dates within a week as "2 days ago".
    static let relativeDates = "relativeDates"
    /// Browse and Feed leave out titles already in the library.
    static let hideInLibrary = "hideInLibrary"
    /// Library updates also refresh covers and details / titles (Mihon: "Automatically refresh metadata",
    /// "Update library manga titles to match source").
    static let updateDetails = "updateDetails"
    static let updateTitles = "updateTitles"
    /// Page cache cleared each launch.
    static let clearCacheOnLaunch = "clearCacheOnLaunch"
    /// `ChapterSwipe.rawValue` for swiping a chapter row left (trailing) / right (leading).
    static let swipeLeftAction = "swipeLeftAction"
    static let swipeRightAction = "swipeRightAction"
}

enum LayoutDirectionSetting: String, CaseIterable, Identifiable {
    case system, rtl, ltr
    var id: String { rawValue }
    var label: String {
        switch self { case .system: "System"; case .rtl: "Right to left (Arabic)"; case .ltr: "Left to right" }
    }
}

enum ThemeSetting: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var colorScheme: ColorScheme? {
        switch self { case .system: nil; case .light: .light; case .dark: .dark }
    }
}

/// One-time fill of `Manga.lastReadAt` from chapter history (added after imports already happened).
/// Runs off the main thread on its own context.
nonisolated enum HistoryBackfill {
    private static let key = "historyBackfillV1"

    static func runOnce(_ container: ModelContainer) {
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        Task.detached(priority: .utility) {
            let ctx = ModelContext(container)
            ctx.autosaveEnabled = false
            guard let read = try? ctx.fetch(FetchDescriptor<Chapter>(predicate: #Predicate { $0.lastRead != nil })) else { return }
            var newest: [PersistentIdentifier: Date] = [:]
            var titles: [PersistentIdentifier: Manga] = [:]
            for c in read {
                guard let m = c.manga, let d = c.lastRead else { continue }
                titles[m.persistentModelID] = m
                if (newest[m.persistentModelID] ?? .distantPast) < d { newest[m.persistentModelID] = d }
            }
            for (id, d) in newest { titles[id]?.lastReadAt = d }
            do {
                try ctx.save()
                UserDefaults.standard.set(true, forKey: key)
            } catch {}
        }
    }
}
