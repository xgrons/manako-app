import CoreText
import UIKit

/// Arabic typesetting in the style of Arabic scanlation teams (Team X / olympustaff; research_notes/arabic-typesetting-style.md):
/// pure black centred dialogue with no stroke, ~4.5 % of page width, tight lines; shouts in a heavier display face;
/// text that sits on artwork in black with a white stroke instead of a box; system windows in white with a glow.
/// Bundled fonts are SIL OFL (Resources/Fonts).
nonisolated enum Typesetter {
    enum Role: String { case dialogue, shout, caption, system }

    struct Style {
        var font: UIFont
        var color: UIColor
        var stroke: UIColor?
        /// Stroke width as a fraction of the font size (drawn outside the glyphs).
        var strokeFraction: CGFloat = 0
        var glow: UIColor?
    }

    // MARK: Fonts

    private static let registered: Bool = {
        guard let dir = Bundle.main.resourceURL?.appendingPathComponent("Fonts") else { return false }
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?
            .filter { ["ttf", "otf"].contains($0.pathExtension.lowercased()) } ?? []
        for u in urls { CTFontManagerRegisterFontsForURL(u as CFURL, .process, nil) }
        return !urls.isEmpty
    }()

    static func font(_ role: Role, size: CGFloat) -> UIFont {
        _ = registered
        let name: String
        var weight: CGFloat?
        switch role {
        case .dialogue: name = "29LTBukraSemiCond-ExtraBold"   // the look Arabic manhwa teams use (user's own copy, not in git)
        case .shout: name = "Lalezar-Regular"
        case .caption: name = "29LTBukraSemiCond-ExtraBold"
        case .system: name = "ReadexPro-Medium"
        }
        guard var f = UIFont(name: name, size: size) ?? UIFont(name: "Tajawal-Bold", size: size) else { return .systemFont(ofSize: size, weight: .semibold) }
        if let weight {   // variable font: set the wght axis
            let axis = 0x77676874 // 'wght'
            let d = f.fontDescriptor.addingAttributes([UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [axis: weight]])
            f = UIFont(descriptor: d, size: size)
        }
        return f
    }

    // MARK: Roles & styles

    static func role(for item: PageTextItem, erased: Bool) -> Role {
        let src = item.source
        let letters = src.filter(\.isLetter)
        let shout = src.contains("!!") || src.contains("!?") || src.contains("！！") ||
            (letters.count > 3 && letters.allSatisfy { $0.isUppercase } && src.contains("!"))
        let lum = luminance(item.background)
        if item.kind == .textFree && lum < 0.35 { return .system }       // text on a dark panel / status window
        if shout { return .shout }
        return item.kind == .textFree ? .caption : .dialogue
    }

    static func style(role: Role, background: [Double], onArt: Bool, size: CGFloat) -> Style {
        let dark = luminance(background) < 0.45
        switch role {
        case .system:
            return Style(font: font(.system, size: size), color: .white, stroke: nil, glow: UIColor(white: 1, alpha: 0.55))
        case _ where onArt:
            // On redrawn art: an outline in the opposite tone keeps the text readable, never a box.
            return Style(font: font(role, size: size), color: dark ? .white : .black, stroke: dark ? .black : .white, strokeFraction: 0.12)
        default:
            return Style(font: font(role, size: size), color: dark ? .white : .black, stroke: nil)
        }
    }

    static func luminance(_ c: [Double]) -> Double { 0.299 * c[0] + 0.587 * c[1] + 0.114 * c[2] }

    // MARK: Layout

    /// Where a translation may be drawn, in page pixels.
    struct Region: Sendable {
        var rect: CGRect
        /// Lines must stay inside the ellipse inscribed in `rect` (oval and cloud bubbles).
        var round: Bool
    }

    /// Bubble text that was erased is laid out in the whole bubble (its interior is clean), inside its outline;
    /// everything else stays in the plate, which is what covers the original text.
    static func region(for item: PageTextItem, erased: Bool) -> Region {
        if let l = item.layout { return Region(rect: l, round: false) }
        guard erased, item.kind == .textBubble, let b = item.bubble else { return Region(rect: item.plate, round: false) }
        if item.bubbleRound { return Region(rect: b.insetBy(dx: b.width * 0.07, dy: b.height * 0.08), round: true) }
        return Region(rect: b.insetBy(dx: b.width * 0.08, dy: b.height * 0.1), round: false)
    }

    struct Layout {
        var size: CGFloat
        var lines: [String]
        var lineHeight: CGFloat
        /// Top of the first line.
        var top: CGFloat
        /// False when even the smallest size doesn't fit (drawn anyway, at that size).
        var fits: Bool
    }

    static let minSize: CGFloat = 7
    static let lineSpacing: CGFloat = 0.92

    /// Largest font size (≤ `maxSize`) at which the text fits `region` with no word broken, and the line breaks
    /// that fill the available widths most evenly (in an ellipse the available width shrinks towards the top and
    /// bottom, so the block takes the bubble's shape). Binary search on the size; at each size every line count is
    /// tried and the best balanced breaking kept (dynamic programming over word positions).
    static func layout(_ text: String, region: Region, maxSize: CGFloat, font: (CGFloat) -> UIFont) -> Layout {
        let box = region.round ? region.rect : region.rect.insetBy(dx: region.rect.width * 0.04, dy: region.rect.height * 0.04)
        let words = text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        guard !words.isEmpty, box.width > 4, box.height > 4 else {
            return Layout(size: minSize, lines: words, lineHeight: 0, top: box.midY, fits: false)
        }
        func attempt(_ size: CGFloat) -> Layout? {
            let f = font(size), attrs: [NSAttributedString.Key: Any] = [.font: f]
            let widths = words.map { ($0 as NSString).size(withAttributes: attrs).width }
            let space = (" " as NSString).size(withAttributes: attrs).width
            let lh = f.lineHeight * lineSpacing
            let maxLines = min(words.count, Int(box.height / lh))
            guard maxLines >= 1 else { return nil }
            var best: (cost: CGFloat, breaks: [Int], n: Int)?
            for n in 1...maxLines {
                let caps = capacities(n: n, lineHeight: lh, box: box, round: region.round)
                guard caps.allSatisfy({ $0 > 0 }), let (cost, breaks) = balance(widths, space: space, caps: caps) else { continue }
                // A small charge per line: between two equally even breakings prefer fewer, wider lines.
                let total = cost + CGFloat(n) * 0.02
                if best == nil || total < best!.cost { best = (total, breaks, n) }
            }
            guard let best else { return nil }
            var lines: [String] = [], start = 0
            for end in best.breaks { lines.append(words[start..<end].joined(separator: " ")); start = end }
            return Layout(size: size, lines: lines, lineHeight: lh, top: box.midY - lh * CGFloat(best.n) / 2, fits: true)
        }
        let hi0 = max(minSize + 1, min(maxSize, box.height * 0.6))
        if let top = attempt(hi0) { return top }
        guard var found = attempt(minSize) else {
            // Doesn't fit even at the smallest size: greedy lines over the full width, centred.
            let f = font(minSize), lh = f.lineHeight * lineSpacing
            let lines = wrap(words.joined(separator: " "), width: box.width, attrs: [.font: f])
            return Layout(size: minSize, lines: lines, lineHeight: lh, top: box.midY - lh * CGFloat(lines.count) / 2, fits: false)
        }
        var lo = minSize, hi = hi0
        for _ in 0..<10 {
            let mid = (lo + hi) / 2
            if let l = attempt(mid) { found = l; lo = mid } else { hi = mid }
        }
        return found
    }

    /// Width available to each of `n` lines stacked in the middle of `box`. In an ellipse a line gets the chord at
    /// the edge of its ink farthest from the centre (the inner 80 % of the line height holds the glyphs).
    static func capacities(n: Int, lineHeight lh: CGFloat, box: CGRect, round: Bool) -> [CGFloat] {
        let top = box.midY - lh * CGFloat(n) / 2
        guard round else { return Array(repeating: box.width, count: n) }
        let a = box.width / 2, b = box.height / 2
        return (0..<n).map { i in
            let y0 = top + CGFloat(i) * lh + lh * 0.1 - box.midY, y1 = top + CGFloat(i + 1) * lh - lh * 0.1 - box.midY
            let d = max(abs(y0), abs(y1))
            return d >= b ? 0 : 2 * a * (1 - (d / b) * (d / b)).squareRoot()
        }
    }

    /// Splits words into exactly `caps.count` lines, every line within its capacity, minimising the summed squared
    /// share of each line left empty. Returns the cost and the end index of each line.
    static func balance(_ widths: [CGFloat], space: CGFloat, caps: [CGFloat]) -> (CGFloat, [Int])? {
        let w = widths.count, n = caps.count
        guard n <= w else { return nil }
        var prefix = [CGFloat](repeating: 0, count: w + 1)
        for i in 0..<w { prefix[i + 1] = prefix[i] + widths[i] }
        func lineWidth(_ i: Int, _ j: Int) -> CGFloat { prefix[j] - prefix[i] + space * CGFloat(j - i - 1) }
        let inf = CGFloat.greatestFiniteMagnitude
        // cost[k][j]: first j words in k lines.
        var cost = Array(repeating: Array(repeating: inf, count: w + 1), count: n + 1)
        var from = Array(repeating: Array(repeating: -1, count: w + 1), count: n + 1)
        cost[0][0] = 0
        for k in 1...n {
            for j in k...(w - (n - k)) {
                for i in (k - 1)..<j where cost[k - 1][i] < inf {
                    let lw = lineWidth(i, j)
                    if lw > caps[k - 1] { continue }
                    let slack = (caps[k - 1] - lw) / caps[k - 1]
                    let c = cost[k - 1][i] + slack * slack
                    if c < cost[k][j] { cost[k][j] = c; from[k][j] = i }
                }
            }
        }
        guard cost[n][w] < inf else { return nil }
        var ends: [Int] = [], j = w
        for k in stride(from: n, to: 0, by: -1) { ends.append(j); j = from[k][j] }
        return (cost[n][w], ends.reversed())
    }

    /// Font size (page pixels) for each translated item, so bubbles on one page read at one size: an item may use
    /// at most 1.15× the page's median fitted bubble-dialogue size (shouts 1.5×). Without this a two-word line in a
    /// big bubble came out twice the size of its neighbours. The limit never drops below 70 % of the page cap:
    /// small name tags and tight caption boxes otherwise dragged the median down and shrank every bubble with it.
    static func pageFontSizes(_ a: PageAnalysis) -> [Int: CGFloat] { fitPage(a).fontSizes }

    /// Font sizes for the page, after enlarging boxes whose translation would otherwise be tiny. Arabic runs much
    /// longer than Korean, so long narration boxes came out at 1.3–2.5 % of the page width. Like scanlation teams,
    /// a box that isn't a speech bubble grows (up to 1.8× taller, 1.25× wider, around its centre, never over
    /// another item) and gets a plate in its own colour.
    static func fitPage(_ input: PageAnalysis) -> PageAnalysis {
        var a = input
        let cap = a.imageSize.width * 0.045, floor = a.imageSize.width * 0.028
        let page = CGRect(origin: .zero, size: a.imageSize)
        let regions = Dictionary(uniqueKeysWithValues: a.items.map { ($0.id, region(for: $0, erased: a.patches[$0.id] != nil).rect) })
        for k in a.items.indices {
            let it = a.items[k]
            guard let text = it.translation, !it.skipped, it.kind == .textFree || it.bubble == nil else { continue }
            let erased = a.patches[it.id] != nil
            let base = style(role: role(for: it, erased: erased), background: it.background, onArt: a.patches[it.id]?.onArt ?? false, size: 10).font
            let r0 = region(for: it, erased: erased)
            let l0 = layout(text, region: r0, maxSize: cap) { font(for: base, size: $0) }
            guard l0.size < floor else { continue }
            let others = regions.filter { $0.key != it.id }.map(\.value)
            var best: (rect: CGRect, size: CGFloat)?
            for (gx, gy) in [(1.25, 1.8), (1.15, 1.5), (1.1, 1.25)] {
                let w = r0.rect.width * gx, h = r0.rect.height * gy
                let r = CGRect(x: r0.rect.midX - w / 2, y: r0.rect.midY - h / 2, width: w, height: h).intersection(page)
                guard !others.contains(where: { $0.intersects(r) && !$0.intersection(r).isEmpty && $0.intersection(r).width * $0.intersection(r).height > 4 }) else { continue }
                let l = layout(text, region: Region(rect: r, round: false), maxSize: cap) { font(for: base, size: $0) }
                if l.size > l0.size * 1.15 { best = (r, l.size); break }
            }
            if let best { a.items[k].layout = best.rect; a.items[k].layoutPlate = true }
        }
        a.fontSizes = pageFontSizesFitted(a)
        return a
    }

    private static func pageFontSizesFitted(_ a: PageAnalysis) -> [Int: CGFloat] {
        let cap = a.imageSize.width * 0.045
        var fitted: [(id: Int, role: Role, size: CGFloat)] = []
        for it in a.items {
            guard let text = it.translation, !it.skipped else { continue }
            let erased = a.patches[it.id] != nil
            let role = role(for: it, erased: erased)
            let st = style(role: role, background: it.background, onArt: a.patches[it.id]?.onArt ?? false, size: 10)
            let l = layout(text, region: region(for: it, erased: erased), maxSize: cap) { font(for: st.font, size: $0) }
            fitted.append((it.id, role, l.size))
        }
        let kinds = Dictionary(uniqueKeysWithValues: a.items.map { ($0.id, $0.kind) })
        let body = fitted.filter { $0.role != .shout && kinds[$0.id] == .textBubble }.map(\.size).sorted()
        guard !body.isEmpty else { return Dictionary(uniqueKeysWithValues: fitted.map { ($0.id, $0.size) }) }
        let median = body[body.count / 2], floor = cap * 0.7
        return Dictionary(uniqueKeysWithValues: fitted.map {
            ($0.id, min($0.size, max(floor, median * ($0.role == .shout ? 1.5 : 1.15))))
        })
    }

    private static func font(for base: UIFont, size: CGFloat) -> UIFont { base.withSize(size) }

    // MARK: Drawing

    /// Lay out and draw `text` in `region` (current graphics context, same coordinates as `region`). `maxSize`
    /// caps the font size so a page reads at one consistent size (Team X ≈ 4.5 % of page width).
    static func draw(_ text: String, in region: Region, role: Role, background: [Double], onArt: Bool, maxSize: CGFloat) {
        let base = style(role: role, background: background, onArt: onArt, size: 10).font
        let l = layout(text, region: region, maxSize: maxSize) { font(for: base, size: $0) }
        guard !l.lines.isEmpty else { return }
        let st = style(role: role, background: background, onArt: onArt, size: l.size)
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.baseWritingDirection = .rightToLeft
        para.lineBreakMode = .byWordWrapping
        para.lineHeightMultiple = lineSpacing
        let a: [NSAttributedString.Key: Any] = [.font: st.font, .paragraphStyle: para, .foregroundColor: st.color]
        // Kashida evens the lines of a rectangular block; in a round bubble the narrower outer lines are the shape.
        let lines = region.round ? l.lines : justify(l.lines, width: region.rect.width * 0.92, attrs: a)
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.saveGState()
        if let glow = st.glow { ctx.setShadow(offset: .zero, blur: l.size * 0.35, color: glow.cgColor) }
        let w = region.rect.width
        for (i, line) in lines.enumerated() {
            let rect = CGRect(x: region.rect.minX - w, y: l.top + CGFloat(i) * l.lineHeight,
                              width: w * 3, height: l.lineHeight * 1.5)   // wide rect: a line never re-wraps
            if let stroke = st.stroke {
                // Stroke pass (outline only, twice the visible width since half falls inside the glyph), then fill on top.
                var sa = a; sa[.strokeColor] = stroke; sa[.strokeWidth] = st.strokeFraction * 200; sa[.foregroundColor] = stroke
                (line as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: sa, context: nil)
            }
            (line as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: a, context: nil)
        }
        ctx.restoreGState()
    }

    // MARK: Lines & kashida

    /// Greedy word wrap at `width` (same breaks TextKit would make for word wrapping).
    static func wrap(_ text: String, width: CGFloat, attrs: [NSAttributedString.Key: Any]) -> [String] {
        var lines: [String] = []
        for para in text.components(separatedBy: .newlines) {
            var cur = ""
            for word in para.split(separator: " ").map(String.init) {
                let trial = cur.isEmpty ? word : cur + " " + word
                if cur.isEmpty || (trial as NSString).size(withAttributes: attrs).width <= width { cur = trial } else { lines.append(cur); cur = word }
            }
            if !cur.isEmpty { lines.append(cur) }
        }
        return lines
    }

    /// Letters that join to the following letter, so a tatweel (ـ) may follow them.
    private static let joinsLeft = Set("بتثجحخسشصضطظعغفقكلمنهيئـ")
    private static let arabicLetter = Set("ابتثجحخدذرزسشصضطظعغفقكلمنهوي أإآءؤئةى".filter { $0 != " " })
    /// Preferred places to stretch, the way Arabic letterers do (after ل, ع, س …).
    private static let stretchy = Set("لعسشصضطظكبتثنيفق")

    /// Kashida justification as in Arabic scanlations: lines that are a bit short of the widest line get
    /// tatweels inside one or two words (e.g. «اللعـــنة»), so the block reads as an even shape.
    static func justify(_ lines: [String], width: CGFloat, attrs: [NSAttributedString.Key: Any]) -> [String] {
        func w(_ s: String) -> CGFloat { (s as NSString).size(withAttributes: attrs).width }
        let widths = lines.map(w)
        guard lines.count > 1, let widest = widths.max(), widest > 0 else { return lines }
        let tatweel = w("ـ")
        guard tatweel > 0 else { return lines }
        return lines.enumerated().map { i, line in
            let ratio = widths[i] / widest
            guard i < lines.count - 1, ratio >= 0.55, ratio < 0.94, line.contains(where: { arabicLetter.contains($0) }) else { return line }
            let target = min(widest * 0.98, width)
            var needed = Int(((target - widths[i]) / tatweel).rounded(.down))
            guard needed > 0 else { return line }
            var words = line.split(separator: " ").map { Array($0) }
            // Candidate (word, index) slots: inside the word, after a left-joining letter, before an Arabic letter,
            // never splitting lam-alef. Longest words first, slot nearest the word's middle.
            var slots: [(Int, Int)] = []
            for wi in words.indices.sorted(by: { words[$0].count > words[$1].count }) {
                let ch = words[wi]
                // Never after the first letter or right before the last one (letterers stretch mid-word: «اللعـــنة»).
                guard ch.count >= 4 else { continue }
                let cands = (1...(ch.count - 3)).filter { k in
                    joinsLeft.contains(ch[k]) && arabicLetter.contains(ch[k + 1]) &&
                    !(ch[k] == "ل" && "اأإآ".contains(ch[k + 1])) && !(k == 0 && ch[0] == "ا")
                }
                let mid = Double(ch.count) / 2
                if let best = cands.min(by: { a, b in
                    let pa = (stretchy.contains(ch[a]) ? 0 : 2) + abs(Double(a) - mid) / 4
                    let pb = (stretchy.contains(ch[b]) ? 0 : 2) + abs(Double(b) - mid) / 4
                    return pa < pb
                }) { slots.append((wi, best)) }
                if slots.count == 2 { break }
            }
            guard !slots.isEmpty else { return line }
            // Spread over at most 2 words, max 5 tatweels each (more looks broken).
            needed = min(needed, 5 * slots.count)
            var per = Array(repeating: needed / slots.count, count: slots.count)
            for k in 0..<(needed % slots.count) { per[k] += 1 }
            for (n, (wi, k)) in slots.enumerated() where per[n] > 0 {
                words[wi].insert(contentsOf: Array(repeating: Character("ـ"), count: per[n]), at: k + 1)
            }
            var out = words.map { String($0) }.joined(separator: " ")
            while w(out) > width, out.contains("ـ"), let r = out.lastIndex(of: "ـ") { out.remove(at: r) }
            return out
        }
    }

    /// Transparent image of the typeset text for `box` (used by the SwiftUI webtoon overlay).
    static func image(_ text: String, size: CGSize, round: Bool, role: Role, background: [Double], onArt: Bool, maxSize: CGFloat, scale: CGFloat) -> UIImage {
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = scale; fmt.opaque = false
        return UIGraphicsImageRenderer(size: size, format: fmt).image { _ in
            draw(text, in: Region(rect: CGRect(origin: .zero, size: size), round: round), role: role, background: background, onArt: onArt, maxSize: maxSize)
        }
    }
}
