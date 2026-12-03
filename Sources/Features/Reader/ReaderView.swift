import SwiftUI
import SwiftData
@preconcurrency import Translation

/// Chapter reader with three modes (plan M2): continuous webtoon, paged right-to-left, paged left-to-right.
/// Mode = per-series override → Settings default → auto (genres / source language).
struct ReaderView: View {
    let route: ReaderRoute
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SettingsKeys.incognito) private var incognito = false
    @AppStorage(SettingsKeys.defaultReadingMode) private var defaultMode = ReadingMode.webtoon.rawValue
    @AppStorage(SettingsKeys.keepScreenOn) private var keepScreenOn = true
    @AppStorage(SettingsKeys.continuousChapters) private var continuous = true
    @AppStorage(SettingsKeys.autoscrollSpeed) private var autoSpeed = 80.0
    @AppStorage(SettingsKeys.smartBackground) private var smartBackground = true
    @AppStorage(SettingsKeys.skipReadChapters) private var skipRead = false
    @AppStorage(SettingsKeys.skipDuplicateChapters) private var skipDuplicates = true
    @AppStorage(SettingsKeys.showPageNumber) private var showPageNumber = true
    @AppStorage(SettingsKeys.webtoonSidePadding) private var sidePadding = 0.0
    /// Webtoon autoscroll on (a tap pauses it).
    @State private var autoscrolling = false

    @State private var chapterURL: String
    @State private var pages: [SPage] = []
    @State private var loading = true
    @State private var error: Error?
    @State private var current: Int?
    @State private var showBars = true
    @State private var showSettings = false
    @State private var mode: ReadingMode = .webtoon
    @State private var restoreTarget: Int?
    /// Webtoon mode: chapters loaded into one continuous strip, in reading order. The next chapter is appended
    /// near the end of the last one, and scrolling into it makes it the current chapter without a reload.
    @State private var chain: [LoadedChapter] = []
    /// Set while switching `chapterURL` to a chapter already in `chain`, so the reload task leaves it alone.
    @State private var seamlessSwitch = false
    @State private var appending = false
    @AppStorage(SettingsKeys.autoTranslate) private var translateOn = false
    @AppStorage(SettingsKeys.translationTarget) private var target = "ar"
    @State private var downloadConfig: TranslationSession.Configuration?
    private var store: TranslationStore { TranslationStore.shared }

    init(route: ReaderRoute) {
        self.route = route
        _chapterURL = State(initialValue: route.chapterURL)
    }

    /// Looked up once: these were fetched from the store on every access, several times per redraw.
    @State private var mangaRef: Manga?
    @State private var sourceRef: InstalledSource?
    @State private var chapterRef: Chapter?
    @State private var orderCache: [Chapter] = []
    /// Chapter count `orderCache` was built from (a refresh that adds chapters rebuilds it).
    @State private var orderBasis = -1
    /// Reading time (Statistics): counted while the reader is open and the app is in front.
    @State private var sessionStart: Date?
    @Environment(\.scenePhase) private var scenePhase
    /// How far the back swipe has dragged the reader to the right.
    @State private var backDrag: CGFloat = 0
    /// Chapters opened in this reader session (delete after reading runs on them when the reader closes).
    @State private var sessionChapters: [Chapter] = []
    /// Readers on screen (not observed: views behind the reader check it to skip work while hidden).
    static var openCount = 0
    /// Page progress not yet written to the store. Writing it on every page made SwiftData autosave every few
    /// seconds, and every save reloads the library's queries and re-sorts the library under the reader
    /// (30–40 ms frames while scrolling). Written every 30 s, on chapter change, on leaving and in the background.
    @State private var pendingProgress: (chapter: Chapter, page: Int)?
    @State private var lastFlush = Date.now
    private var manga: Manga? { mangaRef ?? MangaRepository.manga(key: route.mangaKey, context: context) }
    private var chapter: Chapter? {
        if let c = chapterRef, c.url == chapterURL { return c }
        return Self.find(chapterURL, in: manga)
    }
    /// The chapter with `url` on this title or one of its merged sources.
    private static func find(_ url: String, in m: Manga?) -> Chapter? {
        guard let m else { return nil }
        return m.chapters.first { $0.url == url } ?? m.mergedTitles.lazy.compactMap { $0.chapters.first { $0.url == url } }.first
    }
    /// The current chapter's source (merged titles read chapters from several).
    private var source: InstalledSource? {
        sourceRef ?? (chapter?.manga ?? manga).flatMap { MangaRepository.source(id: $0.sourceId, context: context) }
    }

    private func cacheLookups() {
        if mangaRef == nil { mangaRef = MangaRepository.manga(key: route.mangaKey, context: context) }
        chapterRef = Self.find(chapterURL, in: mangaRef)
        let sourceId = chapterRef?.manga?.sourceId ?? mangaRef?.sourceId
        if sourceRef?.id != sourceId { sourceRef = sourceId.flatMap { MangaRepository.source(id: $0, context: context) } }
        if let c = chapterRef, !sessionChapters.contains(where: { $0 === c }) { sessionChapters.append(c) }
        let count = ([mangaRef].compactMap { $0 } + (mangaRef?.mergedTitles ?? [])).reduce(0) { $0 + $1.chapters.count }
        if !orderCache.contains(where: { $0.url == chapterURL }) || orderBasis != count {
            orderCache = computeOrder(); orderBasis = count
        }
    }

    /// Source language: the per-series override, else the extension's language (unless it's multi-language).
    private var sourceLang: String? {
        if let l = manga?.sourceLanguage, !l.isEmpty { return l }
        guard let l = source?.lang, !["all", "multi", "other", "", "none"].contains(l.lowercased()) else { return nil }
        return l
    }
    /// Already in the target language (Arabic sources): never translate.
    private var alreadyTarget: Bool { sourceLang.map { $0.hasPrefix(target) } ?? false }
    private var translating: Bool { translateOn && !alreadyTarget }

    /// Chapters in reading order (ascending).
    /// Reading order follows the chapter list (one release per number), unless this chapter is a release that
    /// list hides (opened from "Show all releases") — then all releases, so next/previous still work.
    /// Worked out in `cacheLookups` (once per chapter): sorting every chapter of a long series on each redraw
    /// (next/previous buttons, chapter end) cost several ms per frame.
    private var ordered: [Chapter] { orderCache }
    private func computeOrder() -> [Chapter] {
        guard let m = manga else { return [] }
        let visible = m.readingChapters
        if visible.contains(where: { $0.url == chapterURL }) { return visible.reversed() }
        // A release the list hides (opened from "Show all releases"): that source's full list.
        return ((Self.find(chapterURL, in: m)?.manga ?? m).sortedChapters).reversed()
    }
    private var nextChapter: Chapter? { neighbour(of: chapterURL, forward: true) }
    private var previousChapter: Chapter? { neighbour(of: chapterURL, forward: false) }

    /// The next/previous chapter in reading order, skipping read chapters and other releases of the same number
    /// when those settings are on (if everything ahead is read, the plain neighbour).
    private func neighbour(of url: String, forward: Bool) -> Chapter? {
        guard let i = ordered.firstIndex(where: { $0.url == url }) else { return nil }
        let number = ordered[i].number
        let range = forward ? Array(ordered[(i + 1)...]) : Array(ordered[..<i].reversed())
        let plain = range.first { !(skipDuplicates && number != nil && $0.number == number) }
        guard skipRead else { return plain }
        return range.first { !$0.read && !(skipDuplicates && number != nil && $0.number == number) } ?? plain
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                SmartReaderBackground(key: currentPageKey, edge: mode.isPaged ? .frame : .bottom).ignoresSafeArea()
                content(size: geo.size)
            }
            .overlay(alignment: .top) { if showBars { topBar } }
            .overlay(alignment: .bottom) { if showBars { bottomBar } }
            .animation(.easeInOut(duration: 0.2), value: showBars)
            .overlay(alignment: .bottom) {
                // Page number while the bars are hidden (Mihon).
                if showPageNumber, !showBars, !pages.isEmpty, let c = current, c < pages.count {
                    Text("\(c + 1) / \(pages.count)")
                        .font(.caption2.monospacedDigit().weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.black.opacity(0.45), in: .capsule)
                        .padding(.bottom, 4)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .center) {
                if let t = PageActions.shared.toast {
                    Text(t).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(.black.opacity(0.75), in: .capsule)
                        .transition(.opacity).allowsHitTesting(false)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: PageActions.shared.toast)
            .environment(\.readerMangaKey, route.mangaKey)
            .offset(x: backDrag)
            // Swipe from the left edge to go back, like the rest of the app (the reader is a full-screen cover,
            // which has no back swipe of its own).
            .overlay(alignment: .leading) {
                Color.clear
                    .frame(width: 22)
                    .contentShape(.rect)
                    .ignoresSafeArea()
                    .gesture(DragGesture(minimumDistance: 8, coordinateSpace: .global)
                        .onChanged { v in backDrag = max(0, v.translation.width) }
                        .onEnded { v in
                            let w = geo.size.width
                            if v.translation.width > w * 0.3 || v.predictedEndTranslation.width > w * 0.6 {
                                withAnimation(.easeOut(duration: 0.18)) { backDrag = w } completion: {
                                    var t = Transaction(); t.disablesAnimations = true
                                    withTransaction(t) { dismiss() }
                                }
                            } else {
                                withAnimation(.spring(duration: 0.25)) { backDrag = 0 }
                            }
                        })
            }
        }
        .statusBarHidden(!showBars)
        .persistentSystemOverlays(showBars ? .automatic : .hidden)
        .task(id: chapterURL) {
            flushProgress()
            cacheLookups()
            if let ch = chapter { ReadingDownloads.downloadAhead(after: ch, ordered: ordered) }
            if seamlessSwitch { seamlessSwitch = false; return }
            await loadPages()
        }
        .onChange(of: current) { _, new in saveProgress(new); prefetch(after: new); appendNextIfNeeded(new) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { sessionStart = .now } else { flushProgress(); addReadingTime() }
        }
        .onAppear {
            Self.openCount += 1
            sessionStart = .now
            cacheLookups()
            TranslationStore.shared.glossary = Glossary(manga?.glossary)
            mode = ReadingMode.resolve(manga: manga, source: source, defaultSetting: defaultMode)
            #if DEBUG
            if DebugHooks.scrollBench { mode = .webtoon; showBars = false }
            #endif
            UIApplication.shared.isIdleTimerDisabled = keepScreenOn
        }
        .onDisappear {
            Self.openCount -= 1
            flushProgress()
            ReadingDownloads.deleteRead(sessionChapters)
            addReadingTime()
            UIApplication.shared.isIdleTimerDisabled = false
            try? context.save()
        }
        .sheet(isPresented: $showSettings) { settingsSheet }
        // Apple's on-device model download sheet, when a language pair is missing.
        .onChange(of: store.pendingDownload?.source) { _, src in
            guard let src, let tgt = store.pendingDownload?.target else { return }
            downloadConfig = .init(source: Locale.Language(identifier: src), target: Locale.Language(identifier: tgt))
        }
        .translationTask(downloadConfig) { session in
            do { try await session.prepareTranslation() } catch {}
            if let p = store.pendingDownload { TranslationCoordinator.shared.invalidate(source: p.source, target: p.target) }
            store.retryAfterDownload()
            downloadConfig = nil
        }
        .environment(\.layoutDirection, .leftToRight) // reader chrome never mirrors
    }

    // MARK: Content

    @ViewBuilder
    private func content(size: CGSize) -> some View {
        if loading {
            ProgressView().tint(.white)
        } else if let error {
            ErrorStateView(error: error, source: source) { Task { await loadPages() } }
                .environment(\.colorScheme, .dark)
        } else if mode.isPaged {
            PagedReader(pages: pages, source: source, rtl: mode == .pagedRTL, size: size,
                        translate: translating, target: target, hint: sourceLang,
                        current: $current, restoreTarget: $restoreTarget,
                        onTapZone: handleTap, end: { chapterEnd })
                .ignoresSafeArea()
        } else {
            WebtoonReader(chain: chain, currentURL: chapterURL, source: source, width: size.width * (1 - 2 * min(max(sidePadding, 0), 0.25)),
                          translate: translating, target: target, hint: sourceLang,
                          current: $current, restoreTarget: $restoreTarget,
                          autoscroll: autoscrolling, autoSpeed: autoSpeed, onAutoEnd: { autoscrolling = false; showBars = true },
                          onTap: {
                              if autoscrolling { autoscrolling = false; showBars = true } else { showBars.toggle() }
                          }, onEnterChapter: enterChapter,
                          divider: { finished, next in chapterDivider(finished: finished, next: next) },
                          end: { chapterEnd })
                .ignoresSafeArea()
        }
    }

    /// Paged tap zones (Mihon's default "L-shaped" simplified): outer thirds turn pages, middle toggles bars.
    /// In RTL the left side moves *forward*.
    private func handleTap(_ fraction: CGFloat) {
        let forward: Bool?
        if fraction < 0.33 { forward = mode == .pagedRTL }
        else if fraction > 0.67 { forward = mode != .pagedRTL }
        else { forward = nil }
        guard let forward else { showBars.toggle(); return }
        let i = current ?? 0
        let target = forward ? i + 1 : i - 1
        if target >= 0 && target <= pages.count { withAnimation(.easeOut(duration: 0.2)) { current = target } }
        if showBars { showBars = false }
    }

    private var chapterEnd: some View {
        VStack(spacing: 12) {
            Text("Finished: \(chapter?.name ?? "")").foregroundStyle(.white.opacity(0.7)).font(.footnote)
            if let next = nextChapter {
                Button { go(to: next) } label: { Label("Next: \(next.name)", systemImage: mode == .webtoon ? "chevron.down" : "chevron.forward").lineLimit(1) }
                    .buttonStyle(.borderedProminent)
            } else {
                Text("No next chapter").foregroundStyle(.white.opacity(0.5)).font(.footnote)
            }
        }
        .padding(.vertical, 60)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
        .onAppear { markRead() }
    }

    /// Between two chapters of the continuous strip.
    private func chapterDivider(finished: String, next: String) -> some View {
        let done = manga?.chapters.first { $0.url == finished }
        let upcoming = manga?.chapters.first { $0.url == next }
        return VStack(spacing: 6) {
            Text("Finished: \(done?.name ?? "")").foregroundStyle(.white.opacity(0.55)).font(.footnote)
            Label(upcoming?.name ?? "Next chapter", systemImage: "chevron.down")
                .foregroundStyle(.white.opacity(0.85)).font(.subheadline.weight(.semibold)).lineLimit(1)
        }
        .padding(.vertical, 36)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
        .onAppear { markRead(url: finished) }
    }

    // MARK: Chrome

    private var topBar: some View {
        HStack(spacing: 14) {
            Button { dismiss() } label: { Image(systemName: "chevron.backward").font(.title3.weight(.semibold)) }
                .accessibilityLabel("Close reader")
            VStack(alignment: .leading, spacing: 1) {
                Text(manga?.title ?? "").font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(chapter?.name ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if !alreadyTarget { Button { translateOn.toggle() } label: {
                ZStack {
                    Image(systemName: translateOn ? "character.bubble.fill" : "character.bubble")
                        .foregroundStyle(translateOn ? Theme.accent : .primary)
                    if translateOn && store.activeCount > 0 {
                        ProgressView().controlSize(.mini).offset(x: 12, y: -10)
                    }
                }
            }
            .accessibilityLabel(translateOn ? "Turn translation off" : "Translate to \(TranslationCoordinator.TranslateError.name(target))") }
            Button {
                if let ch = chapter { ch.bookmark.toggle(); try? context.save() }
            } label: {
                Image(systemName: chapter?.bookmark == true ? "bookmark.fill" : "bookmark")
                    .foregroundStyle(chapter?.bookmark == true ? Color.orange : .primary)
            }
            .accessibilityLabel(chapter?.bookmark == true ? "Remove bookmark" : "Bookmark chapter")
            Button { showSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                .accessibilityLabel("Reader settings")
        }
        .padding(.horizontal).padding(.vertical, 10)
        .background(.ultraThinMaterial)
        .environment(\.colorScheme, .dark)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    private var bottomBar: some View {
        HStack(spacing: 16) {
            Button { if let p = previousChapter { go(to: p) } } label: { Image(systemName: "backward.end.fill") }
                .disabled(previousChapter == nil).accessibilityLabel("Previous chapter")
            if pages.count > 1 {
                Slider(value: Binding(
                    get: { Double(min(current ?? 0, pages.count - 1)) },
                    set: { current = Int($0.rounded()) }), in: 0...Double(pages.count - 1), step: 1)
                    // RTL manga: the slider fills from the right, like the pages.
                    .environment(\.layoutDirection, mode == .pagedRTL ? .rightToLeft : .leftToRight)
            } else { Spacer() }
            Text("\(min((current ?? 0) + 1, max(pages.count, 1)))/\(max(pages.count, 1))").font(.caption.monospacedDigit())
            if mode == .webtoon {
                Button { autoscrolling = true; showBars = false } label: { Image(systemName: "play.fill") }
                    .accessibilityLabel("Autoscroll")
            }
            Button { if let n = nextChapter { go(to: n) } } label: { Image(systemName: "forward.end.fill") }
                .disabled(nextChapter == nil).accessibilityLabel("Next chapter")
        }
        .padding(.horizontal).padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .environment(\.colorScheme, .dark)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private var settingsSheet: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Reading mode", selection: Binding(get: { mode }, set: setMode)) {
                        ForEach(ReadingMode.allCases) { Label($0.label, systemImage: $0.icon).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: { Text("Reading mode · this series") } footer: {
                    Text(manga?.readingMode == nil ? "Using the default (\(defaultModeLabel))." : "Saved for this series.")
                }
                if manga?.readingMode != nil {
                    Button("Use default for this series") {
                        manga?.readingMode = nil; try? context.save()
                        mode = ReadingMode.resolve(manga: manga, source: source, defaultSetting: defaultMode)
                    }
                }
                Section {
                    Picker("Source language", selection: Binding(
                        get: { manga?.sourceLanguage ?? "auto" },
                        set: { manga?.sourceLanguage = $0 == "auto" ? nil : $0; try? context.save() })) {
                        Text("Detect automatically").tag("auto")
                        Text("Korean").tag("ko")
                        Text("English").tag("en")
                        Text("Japanese").tag("ja")
                        Text("Chinese (Simplified)").tag("zh-Hans")
                        Text("Chinese (Traditional)").tag("zh-Hant")
                    }
                } header: { Text("Translation · this series") } footer: {
                    Text("Set this if a series is translated from the wrong language.")
                }
                Section {
                    NavigationLink {
                        GlossaryEditor(text: manga?.glossary ?? "") { new in
                            manga?.glossary = new.isEmpty ? nil : new
                            try? context.save()
                            TranslationStore.shared.glossary = Glossary(manga?.glossary)
                            TranslationStore.shared.reset()   // visible pages translate again with the new terms
                        }
                    } label: {
                        LabeledContent("Glossary", value: "\(Glossary(manga?.glossary)?.pairs.count ?? 0) terms")
                    }
                }
                Section {
                    LabeledContent("Autoscroll speed") {
                        Slider(value: $autoSpeed, in: 20...400, step: 10).frame(maxWidth: 200)
                    }
                } footer: {
                    Text("Vertical mode: start it with ▶ in the bottom bar; tap the page to pause.")
                }
                Section {
                    Toggle("Show page number", isOn: $showPageNumber)
                    LabeledContent("Side padding") {
                        Slider(value: $sidePadding, in: 0...0.25, step: 0.025).frame(maxWidth: 200)
                    }
                    Toggle("Skip read chapters", isOn: $skipRead)
                    Toggle("Skip duplicate chapters", isOn: $skipDuplicates)
                } footer: {
                    Text("Side padding: margins beside the vertical strip. Skipping applies to the next/previous buttons and continuous chapters.")
                }
                Section {
                    Toggle("Smart background", isOn: $smartBackground)
                } footer: {
                    Text("Colours the space around pages to match their edges instead of black.")
                }
                Section {
                    Toggle("Continuous chapters", isOn: $continuous)
                } footer: {
                    Text("Vertical mode: the next chapter loads below the last page, so you can keep scrolling.")
                }
                Section {
                    Toggle("Keep screen on", isOn: $keepScreenOn)
                        .onChange(of: keepScreenOn) { _, v in UIApplication.shared.isIdleTimerDisabled = v }
                }
            }
            .navigationTitle("Reader")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showSettings = false } } }
        }
        .presentationDetents([.medium])
    }

    private var defaultModeLabel: String { ReadingMode(rawValue: defaultMode)?.label ?? "Automatic" }

    /// Adds the time since `sessionStart` to the title's reading time (not in incognito; 4 h cap per stretch in case
    /// the phone was left open).
    private func addReadingTime() {
        guard let start = sessionStart else { return }
        sessionStart = nil
        guard !incognito, let m = manga else { return }
        m.readSeconds += min(Date().timeIntervalSince(start), 4 * 3600)
    }

    /// Key of the page at the top of the screen (smart background).
    private var currentPageKey: String? {
        guard smartBackground, let c = current else { return nil }
        let list = chain.first { $0.url == chapterURL }?.pages ?? pages
        guard c >= 0, c < list.count else { return nil }
        return PageImageLoader.pageKey(list[c], sourceId: source?.id)
    }

    private func setMode(_ m: ReadingMode) {
        let page = current
        mode = m
        manga?.readingMode = m.rawValue
        try? context.save()
        restoreTarget = page   // stay on the same page after switching layout
    }

    // MARK: Logic

    private func loadPages() async {
        loading = true; error = nil; pages = []; current = nil; chain = []
        defer { loading = false }
        guard let src = source else { error = SourceError.notInstalled(manga?.sourceId ?? "?"); return }
        do {
            pages = try await Self.pages(src, chapter: chapter, url: chapterURL, mangaKey: chapter?.manga?.key ?? manga?.key, context: context)
            chain = pages.isEmpty ? [] : [LoadedChapter(url: chapterURL, pages: pages)]
            chapter?.pageCount = pages.count
            if pages.isEmpty { error = SourceError.scraper("This chapter has no pages.") }
            // Record history on open (as Mihon does), not only after the first page change.
            if let ch = chapter, !incognito, !pages.isEmpty { ch.touch(); try? context.save() }
            #if DEBUG
            // Continuous-chapter check: start a few pages before the end so the scroll crosses into the next one.
            if DebugHooks.args.contains("-ManakoBenchNearEnd"), pages.count > 4 { restoreTarget = pages.count - 4; return }
            #endif
            if let ch = chapter, !ch.read, ch.lastPageRead > 0, ch.lastPageRead < pages.count {
                restoreTarget = ch.lastPageRead
            } else {
                restoreTarget = 0
            }
        } catch { self.error = error }
    }

    /// Downloaded chapters come from disk (works offline); others from the source.
    private static func pages(_ src: InstalledSource, chapter: Chapter?, url: String, mangaKey: String?, context: ModelContext) async throws -> [SPage] {
        if chapter?.downloadedAt != nil, let key = mangaKey, let local = DownloadStore.pages(mangaKey: key, chapterURL: url) { return local }
        return try await SourceRouter.pages(src, chapterURL: url, memo: chapter?.memo, context: context)
    }

    private func prefetch(after page: Int?) {
        guard let page, !pages.isEmpty else { return }
        let lo = min(page + 1, pages.count), hi = min(page + 7, pages.count)
        let screen = UIScreen.main.bounds.size
        var upcoming = Array(pages[lo..<hi])
        // Continuous strip: the next chapter's first pages are next in line too.
        if upcoming.count < 6, let i = chain.firstIndex(where: { $0.url == chapterURL }), i + 1 < chain.count {
            upcoming += chain[i + 1].pages.prefix(6 - upcoming.count)
        }
        guard !upcoming.isEmpty else { return }
        PageImageLoader.prefetch(upcoming[...], source: source,
                                 maxPixel: (mode.isPaged ? max(screen.width, screen.height) : screen.width) * UIScreen.main.scale)
        translateAhead(upcoming.prefix(3))
    }

    /// Translate the next pages before they're on screen, at the size their page view decodes them. They queue
    /// behind whatever is visible; pages translated before come from the disk cache.
    private func translateAhead(_ upcoming: ArraySlice<SPage>) {
        guard translating else { return }
        let screen = UIScreen.main.bounds.size, scale = UIScreen.main.scale
        let maxPixel = mode.isPaged ? max(screen.width, screen.height) * scale * 1.5 : screen.width * scale
        let (target, hint, source) = (target, sourceLang, source)
        for p in upcoming {
            let key = TranslationStore.pageKey(p, target: target, hint: hint)
            guard TranslationStore.shared.state(key) == nil else { continue }
            Task {
                guard let img = try? await PageImageLoader.load(p, source: source, maxPixel: maxPixel) else { return }
                TranslationStore.shared.request(key: key, image: img, target: target, hint: hint, ahead: true)
            }
        }
    }

    private func saveProgress(_ page: Int?) {
        guard let page, page < pages.count, let ch = chapter, !incognito else { return }
        if let p = pendingProgress, p.chapter !== ch { flushProgress() }
        pendingProgress = (ch, page)
        if page >= pages.count - 1 && !pages.isEmpty && !ch.read {
            flushProgress(); ReadMarking.markRead(ch); ch.touch(); try? context.save()
        } else if lastFlush < .now.addingTimeInterval(-30) {
            flushProgress()
        }
    }

    /// Writes `pendingProgress` to the chapter (autosave stores it).
    private func flushProgress() {
        lastFlush = .now
        guard let p = pendingProgress else { return }
        pendingProgress = nil
        if p.chapter.lastPageRead != p.page { p.chapter.lastPageRead = p.page }
        if (p.chapter.lastRead ?? .distantPast) < .now.addingTimeInterval(-30) { p.chapter.touch() }
    }

    private func markRead(url: String? = nil) {
        let target = url.flatMap { Self.find($0, in: manga) } ?? chapter
        guard let ch = target, !incognito else { return }
        ReadMarking.markRead(ch); ch.touch()
        try? context.save()
    }

    private func go(to ch: Chapter) { chapterURL = ch.url }

    /// The chapter after `url` in reading order.
    private func chapter(after url: String) -> Chapter? { neighbour(of: url, forward: true) }

    /// Webtoon, continuous: three pages before the end of the last loaded chapter, load the next one's page list
    /// and append it to the strip (its images load lazily as they scroll in).
    private func appendNextIfNeeded(_ page: Int?) {
        guard continuous, !mode.isPaged, !appending, let page, let last = chain.last, last.url == chapterURL,
              page >= pages.count - 3, let next = chapter(after: last.url), let src = source,
              // Merged titles: the strip continues only within one source; the chapter-end button switches sources.
              next.manga === chapter?.manga else { return }
        appending = true
        Task {
            defer { appending = false }
            guard let more = try? await Self.pages(src, chapter: next, url: next.url, mangaKey: next.manga?.key, context: context),
                  !more.isEmpty, chain.last?.url == last.url else { return }
            next.pageCount = more.count
            chain.append(LoadedChapter(url: next.url, pages: more))
        }
    }

    /// The strip scrolled into another loaded chapter: make it current without reloading.
    private func enterChapter(_ url: String, page: Int) {
        guard url != chapterURL, let loaded = chain.first(where: { $0.url == url }) else { return }
        seamlessSwitch = true
        chapterURL = url
        pages = loaded.pages
        current = page
        if let ch = chapter, !incognito { ch.touch() }
    }
}

