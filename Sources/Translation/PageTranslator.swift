import CoreGraphics
import Foundation
import NaturalLanguage
import Vision

/// One piece of text found on a page.
nonisolated struct PageTextItem: Identifiable, Sendable, Hashable {
    let id: Int
    /// Text region in page-image pixels (top-left origin).
    var rect: CGRect
    /// Where to draw the translation: the enclosing bubble's interior when one was detected, else the text region.
    var plate: CGRect
    var kind: BubbleDetector.Label
    var source: String
    var sourceLanguage: String?      // BCP-47 language code, e.g. "ko", "en", "ja", "zh-Hans"
    var translation: String?
    /// Skipped by policy (likely SFX, or scanlator credits). SFX stay tappable to translate on demand.
    var skipped: Bool
    var skipReason: SkipReason? = nil
    /// Median background colour around the text (0…1 RGB), for the plate.
    var background: [Double]
    /// The enclosing speech bubble (page pixels) when one was detected: the translation is laid out inside it.
    var bubble: CGRect? = nil
    /// That bubble is round (oval, cloud) rather than a box, so lines must narrow towards its top and bottom.
    var bubbleRound = false
    /// Layout area trimmed so it doesn't overlap another item's (joined two-lobe bubbles); nil = the usual region.
    var layout: CGRect? = nil
    /// `layout` is an enlarged box (text too long for the original): draw a plate in `background` behind it.
    var layoutPlate = false
    /// Lowest Vision confidence among the box's lines (0…1); nil when another reader produced the text.
    var ocrConfidence: Float? = nil
}

nonisolated enum SkipReason: String, Sendable, Hashable { case sfx, credit }

/// Erased bubble region (plan §2.5 tiers 1–2): drawn over the page, then the translation on top, no plate.
nonisolated struct ErasePatch: @unchecked Sendable {
    var rect: CGRect
    var image: CGImage
    var tier: TextEraser.Tier
    /// The patch is redrawn art rather than a clean bubble: typeset the text with an outline.
    var onArt = false
}

nonisolated struct PageAnalysis: Sendable {
    var items: [PageTextItem]
    /// item id → erased patch; items without one (tier 3) get a plate.
    var patches: [Int: ErasePatch] = [:]
    /// Erase diagnostics: tier counts, mean residual ink.
    var eraseStats: [String: Double] = [:]
    var imageSize: CGSize
    var timings: [String: Int]
    /// Font size per item (page pixels) from `Typesetter.pageFontSizes`, once the page is translated.
    var fontSizes: [Int: CGFloat] = [:]
}

