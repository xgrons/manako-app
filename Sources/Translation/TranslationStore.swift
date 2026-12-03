import SwiftUI
import UIKit

/// Per-page translation state for the reader: analyses one page at a time (detector + OCR are heavy),
/// caches results for the session, and surfaces model downloads the user must approve.
@MainActor
@Observable
final class TranslationStore {
    static let shared = TranslationStore()

    enum PageState {
        case working
        case done(PageAnalysis)
        case failed(String)
    }

    /// Per-page observable slot: a page view only re-renders when *its* state changes (a single dictionary made
    /// every visible page — and its typeset overlay — redraw on each progressive update of any page).
    @Observable final class Slot {
        var state: PageState? { didSet { version &+= 1 } }
        /// Bumped on every state change, so views can key off-main work (page rendering) on it.
        private(set) var version = 0
    }
    @ObservationIgnored private var slots: [String: Slot] = [:]
    private func slot(_ key: String) -> Slot {
        if let s = slots[key] { return s }
        let s = Slot(); slots[key] = s; return s
    }

    /// A language pair Apple Translation needs to download; the reader shows the system sheet for it.
    var pendingDownload: (source: String, target: String)?
    /// Pages being analysed or translated (reader progress indicator).
    private(set) var activeCount = 0
    private(set) var lastTimings: [String: Int] = [:]

    // Two-stage pipeline: the next page is analysed (detector + OCR + erase, background) while the current one
    // is translating, so translation never waits for analysis.
    @ObservationIgnored private var analyzeQueue: [(key: String, image: CGImage, target: String, hint: String?)] = []
    @ObservationIgnored private var translateQueue: [(key: String, analysis: PageAnalysis, target: String)] = []
    @ObservationIgnored private var analyzing = false
    @ObservationIgnored private var translating = false
    private func refreshActive() {
        let n = analyzeQueue.count + translateQueue.count + (analyzing ? 1 : 0) + (translating ? 1 : 0)
        if n != activeCount { activeCount = n }
    }

    func state(_ key: String) -> PageState? { slot(key).state }

    @ObservationIgnored private var renderCache: [String: UIImage] = [:]

    /// The page with translations drawn in (paged reader). Cached per key; nil until the page is done.
    /// Drawn off the main thread: compositing a full page bitmap on every progressive update stalled page turns.
    func rendered(key: String, base: UIImage) async -> UIImage? {
        let sl = slot(key)
        guard case .done(let a)? = sl.state else { return nil }
        if let r = renderCache[key] { return r }
        let version = sl.version
        let r = await Task.detached(priority: .userInitiated) { TranslationRenderer.render(base, analysis: a) }.value
        if sl.version == version {
            if renderCache.count > 12 { renderCache.removeAll() }   // a few pages around the current one
            renderCache[key] = r
        }
        return r
    }

    func version(_ key: String) -> Int { slot(key).version }