/// Edits a series glossary: one `original = translation` per line.
private struct GlossaryEditor: View {
    @State var text: String
    let save: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section {
                TextEditor(text: $text)
                    .frame(minHeight: 220)
                    .font(.body.monospaced())
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            } footer: {
                Text("One per line: original = translation. Use it for names and terms, for example\n김독자 = كيم دوكجا\nSword Saint = قديس السيف\nYou can also fix a wrong translation: wrong Arabic = right Arabic.")
            }
        }
        .navigationTitle("Glossary")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save(text.trimmingCharacters(in: .whitespacesAndNewlines)); dismiss() }
            }
        }
    }
}

// MARK: - Webtoon

/// One chapter's pages in the continuous webtoon strip.
struct LoadedChapter: Equatable {
    let url: String
    let pages: [SPage]
}

private struct WebtoonReader<Divider: View, End: View>: View {
    let chain: [LoadedChapter]
    /// The chapter `current` and `restoreTarget` refer to.
    let currentURL: String
    let source: InstalledSource?
    let width: CGFloat
    var translate = false
    var target = "ar"
    var hint: String?
    @Binding var current: Int?
    @Binding var restoreTarget: Int?
    var autoscroll = false
    var autoSpeed = 80.0
    var onAutoEnd: () -> Void = {}
    let onTap: () -> Void
    /// The top page now belongs to another loaded chapter (url, page index in that chapter).
    let onEnterChapter: (String, Int) -> Void
    @ViewBuilder let divider: (_ finished: String, _ next: String) -> Divider
    @ViewBuilder let end: () -> End
    /// The page last reported as current, so a `current` change that came from scrolling isn't scrolled to again.
    @State private var reported: String?