/// Detect → OCR → language ID for one page (plan §2.1 stages ⓪–③, v1). Translation is done by
/// TranslationCoordinator so sessions can be batched per language across pages.
/// `nonisolated`: the project defaults to MainActor isolation, which silently pulled the whole pipeline
/// (detector, OCR hand-off, erasing) onto the main thread even when called from a detached task; that stalled
/// scrolling for up to a second per page.
nonisolated enum PageAnalyzer {
    /// `languageHint`: per-series source language override (nil = detect per box).
    /// Does `text` contain letters of `lang`'s script? Latin-script languages just need any letter.
    static func inScript(_ text: String, of lang: String) -> Bool {
        let scalars = text.unicodeScalars
        func any(_ ranges: [ClosedRange<UInt32>]) -> Bool { scalars.contains { s in ranges.contains { $0.contains(s.value) } } }
        let han: [ClosedRange<UInt32>] = [0x4E00...0x9FFF, 0x3400...0x4DBF]
        switch String(lang.prefix(2)) {
        case "ko": return any([0xAC00...0xD7AF, 0x1100...0x11FF, 0x3130...0x318F])
        case "ja": return any([0x3040...0x30FF] + han)
        case "zh": return any(han)
        case "ar": return any([0x0600...0x06FF])
        default: return scalars.contains { $0.properties.isAlphabetic && $0.value < 0x0250 }
        }
    }

    @concurrent static func analyze(_ image: CGImage, languageHint: String? = nil) async throws -> PageAnalysis {
        var timings: [String: Int] = [:]
        var t = Date()
        let tiler = StripTiler()
        let tiles = image.height > Int(Double(image.width) * 3.2) ? tiler.tiles(for: image)
            : [StripTiler.Tile(y0: 0, y1: image.height, top: .start, bottom: .end)]
        timings["tile"] = ms(t)

        // ① detection per tile, merged in page coordinates
        t = Date()
        var boxes: [StripBox] = []
        var tileImages: [(StripTiler.Tile, CGImage)] = []
        for (i, tile) in tiles.enumerated() {
            guard let crop = image.cropping(to: CGRect(x: 0, y: tile.y0, width: image.width, height: tile.height)) else { continue }
            tileImages.append((tile, crop))
            let dets = try BubbleDetector.shared.detect(crop)
            boxes += StripMerge.toStrip(dets.map { ($0.rect, $0.score, $0.label.rawValue) }, tile: tile, tileIndex: i)
        }
        boxes = StripMerge.stitchAcrossGutters(StripMerge.dedupe(boxes), tiles: tiles)
        timings["detect"] = ms(t)

        let bubbles = boxes.filter { $0.label == BubbleDetector.Label.bubble.rawValue }
        let texts = StripMerge.readingOrder(boxes.filter { $0.label != BubbleDetector.Label.bubble.rawValue })

        // ② OCR once per tile, then assign recognised lines to text boxes by centre containment
        t = Date()
        var lines: [(CGRect, String, Float)] = []
        for (tile, crop) in tileImages {
            lines += try await recognize(crop).map { ($0.0.offsetBy(dx: 0, dy: CGFloat(tile.y0)), $0.1, $0.2) }
        }
        timings["ocr"] = ms(t)
        lines = dedupeLines(lines)

        var items: [PageTextItem] = []
        var used = Set<Int>()
        let japaneseSeries = languageHint.map { $0.hasPrefix("ja") } ?? false
        var mangaOCRms = 0, koreanOCRms = 0, reread = 0
        var bubbleOf: [Int: CGRect] = [:]   // item id → the detected bubble it sits in
        for (n, var box) in texts.enumerated() {
            let label0 = BubbleDetector.Label(rawValue: box.label) ?? .textFree
            // The bubble (or narration box) the text sits in. Its other lines belong to this text too: the
            // detector sometimes marks only part of a box's text, and the rest stayed in Korean under the Arabic.
            let inBubble = label0 == .textBubble ? bubbles
                .filter { StripMerge.overlapOverSmaller($0.rect, box.rect) > 0.8 && $0.rect.width * $0.rect.height < box.rect.width * box.rect.height * 6 }
                .min { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }?.rect : nil
            let r = box.rect.insetBy(dx: -6, dy: -6)
            let interior = inBubble?.insetBy(dx: (inBubble?.width ?? 0) * 0.06, dy: (inBubble?.height ?? 0) * 0.06)
            var mine: [(CGRect, String, Float)] = []
            for (i, l) in lines.enumerated() where !used.contains(i) {
                let c = CGPoint(x: l.0.midX, y: l.0.midY)
                if r.contains(c) || (interior?.contains(c) ?? false) { mine.append(l); used.insert(i) }
            }
            if !mine.isEmpty { box.rect = mine.reduce(box.rect) { $0.union($1.0) } }
            var confidence = mine.map(\.2).min()
            // Korean: lines Vision isn't sure of are re-read by the Korean model. Same letters (only the spacing
            // differs) keep Vision's version, whose spacing is better.
            if !japaneseSeries, mine.contains(where: { $0.2 < 1 && Self.inScript($0.1, of: "ko") }) {
                let t0 = Date()
                for k in mine.indices where mine[k].2 < 1 && Self.inScript(mine[k].1, of: "ko") {
                    guard let r = KoreanLineReader.shared.read(image, line: mine[k].0, against: mine[k].1) else { continue }
                    guard r.text.filter({ $0.isLetter || $0.isNumber }) != mine[k].1.filter({ $0.isLetter || $0.isNumber }) else { continue }
                    // Replace only when the model finds its own reading clearly more likely than Vision's. Vision's
                    // text with letters the model doesn't know (ㅄ, emoji) can't be scored: keep it.
                    guard let vision = r.otherScore else { continue }
                    // Accept a correction of a few letters (하께→함께, 셔들→셔틀) that the model finds clearly more
                    // likely, or any reading when Vision's is junk (stylised lettering: «K를 디볶» → «닥치고 들어»).
                    // When the model rewrites most of a line it was itself wrong («야, 찐따» → «얇찍딴»).
                    let gap = r.score - vision
                    let a = Array(mine[k].1.filter { $0.isLetter || $0.isNumber }), b = Array(r.text.filter { $0.isLetter || $0.isNumber })
                    let changed = Double(Self.editDistance(a, b)) / Double(max(a.count, b.count, 1))
                    let longEnough = min(a.count, b.count) >= 3
                    guard (gap > Self.koreanMargin && changed <= 0.4) || (gap > 20 && changed <= 0.6 && longEnough) || gap > 60 else { continue }
                    mine[k].1 = r.text; reread += 1
                }
                koreanOCRms += ms(t0)
            }
            var text = mine.isEmpty ? "" : joinLines(mine)
            // Japanese: re-read the box with the manga recogniser. Vision garbles vertical lines next to furigana
            // and skips some boxes entirely; Latin-only text (English notes, credits) stays with Vision.
            if Self.wantsMangaOCR(visionText: text, japaneseSeries: japaneseSeries) {
                let t0 = Date()
                if let read = MangaOCR.shared.recognize(image, box: box.rect) { text = read; confidence = nil }
                mangaOCRms += ms(t0)
            }
            // Nothing to translate in "!!" or "...": leave the original lettering alone instead of erasing it.
            guard text.contains(where: \.isLetter) else { continue }
            let label = BubbleDetector.Label(rawValue: box.label) ?? .textFree
            let bubbleRect = bubbles
                .filter { StripMerge.overlapOverSmaller($0.rect, box.rect) > 0.8 && $0.rect.width * $0.rect.height < box.rect.width * box.rect.height * 6 }
                .min { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }?.rect
            if let bubbleRect, label == .textBubble { bubbleOf[n] = bubbleRect }
            let enclosing = bubbleRect.map { $0.union(box.rect).intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height)) }
            let plate = enclosing.map { innerRect(of: $0, around: box.rect) } ?? box.rect.insetBy(dx: -4, dy: -4)
            // Arabic needs width: widen tall, narrow text areas (vertical CJK boxes) around their centre.
            var area = plate.integral
            if area.width < area.height * 0.55 {
                let target = min(area.height * 0.55, CGFloat(image.width) * 0.9)
                area = CGRect(x: area.midX - target / 2, y: area.minY, width: target, height: area.height)
                    .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            let reason: SkipReason? = isLikelyCredit(text) ? .credit : (label == .textFree && isLikelySFX(text) ? .sfx : nil)
            let detected = detectLanguage(text)
            let background = sampleBackground(image, around: box.rect)
            items.append(PageTextItem(
                id: n, rect: box.rect, plate: area, kind: label, source: text,
                // The hint (series override, else the extension's language) wins — no per-box guessing, no extra
                // model loads for misdetected boxes — unless the text isn't in that script at all
                // (English "OK" in a Korean webtoon, Arabic scanlator notes).
                sourceLanguage: languageHint.flatMap { Self.inScript(text, of: $0) && detected != "ar" ? $0 : nil } ?? detected,
                translation: nil,
                skipped: reason != nil, skipReason: reason,
                background: background,
                bubble: enclosing,
                bubbleRound: enclosing.map { isRound($0, image: image, background: background) } ?? false,
                ocrConfidence: confidence))
        }
        items = Self.mergeSharedBubbles(items, bubbleOf: bubbleOf)
        timings["mangaOCR"] = mangaOCRms
        timings["koreanOCR"] = koreanOCRms
        timings["koreanReread"] = reread
        // ④ Erase source text (tiers 1–2) for everything we'll translate.
        t = Date()
        var patches: [Int: ErasePatch] = [:]
        var tiers = [0.0, 0.0, 0.0], residual = 0.0
        var unerased: [TextInpainter.Job] = []
        for k in items.indices where !items[k].skipped {
            let inBubble = items[k].kind == .textBubble
            let light = Typesetter.luminance(items[k].background) > 0.75
            let r = TextEraser.erase(image, box: items[k].rect, plate: inBubble ? items[k].plate : nil,
                                     bubbleFill: inBubble && light && items[k].bubble != nil ? items[k].background : nil)
            tiers[r.tier.rawValue - 1] += 1
            if let p = r.patch {
                patches[items[k].id] = ErasePatch(rect: r.rect, image: p, tier: r.tier)
                items[k].background = r.background
                residual += r.residualInk
            } else {
                unerased.append(.init(id: items[k].id, box: items[k].rect))
            }
        }
        timings["erase"] = ms(t)
        // ⑤ Text on art / screentone / busy bubbles: redraw what's underneath instead of covering it with a plate.
        t = Date()
        var inpainted = 0.0
        if !unerased.isEmpty, !UserDefaults.standard.bool(forKey: "inpaintOff") {
            let redrawn = TextInpainter.shared.inpaint(image, jobs: unerased)
            for k in items.indices {
                guard let o = redrawn[items[k].id] else { continue }
                patches[items[k].id] = ErasePatch(rect: o.rect, image: o.patch, tier: .inpainted, onArt: o.busy)
                items[k].background = o.background
                inpainted += 1
            }
            tiers[2] -= inpainted
        }
        timings["inpaint"] = ms(t)
        items = Self.separateRegions(items, erased: Set(patches.keys))
        let erased = tiers[0] + tiers[1]
        return PageAnalysis(items: items, patches: patches,
                            eraseStats: ["flat": tiers[0], "smooth": tiers[1], "plate": tiers[2], "inpaint": inpainted,
                                         "residualInk": erased == 0 ? 0 : residual / erased],
                            imageSize: CGSize(width: image.width, height: image.height), timings: timings)
    }

    // MARK: OCR

    /// Use the manga recogniser for a box: Japanese series (except Latin-only text Vision already read), or any
    /// series where Vision's reading contains kana. Kanji alone could be Chinese, so it isn't enough.
    /// Text boxes in the same speech bubble become one item: the detector often splits a bubble into columns
    /// (vertical Japanese) or lines, and each part then got its own translation centred in the same bubble, drawn
    /// on top of each other. Merged, the translator also sees the whole sentence. Reading order: vertical CJK
    /// columns right to left, otherwise top to bottom.
    static func mergeSharedBubbles(_ items: [PageTextItem], bubbleOf: [Int: CGRect]) -> [PageTextItem] {
        var groups: [CGRect: [Int]] = [:]
        for (i, it) in items.enumerated() where !it.skipped { if let b = bubbleOf[it.id] { groups[b, default: []].append(i) } }
        var drop = Set<Int>()
        var out = items
        for (_, idx) in groups where idx.count > 1 {
            let parts = idx.map { items[$0] }
            let cjk = parts.contains { ["ja", "zh"].contains(where: ($0.sourceLanguage ?? "").hasPrefix) }
            let vertical = cjk && parts.allSatisfy { $0.rect.height > $0.rect.width * 1.2 }
            let ordered = parts.sorted { vertical ? $0.rect.maxX > $1.rect.maxX : ($0.rect.minY, $0.rect.minX) < ($1.rect.minY, $1.rect.minX) }
            var m = ordered[0]
            m.source = ordered.map(\.source).joined(separator: cjk ? "" : " ")
            m.ocrConfidence = ordered.compactMap(\.ocrConfidence).min()
            m.rect = ordered.dropFirst().reduce(m.rect) { $0.union($1.rect) }
            m.plate = ordered.dropFirst().reduce(m.plate) { $0.union($1.plate) }
            if let b = m.bubble { m.bubble = ordered.dropFirst().reduce(b) { $0.union($1.bubble ?? $1.rect) } }
            out[idx.min()!] = m
            for i in idx where i != idx.min()! { drop.insert(i) }
        }
        return out.enumerated().filter { !drop.contains($0.offset) }.map(\.element)
    }

    /// Two items whose layout areas overlap (the detector sees a joined two-lobe bubble as two overlapping
    /// bubbles) had their translations drawn over each other. Split the overlap at its middle, across its thinner
    /// side, and give each item the side its own text is on.
    static func separateRegions(_ items: [PageTextItem], erased: Set<Int>) -> [PageTextItem] {
        var out = items
        var regions = items.map { Typesetter.region(for: $0, erased: erased.contains($0.id)).rect }
        var changed = Set<Int>()
        for i in regions.indices where !items[i].skipped {
            for j in regions.indices where j > i && !items[j].skipped {
                let o = regions[i].intersection(regions[j])
                guard !o.isNull, o.width > 2, o.height > 2 else { continue }
                var a = regions[i], b = regions[j]
                if o.width <= o.height {
                    let mid = o.midX
                    if items[i].rect.midX <= items[j].rect.midX {
                        a = CGRect(x: a.minX, y: a.minY, width: max(1, mid - a.minX), height: a.height)
                        b = CGRect(x: mid, y: b.minY, width: max(1, b.maxX - mid), height: b.height)
                    } else {
                        a = CGRect(x: mid, y: a.minY, width: max(1, a.maxX - mid), height: a.height)
                        b = CGRect(x: b.minX, y: b.minY, width: max(1, mid - b.minX), height: b.height)
                    }
                } else {
                    let mid = o.midY
                    if items[i].rect.midY <= items[j].rect.midY {
                        a = CGRect(x: a.minX, y: a.minY, width: a.width, height: max(1, mid - a.minY))
                        b = CGRect(x: b.minX, y: mid, width: b.width, height: max(1, b.maxY - mid))
                    } else {
                        a = CGRect(x: a.minX, y: mid, width: a.width, height: max(1, a.maxY - mid))
                        b = CGRect(x: b.minX, y: b.minY, width: b.width, height: max(1, mid - b.minY))
                    }
                }
                regions[i] = a; regions[j] = b
                changed.insert(i); changed.insert(j)
            }
        }
        for k in changed { out[k].layout = regions[k] }
        return out
    }

    /// Log-likelihood (nats) by which the Korean model's reading must beat Vision's before it replaces it.
    nonisolated(unsafe) static var koreanMargin = 3.5

    static func editDistance(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }; if b.isEmpty { return a.count }
        var prev = Array(0...b.count), cur = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            cur[0] = i
            for j in 1...b.count { cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)) }
            swap(&prev, &cur)
        }
        return prev[b.count]
    }

    static func wantsMangaOCR(visionText: String, japaneseSeries: Bool) -> Bool {
        let scalars = visionText.unicodeScalars
        if scalars.contains(where: { (0x3040...0x30FF).contains($0.value) }) { return true }
        guard japaneseSeries else { return false }
        let latinOnly = !visionText.isEmpty && scalars.allSatisfy { $0.value < 0x0250 || $0.properties.isWhitespace }
        return !latinOnly
    }

    /// Vision .accurate with automatic language detection; lines in the crop's pixel coordinates (top-left).
    private static func recognize(_ image: CGImage) async throws -> [(CGRect, String, Float)] {
        var req = RecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = false
        req.automaticallyDetectsLanguage = true
        req.recognitionLanguages = [Locale.Language(identifier: "ko-KR"), Locale.Language(identifier: "ja-JP"),
                                    Locale.Language(identifier: "zh-Hans"), Locale.Language(identifier: "en-US")]
        let obs = try await req.perform(on: image)
        let w = CGFloat(image.width), h = CGFloat(image.height)
        return obs.compactMap { o in
            guard let c = o.topCandidates(1).first, !c.string.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            let b = o.boundingBox.cgRect   // normalised, bottom-left origin
            let r = CGRect(x: b.minX * w, y: (1 - b.maxY) * h, width: b.width * w, height: b.height * h)
            return (r, c.string, c.confidence)
        }
    }

    /// Tiles overlap where no gutter was found, so the same line can be read twice (once per tile).
    /// Keep the larger reading of any pair that overlaps by ≥ 50% of the smaller box.
    static func dedupeLines(_ lines: [(CGRect, String, Float)]) -> [(CGRect, String, Float)] {
        var kept: [(CGRect, String, Float)] = []
        for l in lines.sorted(by: { $0.0.width * $0.0.height > $1.0.width * $1.0.height }) {
            if !kept.contains(where: { StripMerge.overlapOverSmaller($0.0, l.0) >= 0.5 }) { kept.append(l) }
        }
        return kept
    }

    /// Lines → one string. Vertical CJK columns read right-to-left; horizontal lines top-to-bottom.
    /// English: join hyphenated breaks and convert ALL CAPS to sentence case (plan §2.4).
    private static func joinLines(_ lines: [(CGRect, String, Float)]) -> String {
        let vertical = lines.allSatisfy { $0.0.height > $0.0.width * 1.5 } && lines.count > 0
        let ordered = vertical ? lines.sorted { $0.0.midX > $1.0.midX } : lines.sorted { $0.0.minY < $1.0.minY }
        var parts = ordered.map { $0.1.trimmingCharacters(in: .whitespaces) }
        let isCJK = parts.joined().unicodeScalars.contains { (0x3040...0x9FFF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value) }
        if !isCJK {
            for i in parts.indices.dropLast() where parts[i].hasSuffix("-") { parts[i].removeLast(); parts[i] += "\u{0}" }
            var s = parts.joined(separator: " ").replacingOccurrences(of: "\u{0} ", with: "")
            let letters = s.filter(\.isLetter)
            if letters.count > 3 && letters.allSatisfy({ $0.isUppercase }) { s = sentenceCase(s) }
            return s
        }
        // Korean breaks lines at word boundaries → join with a space; Japanese/Chinese have no spaces.
        let hangul = parts.joined().unicodeScalars.contains { (0xAC00...0xD7AF).contains($0.value) }
        return parts.joined(separator: hangul ? " " : "")
    }

    private static func sentenceCase(_ s: String) -> String {
        var out = ""; var capNext = true
        for ch in s.lowercased() {
            if capNext && ch.isLetter { out += ch.uppercased(); capNext = false } else { out.append(ch) }
            if ".!?".contains(ch) { capNext = true }
        }
        return out.replacingOccurrences(of: " i ", with: " I ").replacingOccurrences(of: " i'", with: " I'")
    }

    // MARK: Language & policy

    static func detectLanguage(_ text: String) -> String? {
        let r = NLLanguageRecognizer()
        r.languageConstraints = [.korean, .japanese, .simplifiedChinese, .traditionalChinese, .english, .arabic]
        r.processString(text)
        guard let (lang, p) = r.languageHypotheses(withMaximum: 1).first, p >= 0.5 else {
            // Script fallback for very short strings.
            let u = text.unicodeScalars
            if u.contains(where: { (0xAC00...0xD7AF).contains($0.value) }) { return "ko" }
            if u.contains(where: { (0x3040...0x30FF).contains($0.value) }) { return "ja" }
            if u.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) { return "zh-Hans" }
            if u.contains(where: { $0.properties.isAlphabetic && $0.isASCII }) { return "en" }
            return nil
        }
        switch lang {
        case .simplifiedChinese: return "zh-Hans"
        case .traditionalChinese: return "zh-Hant"
        default: return lang.rawValue
        }
    }

    /// Scanlation credits / site watermarks: never worth translating.
    static func isLikelyCredit(_ text: String) -> Bool {
        let t = text.lowercased()
        let markers = [".com", ".net", ".org", ".gg", "http", "www.", "discord", "patreon", "ko-fi", "kofi",
                       "scans", "scanlation", "translator", "proofread", "typesett", "redraw", "cleaner",
                       "raw provider", "join us", "read at", "read on", "only on", "support the", "official version",
                       "mangaka", "quality:"]
        if markers.contains(where: { t.contains($0) }) && t.count < 200 { return true }
        // Site ads that pirate hosts paste into pages ("구글 검색: 굿토.xyz", "YouTube CASINO", "첫충"), often
        // misread ("굿는.XZ"): a search prompt, a bare domain or a casino/betting word.
        let ads = ["검색:", "검색 :", "검색：", "김색:", "casino", "카지노", "토토", "첫충", "슬롯"]
        if t.count < 60 && ads.contains(where: { t.contains($0) }) { return true }
        if t.count < 60, t.range(of: #"[\p{L}\p{N}]\.(xyz|xy|me|io|tv|cc|to|kr)\b"#, options: .regularExpression) != nil { return true }
        // Chapter headings ("Chapter 350", "Ch. 12", "제14화", "第189话").
        if t.range(of: #"^\s*(chapter|ch\.?|episode|ep\.?)\s*\d+[\d.]*\s*$"#, options: .regularExpression) != nil { return true }
        if t.range(of: #"^\s*(제\s*\d+\s*화|第\s*\d+\s*[话話回])\s*$"#, options: .regularExpression) != nil { return true }
        // CJK staff credits: two or more role labels (编剧 / 主笔 / 原作 / 글 / 그림 …) followed by a colon.
        let cjkRoles = ["编剧", "編劇", "主笔", "主筆", "监制", "監製", "描线", "上色", "责编", "責編", "出品", "原作", "作画", "作畫",
                        "脚本", "漫画", "漫畫", "改编", "改編", "글", "그림", "원작", "각색", "작화", "채색", "선화", "편집"]
        let roleHits = cjkRoles.filter { t.contains($0 + "：") || t.contains($0 + ":") || t.contains($0 + " :") }.count
        if roleHits >= 2 || (roleHits == 1 && t.count < 30) { return true }
        // Role lists: "TL | name", "PR: name", "RD - name", "Tl burin"
        if t.range(of: #"(^|\n|\s)(tl|pr|rd|ts|qc|cl|cln|ed|typ|raw|tlc)\s*[|:\-–]"#, options: .regularExpression) != nil { return true }
        if t.range(of: #"^(tl|pr|rd|ts|qc)\s+\S+$"#, options: .regularExpression) != nil { return true }
        return false
    }

    /// §2.6: text_free is skipped by default when it looks like a sound effect (short, few letters, repeated),
    /// and kept when it reads like narration/system text.
    static func isLikelySFX(_ text: String) -> Bool {
        // Side notes and asides ("+어깨결림", "(19cm)", "*sigh*") are words, not sound effects.
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if let f = trimmed.first, "+(（[「『*".contains(f) { return false }
        if text.contains(where: \.isNumber) { return false }
        let core = text.filter { $0.isLetter }
        // Japanese has no spaces, so the length rules below would skip most short dialogue (残念だ..., 懐かしいな...).
        // Sound effects there are written in kana alone; any kanji means words.
        let scalars = core.unicodeScalars
        if scalars.contains(where: { (0x3040...0x30FF).contains($0.value) }) {
            if scalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) }) { return false }
            if Set(core).count <= 2 { return true }                // ああああ, ドドド
            let katakanaOnly = scalars.allSatisfy { (0x30A0...0x30FF).contains($0.value) }
            return katakanaOnly ? core.count <= 4 : core.count <= 2
        }
        if core.count <= 4 { return true }
        let unique = Set(core)
        if unique.count <= 2 { return true }                       // "ㅋㅋㅋㅋ", "AAAAA"
        if !text.contains(" ") && core.count <= 6 && text.count <= 8 { return true }
        return false
    }

    // MARK: Geometry & colour

    /// Largest rect inside an elliptical bubble that still contains the text (ellipse inscribed rect ≈ 0.707).
    private static func innerRect(of bubble: CGRect, around text: CGRect) -> CGRect {
        let inner = bubble.insetBy(dx: bubble.width * 0.146, dy: bubble.height * 0.146)
        return inner.union(text)
    }

    /// A box-shaped bubble has bubble colour near its corners; an oval has the outline or the art outside there.
    /// Samples a point 12 % in from each corner (outside any ellipse that fits the box) and calls the bubble round
    /// unless at least three of the four look like the bubble's own colour.
    static func isRound(_ bubble: CGRect, image: CGImage, background: [Double]) -> Bool {
        let k: CGFloat = 0.12, side = max(3, min(bubble.width, bubble.height) * 0.04)
        let points = [CGPoint(x: bubble.minX + bubble.width * k, y: bubble.minY + bubble.height * k),
                      CGPoint(x: bubble.maxX - bubble.width * k, y: bubble.minY + bubble.height * k),
                      CGPoint(x: bubble.minX + bubble.width * k, y: bubble.maxY - bubble.height * k),
                      CGPoint(x: bubble.maxX - bubble.width * k, y: bubble.maxY - bubble.height * k)]
        var matches = 0
        for p in points {
            let r = CGRect(x: p.x - side / 2, y: p.y - side / 2, width: side, height: side).integral
            guard let crop = image.cropping(to: r) else { continue }
            var px = [UInt8](repeating: 0, count: 4)
            guard let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { continue }
            ctx.interpolationQuality = .medium
            ctx.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))   // area average
            let d = (0..<3).map { abs(Double(px[$0]) / 255 - background[$0]) }.max() ?? 1
            if d < 0.12 { matches += 1 }
        }
        return matches < 3
    }

    /// Median colour of a 6 px ring around the text box (tier-1 fill of plan §2.5).
    private static func sampleBackground(_ image: CGImage, around rect: CGRect) -> [Double] {
        let ring = rect.insetBy(dx: -6, dy: -6).intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !ring.isNull, let crop = image.cropping(to: ring.integral) else { return [1, 1, 1] }
        let w = 24, h = 24
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return [1, 1, 1] }
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
        var rs: [UInt8] = [], gs: [UInt8] = [], bs: [UInt8] = []
        for y in 0..<h { for x in 0..<w where x < 2 || x >= w - 2 || y < 2 || y >= h - 2 {
            let i = (y * w + x) * 4; rs.append(px[i]); gs.append(px[i + 1]); bs.append(px[i + 2])
        } }
        func med(_ a: [UInt8]) -> Double { Double(a.sorted()[a.count / 2]) / 255 }
        return [med(rs), med(gs), med(bs)]
    }

    private static func ms(_ t: Date) -> Int { Int(Date().timeIntervalSince(t) * 1000) }
}