    nonisolated static func stripCJK(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.filter { u in
            !((0x3040...0x30FF).contains(u.value) || (0x3400...0x4DBF).contains(u.value) || (0x4E00...0x9FFF).contains(u.value) ||
              (0xAC00...0xD7AF).contains(u.value) || (0x1100...0x11FF).contains(u.value) || (0x3130...0x318F).contains(u.value))
        }))
    }

    /// Forget this session's results (after a glossary edit), so visible pages translate again.
    func reset() {
        analyzeQueue.removeAll(); translateQueue.removeAll(); aheadKeys.removeAll()
        for s in slots.values { s.state = nil }
        renderCache.removeAll()
        TypesetCache.clear()
        refreshActive()
    }

    /// The key a reader page is translated under.
    nonisolated static func pageKey(_ page: SPage, target: String, hint: String?) -> String {
        "\(target)|\(hint ?? "auto")|\(page.pageURL ?? "")|\(page.url)|\(page.index ?? -1)"
    }

    /// The open series' glossary (set by the reader). Applied around translation and part of the cache key.
    @ObservationIgnored var glossary: Glossary?
    /// The glossary each page was requested with.
    @ObservationIgnored private var glossaries: [String: Glossary] = [:]
    /// Pages whose Arabic is rewritten by Apple's on-device model (experimental setting, decided at request).
    @ObservationIgnored private var polished: Set<String> = []
    /// Pages requested while DeepL was the translation service (part of their cache key).
    @ObservationIgnored private var deeplKeys: Set<String> = []
    /// Pages queued ahead of the reader that haven't been reached yet (dropped when the queue gets long).
    @ObservationIgnored private var aheadKeys: Set<String> = []

    /// Ask for a page's translation. No-op if done or already queued. Pages on screen jump the queue;
    /// `ahead` pages (translate-ahead) wait behind them. A page translated before comes from disk.
    func request(key: String, image: UIImage, target: String, hint: String? = nil, ahead: Bool = false) {
        let sl = slot(key)
        if let s = sl.state {
            if case .failed = s {} else {
                // Already queued ahead and now on screen: move it to the front.
                if !ahead, aheadKeys.remove(key) != nil, let i = analyzeQueue.firstIndex(where: { $0.key == key }) {
                    analyzeQueue.insert(analyzeQueue.remove(at: i), at: 0)
                }
                return
            }
        }
        guard let cg = image.cgImage else { return }
        sl.state = .working
        let g = glossary
        glossaries[key] = g
        let polish = target.hasPrefix("ar") && UserDefaults.standard.bool(forKey: SettingsKeys.arabicPolish) && ArabicRewriter.isReady
        if polish { polished.insert(key) } else { polished.remove(key) }
        if TranslationService.usesDeepL { deeplKeys.insert(key) } else { deeplKeys.remove(key) }
        let salt = (g?.salt ?? "") + (polish ? "|polish" : "") + (TranslationService.usesDeepL ? "|deepl" : "")
        refreshActive()
        Task { @MainActor in
            if let cached = await Task.detached(priority: .userInitiated, operation: { TranslationDiskCache.load(key, salt: salt) }).value {
                sl.state = .done(cached)
                return
            }
            if ahead {
                aheadKeys.insert(key)
                analyzeQueue.append((key, cg, target, hint))
                // Keep at most 4 pages waiting ahead; the oldest ones are probably scrolled past.
                while aheadKeys.count > 4, let i = analyzeQueue.firstIndex(where: { aheadKeys.contains($0.key) }) {
                    let dropped = analyzeQueue.remove(at: i)
                    aheadKeys.remove(dropped.key)
                    slot(dropped.key).state = nil
                }
            } else {
                analyzeQueue.insert((key, cg, target, hint), at: 0)
            }
            refreshActive()
            pumpAnalyze()
        }
    }

    /// Re-run translation for items that failed because a model was missing.
    func retryAfterDownload() {
        for s in slots.values { if case .failed? = s.state { s.state = nil } }
        pendingDownload = nil
    }

    /// Translate one skipped (SFX) item on demand (tap-to-translate, plan §2.6).
    func translateSkipped(key: String, id: Int, target: String) async {
        let sl = slot(key)
        guard case .done(var a)? = sl.state, let i = a.items.firstIndex(where: { $0.id == id }) else { return }
        var item = a.items[i]; item.skipped = false
        if let t = try? await TranslationCoordinator.shared.translate([item], target: target, includeSkipped: true)[id] {
            a.items[i].translation = t; a.items[i].skipped = false
            renderCache[key] = nil
            sl.state = .done(a)
        }
    }

    @ObservationIgnored private var unloadTask: Task<Void, Never>?

    private func pumpAnalyze() {
        guard !analyzing else { return }
        guard !analyzeQueue.isEmpty else {
            // Nothing left to analyse: free the inpainting and manga OCR models once reading has moved on.
            unloadTask?.cancel()
            unloadTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(30))
                if !Task.isCancelled, !analyzing, analyzeQueue.isEmpty { TextInpainter.shared.unload(); MangaOCR.shared.unload(); KoreanLineReader.shared.unload() }
            }
            return
        }
        unloadTask?.cancel()
        analyzing = true
        let job = analyzeQueue.removeFirst()
        aheadKeys.remove(job.key)
        Task { @MainActor in
            defer { analyzing = false; refreshActive(); pumpAnalyze() }
            do {
                let image = job.image, hint = job.hint
                let analysis = try await Task.detached(priority: .userInitiated) { try await PageAnalyzer.analyze(image, languageHint: hint) }.value
                slot(job.key).state = .done(analysis)
                translateQueue.append((job.key, analysis, job.target))
                pumpTranslate()
            } catch {
                slot(job.key).state = .failed(error.localizedDescription)
            }
        }
    }

    private func pumpTranslate() {
        guard !translating, !translateQueue.isEmpty else { return }
        translating = true
        let job = translateQueue.removeFirst()
        refreshActive()
        Task { @MainActor in
            defer { translating = false; refreshActive(); pumpTranslate() }
            let sl = slot(job.key)
            var analysis = job.analysis
            let t = Date()
            let g = glossaries[job.key]
            @MainActor func apply(_ tr: [Int: String]) {
                for i in analysis.items.indices {
                    guard var s = tr[analysis.items[i].id] else { continue }
                    // Apple Translation sometimes leaves a source character inside the Arabic («ان勃أ»).
                    if job.target.hasPrefix("ar") { s = Self.stripCJK(s) }
                    analysis.items[i].translation = g?.post(s) ?? s
                }
                renderCache[job.key] = nil
                sl.state = .done(analysis)
            }
            do {
                // Streamed: bubbles appear as their translations arrive (throttled), in one request per page.
                var input = analysis.items
                if let g { for i in input.indices { input[i].source = g.pre(input[i].source) } }
                let tr = try await TranslationCoordinator.shared.translate(input, target: job.target, onPartial: { apply($0) })
                apply(tr)
                if polished.contains(job.key) {
                    // The draft is already on screen; replace it when the rewrite comes back (failures keep it).
                    let lines = analysis.items.compactMap { it -> ArabicRewriter.Input? in
                        guard !it.skipped, let d = it.translation else { return nil }
                        return ArabicRewriter.Input(id: it.id, original: it.source, draft: d)
                    }
                    let tp = Date()
                    if let better = try? await ArabicRewriter.rewrite(lines, glossary: g), !better.isEmpty {
                        #if DEBUG
                        for l in lines { DebugHooks.log("POLISH \(l.draft) → \(better[l.id] ?? "(kept)")") }
                        #endif
                        apply(better)
                    }
                    analysis.timings["polish"] = Int(Date().timeIntervalSince(tp) * 1000)
                }
                analysis.timings["translate"] = Int(Date().timeIntervalSince(t) * 1000)
                // One font size per page, measured off the main thread once every bubble has its translation.
                let done = analysis
                analysis = await Task.detached(priority: .userInitiated) { Typesetter.fitPage(done) }.value
                renderCache[job.key] = nil
                lastTimings = analysis.timings
                sl.state = .done(analysis)
                let salt = (glossaries[job.key]?.salt ?? "") + (polished.contains(job.key) ? "|polish" : "") + (deeplKeys.contains(job.key) ? "|deepl" : "")
                let (key, final) = (job.key, analysis)
                Task.detached(priority: .utility) { TranslationDiskCache.save(final, key: key, salt: salt) }
            } catch let e as TranslationCoordinator.TranslateError {
                if case .needsDownload(let s, let t) = e { pendingDownload = (s, t) }
                sl.state = .failed(e.localizedDescription)
            } catch {
                sl.state = .failed(error.localizedDescription)
            }
        }
    }
}