    private static func id(_ url: String, _ i: Int) -> String { "\(url)#\(i)" }
    private static func parse(_ id: String) -> (String, Int)? {
        guard let h = id.lastIndex(of: "#"), let i = Int(id[id.index(after: h)...]) else { return nil }
        return (String(id[..<h]), i)
    }

    private struct Row: Identifiable {
        enum Kind { case page(SPage), divider(String, String) }
        let id: String
        let kind: Kind
    }

    private var rows: [Row] {
        var out: [Row] = []
        for (n, ch) in chain.enumerated() {
            for (i, p) in ch.pages.enumerated() { out.append(Row(id: Self.id(ch.url, i), kind: .page(p))) }
            if n + 1 < chain.count { out.append(Row(id: "divider|\(ch.url)", kind: .divider(ch.url, chain[n + 1].url))) }
        }
        return out
    }

    var body: some View {
        let rows = rows
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { row in
                        Group {
                            switch row.kind {
                            case .page(let p):
                                WebtoonPage(page: p, source: source, width: width, translate: translate, target: target, hint: hint)
                            case .divider(let finished, let next):
                                divider(finished, next)
                            }
                        }
                        .id(row.id)
                        // The row that spans the top edge of the screen is the current page. Only a change of this
                        // Bool calls back, so this costs one update per page crossed, not one per frame.
                        // (scrollPosition(id:) stopped updating in this strip, and visibility tracking kept rows
                        // the lazy stack had recycled marked as visible.)
                        .onGeometryChange(for: Bool.self) { g in
                            let f = g.frame(in: .scrollView)
                            return f.minY <= 1 && f.maxY > 1
                        } action: { atTop in
                            if atTop { reportTop(row.id) }
                        }
                    }
                    end()
                }
                .frame(maxWidth: .infinity)   // side padding: keep the strip centred
                .background { AutoScrollDriver(running: autoscroll, speed: autoSpeed, onEnd: onAutoEnd) }
                #if DEBUG
                .background { if DebugHooks.scrollBench { ScrollBenchProbe() } }
                #endif
            }
            .onTapGesture(perform: onTap)
            .onChange(of: current) { _, c in
                // Slider and paged→webtoon switches set `current`; scroll there unless it came from scrolling.
                guard let c else { return }
                let want = Self.id(currentURL, c)
                if want != reported { reported = want; proxy.scrollTo(want, anchor: .top) }
            }
            .onChange(of: restoreTarget, initial: true) { _, t in
                guard let t else { return }
                if t > 0 { proxy.scrollTo(Self.id(currentURL, t), anchor: .top) }
                restoreTarget = nil
            }
        }
    }

    /// The page at the top of the screen → `current`, or a chapter switch when it belongs to another loaded chapter.
    private func reportTop(_ id: String) {
        guard id != reported, let (url, i) = Self.parse(id) else { return }
        reported = id
        if url == currentURL { current = i } else { onEnterChapter(url, i) }
    }
}