/// Typeset text images, keyed by page/item/text/size: SwiftUI re-evaluates overlays often (scrolling, progressive
/// updates) and fitting + kashida + rasterising on every pass made scrolling hitch.
@MainActor
enum TypesetCache {
    private static var images: [String: UIImage] = [:]
    static func peek(_ key: String) -> UIImage? { images[key] }
    static func clear() { images.removeAll() }
    static func store(_ key: String, _ image: UIImage) {
        if images.count > 400 { images.removeAll(keepingCapacity: true) }
        images[key] = image
    }
}

/// One bubble's typeset text. Fitting (a binary search over font sizes), kashida and rasterising cost several
/// milliseconds per bubble, more than a 120 Hz frame for a page of them, so they run off the main thread; the
/// erased bubble shows for a frame or two before its text.
private struct TypesetText: View {
    let cacheKey: String
    let text: String
    let size: CGSize
    let round: Bool
    let role: Typesetter.Role
    let background: [Double]
    let onArt: Bool
    let maxSize: CGFloat
    @Environment(\.displayScale) private var scale
    @State private var made: (key: String, image: UIImage)?

    var body: some View {
        ZStack {
            if let img = TypesetCache.peek(cacheKey) ?? (made?.key == cacheKey ? made?.image : nil) {
                Image(uiImage: img)
            }
        }
        .frame(width: size.width, height: size.height)
        .task(id: cacheKey) {
            guard TypesetCache.peek(cacheKey) == nil else { return }
            let (key, text, size, round, role, background, onArt, maxSize, scale) = (cacheKey, text, size, round, role, background, onArt, maxSize, scale)
            let img = await Task.detached(priority: .userInitiated) {
                Typesetter.image(text, size: size, round: round, role: role, background: background, onArt: onArt, maxSize: maxSize, scale: scale)
            }.value
            TypesetCache.store(key, img)
            made = (key, img)
        }
    }
}

/// Draws translations over a page image laid out at `displayWidth`.
struct TranslationOverlay: View {
    let analysis: PageAnalysis
    let pageKey: String
    let displayWidth: CGFloat
    let target: String
    @State private var showOriginal: Set<Int> = []