/// One webtoon page at full width with its real aspect ratio once known.
private struct WebtoonPage: View {
    let page: SPage
    let source: InstalledSource?
    let width: CGFloat
    var translate = false
    var target = "ar"
    var hint: String?
    @State private var image: UIImage?
    private var key: String { TranslationStore.pageKey(page, target: target, hint: hint) }
    @State private var failed = false
    @Environment(\.displayScale) private var scale
    @Environment(\.readerMangaKey) private var mangaKey

    init(page: SPage, source: InstalledSource?, width: CGFloat, translate: Bool = false, target: String = "ar", hint: String? = nil) {
        self.page = page; self.source = source; self.width = width; self.translate = translate; self.target = target; self.hint = hint
        // Already decoded (scrolling back): show it on the first frame, no placeholder.
        let hit = PageImageLoader.cached(page, source: source, maxPixel: width * UIScreen.main.scale)
        _image = State(initialValue: hit)
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(image.size, contentMode: .fit)
                    .frame(width: width)
                    .pageActions(image, mangaKey: mangaKey)
                    .overlay(alignment: .topLeading) {
                        if translate, case .done(let a)? = TranslationStore.shared.state(key) {
                            TranslationOverlay(analysis: a, pageKey: key, displayWidth: width, target: target)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if translate, case .failed(let msg)? = TranslationStore.shared.state(key) {
                            Label(msg, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption2).lineLimit(2).padding(6)
                                .background(.black.opacity(0.6), in: .rect(cornerRadius: 8))
                                .foregroundStyle(.white).padding(8)
                        }
                    }
            } else {
                // A page seen before keeps its real height while it reloads, so the strip doesn't jump.
                PagePlaceholder(failed: failed) { Task { await load() } }
                    .frame(width: width, height: width * (PageAspectCache.aspect(page) ?? 1.4))
                    #if DEBUG
                    .onAppear { DebugHooks.placeholdersShown += 1 }
                    #endif
            }
        }
        .task { if image == nil { await load() } }
        .onChange(of: translate, initial: true) { _, on in requestTranslation(on) }
        .onChange(of: image) { _, _ in requestTranslation(translate) }
    }

    private func requestTranslation(_ on: Bool) {
        guard on, let image else { return }
        TranslationStore.shared.request(key: key, image: image, target: target, hint: hint)
    }

    private func load() async {
        failed = false
        do {
            let img = try await PageImageLoader.load(page, source: source, maxPixel: width * scale)
            if img.size.width > 0 { PageAspectCache.set(page, img.size.height / img.size.width) }
            if img !== image { image = img }
        }
        catch is CancellationError {}
        catch { failed = true }
    }
}