    var body: some View {
        let s = displayWidth / max(analysis.imageSize.width, 1)
        ZStack(alignment: .topLeading) {
            // Patches and plates of every bubble first, then the texts (see TranslationRenderer).
            ForEach(analysis.items) { item in
                if item.translation != nil, !showOriginal.contains(item.id) { background(item, scale: s) }
            }
            ForEach(analysis.items) { item in
                if let text = item.translation, !showOriginal.contains(item.id) {
                    if let patch = analysis.patches[item.id] {
                        erased(item, patch: patch, text: text, scale: s)
                    } else {
                        plate(item, text: text, scale: s)
                    }
                } else if item.translation != nil {
                    // Original showing: tap the same spot to bring the translation back.
                    Color.clear
                        .frame(width: item.plate.width * s, height: item.plate.height * s)
                        .contentShape(.rect)
                        .onTapGesture { showOriginal.remove(item.id) }
                        .offset(x: item.plate.minX * s, y: item.plate.minY * s)
                } else if item.skipped && item.skipReason == .sfx {
                    sfxBadge(item, scale: s)
                }
            }
        }
        .frame(width: displayWidth, height: analysis.imageSize.height * s, alignment: .topLeading)
    }

    /// Translated bubble: erased patch (tiers 1–2), plate (busy bubble) or nothing (text on art, stroked),
    /// then the typeset text. Tap shows the original.
    private func plate(_ item: PageTextItem, text: String, scale s: CGFloat) -> some View {
        typeset(item, patch: nil, text: text, scale: s)
    }

    private func erased(_ item: PageTextItem, patch: ErasePatch, text: String, scale s: CGFloat) -> some View {
        typeset(item, patch: patch, text: text, scale: s)
    }

    private func typeset(_ item: PageTextItem, patch: ErasePatch?, text: String, scale s: CGFloat) -> some View {
        let r = item.plate, w = max(1, r.width * s), h = max(1, r.height * s)
        let onArt = patch?.onArt ?? false
        let role = Typesetter.role(for: item, erased: patch != nil)
        let bg = Color(red: item.background[0], green: item.background[1], blue: item.background[2])
        _ = bg
        return ZStack(alignment: .topLeading) {
            let region = Typesetter.region(for: item, erased: patch != nil)
            let rr = region.rect, rw = max(1, rr.width * s), rh = max(1, rr.height * s)
            let maxSize = analysis.fontSizes[item.id].map { $0 * s } ?? displayWidth * 0.045
            TypesetText(cacheKey: "\(pageKey)|\(item.id)|\(Int(rw))x\(Int(rh))|\(region.round)|\(onArt)|\(Int(maxSize * 10))|\(text)", text: text,
                        size: CGSize(width: rw, height: rh), round: region.round,
                        role: role, background: item.background, onArt: onArt, maxSize: maxSize)
                .offset(x: rr.minX * s, y: rr.minY * s)
        }
        .contentShape(Rectangle().offset(x: r.minX * s, y: r.minY * s).size(width: w, height: h))
        .onTapGesture { showOriginal.insert(item.id) }
        .accessibilityElement()
        .accessibilityLabel(text)
        .accessibilityHint("Tap to show the original")
    }

    /// The erased patch, or a plate in the sampled colour when the bubble couldn't be erased.
    @ViewBuilder private func background(_ item: PageTextItem, scale s: CGFloat) -> some View {
        let r = item.plate, w = max(1, r.width * s), h = max(1, r.height * s)
        if let patch = analysis.patches[item.id] {
            Image(decorative: patch.image, scale: 1).resizable()
                .frame(width: patch.rect.width * s, height: patch.rect.height * s)
                .offset(x: patch.rect.minX * s, y: patch.rect.minY * s)
            if item.layoutPlate, let l = item.layout { enlargedPlate(item, l, scale: s) }
        } else if item.layoutPlate, let l = item.layout {
            enlargedPlate(item, l, scale: s)
        } else {
            RoundedRectangle(cornerRadius: min(w, h) * 0.18)
                .fill(Color(red: item.background[0], green: item.background[1], blue: item.background[2]))
                .frame(width: w, height: h).offset(x: r.minX * s, y: r.minY * s)
        }
    }

    /// The plate behind a box enlarged to fit a long translation.
    private func enlargedPlate(_ item: PageTextItem, _ l: CGRect, scale s: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: min(l.width, l.height) * s * 0.08)
            .fill(Color(red: item.background[0], green: item.background[1], blue: item.background[2]))
            .frame(width: l.width * s, height: l.height * s)
            .offset(x: l.minX * s, y: l.minY * s)
    }

    /// Skipped text_free (likely SFX): small badge; tap translates it on demand.
    private func sfxBadge(_ item: PageTextItem, scale s: CGFloat) -> some View {
        Image(systemName: "character.bubble")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white)
            .padding(4)
            .background(.black.opacity(0.45), in: .circle)
            .offset(x: item.rect.maxX * s - 12, y: item.rect.minY * s - 6)
            .onTapGesture { Task { await TranslationStore.shared.translateSkipped(key: pageKey, id: item.id, target: target) } }
            .accessibilityLabel("Translate sound effect")
    }
}