// MARK: - Paged

private struct PagedReader<End: View>: View {
    let pages: [SPage]
    let source: InstalledSource?
    let rtl: Bool
    let size: CGSize
    var translate = false
    var target = "ar"
    var hint: String?
    @Binding var current: Int?
    @Binding var restoreTarget: Int?
    let onTapZone: (CGFloat) -> Void
    @ViewBuilder let end: () -> End

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(Array(pages.enumerated()), id: \.offset) { i, p in
                    PagedPage(page: p, source: source, size: size, translate: translate, target: target, hint: hint, onTap: onTapZone)
                        .frame(width: size.width, height: size.height)
                        .id(i)
                }
                // Chapter-end "page" (index == pages.count).
                end()
                    .frame(width: size.width, height: size.height)
                    .contentShape(.rect)
                    .onTapGesture { onTapZone(0.5) }
                    .id(pages.count)
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollIndicators(.hidden)
        .scrollPosition(id: $current)
        // HStack mirrors in RTL, so page 1 sits on the right and you swipe right to go forward.
        .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
        .onChange(of: restoreTarget, initial: true) { _, t in
            guard let t else { return }
            current = t
            restoreTarget = nil
        }
    }
}

private struct PagedPage: View {
    let page: SPage
    let source: InstalledSource?
    let size: CGSize
    var translate = false
    var target = "ar"
    var hint: String?
    let onTap: (CGFloat) -> Void
    @State private var image: UIImage?
    private var key: String { TranslationStore.pageKey(page, target: target, hint: hint) }
    /// Translated page when available, else the original.
    private var shown: UIImage? {
        guard let image else { return nil }
        return translate ? (translated ?? image) : image
    }
    @State private var translated: UIImage?
    @State private var failed = false
    @Environment(\.displayScale) private var scale
    @Environment(\.readerMangaKey) private var mangaKey
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        Group {
            if let image = shown {
                // Zoom view is UIKit; keep its own coordinates left-to-right regardless of reading direction.
                ZoomableImage(image: image, onSingleTap: onTap)
                    .environment(\.layoutDirection, .leftToRight)
                    .pageActions(image, mangaKey: mangaKey)
                    .overlay(alignment: .top) {
                        if translate, case .working? = TranslationStore.shared.state(key) {
                            ProgressView().tint(.white).padding(8).background(.black.opacity(0.4), in: .capsule).padding(.top, 70)
                        }
                    }
            } else {
                PagePlaceholder(failed: failed) { Task { await load() } }
                    .contentShape(.rect)
                    .onTapGesture { onTap(0.5) }
            }
        }
        .task { await load() }
        // Re-render whenever this page's translation state changes (progressive bubbles), off the main thread.
        .task(id: "\(translate)|\(image != nil)|\(TranslationStore.shared.version(key))") {
            guard translate, let image else { translated = nil; return }
            if let r = await TranslationStore.shared.rendered(key: key, base: image), !Task.isCancelled { translated = r }
        }
        .onChange(of: translate, initial: true) { _, on in requestTranslation(on) }
        .onChange(of: image) { _, _ in requestTranslation(translate) }
    }

    private func requestTranslation(_ on: Bool) {
        guard on, let image else { return }
        TranslationStore.shared.request(key: key, image: image, target: target, hint: hint)
    }

    private func load() async {
        failed = false
        // Decode at screen size ×1.5 so zooming stays sharp without holding full-resolution bitmaps.
        do { image = try await PageImageLoader.load(page, source: source, maxPixel: max(size.width, size.height) * scale * 1.5) }
        catch is CancellationError {}
        catch { failed = true }
    }
}

private struct PagePlaceholder: View {
    let failed: Bool
    let retry: () -> Void
    var body: some View {
        ZStack {
            Color.clear
            if failed {
                Button("Retry", action: retry).buttonStyle(.bordered).tint(.white)
            } else {
                ProgressView().tint(.white)
            }
        }
    }
}

/// Height ÷ width of webtoon pages already loaded this session.
@MainActor
private enum PageAspectCache {
    private static var aspects: [SPage: CGFloat] = [:]
    static func aspect(_ page: SPage) -> CGFloat? { aspects[page] }
    static func set(_ page: SPage, _ aspect: CGFloat) {
        if aspects.count > 2000 { aspects.removeAll(keepingCapacity: true) }
        aspects[page] = aspect
    }
}

/// The reader's backdrop: black, or the current page's edge colour (smart background).
private struct SmartReaderBackground: View {
    enum Edge { case frame, bottom }
    let key: String?
    let edge: Edge
    var body: some View {
        let e = key.flatMap { PageEdgeColors.shared.edges($0) }
        let c = e.map { edge == .frame ? $0.frame : $0.bottom } ?? .black
        Rectangle().fill(c).animation(.easeInOut(duration: 0.35), value: e)
    }
}
