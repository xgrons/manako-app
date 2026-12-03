import CoreGraphics
import Foundation

/// Removes source text from a bubble so the translation can be typeset cleanly (plan §2.5, tiers 1–2).
///
/// Decided per text box by reading a ring of pixels just outside it:
/// - **Tier 1, flat**: the ring is one colour (90th-percentile deviation ≤ `flatTolerance`) → fill glyphs with it.
///   Most webtoon bubbles are flat fills.
/// - **Tier 2, smooth**: a fitted colour plane (gradient) explains the ring → fill glyphs from the plane.
/// - **Tier 3**: anything else (art, screentone, the bubble outline inside the ring) → don't erase; the caller
///   falls back to a plate. A plate is ugly but never smears art or eats a bubble border.
///
/// Only *glyph* pixels (those that differ from the estimated background) are replaced, dilated a little to take the
/// anti-aliased edges and outlines. The rest of the box (bubble border, art inside it) is untouched.
nonisolated enum TextEraser {
    /// `.inpainted` is never returned by `erase`: the analyzer upgrades `.none` boxes with `TextInpainter`.
    enum Tier: Int, Sendable, Codable { case flat = 1, smooth = 2, none = 3, inpainted = 4 }

    struct Result: Sendable {
        var tier: Tier
        /// Region the patch covers, in page pixels.
        var rect: CGRect
        /// Patch image (rect-sized) with glyphs filled; nil for tier 3.
        var patch: CGImage?
        /// Estimated background at the centre (0…1 RGB), for choosing the text colour.
        var background: [Double]
        /// Share of masked pixels / box pixels (diagnostics; very high means the mask probably took art).
        var maskFraction: Double
        /// Dark pixels left inside the mask after filling, relative to the mask (plan §2.5 metric).
        var residualInk: Double
    }

    static let flatTolerance = 16.0
    static let inkThreshold = 36.0
    static let ringWidth = 3
    static let dilation = 2
    /// Share of the region that may be ink connected to its edge before a larger region is tried.
    static let maxEdgeInk = 0.01
    private static let nbx = [1, -1, 0, 0, 1, -1, 1, -1]
    private static let nby = [0, 0, 1, -1, 1, -1, -1, 1]

    /// `plate`: the enclosing bubble's interior when one was detected (a wider region to look for whole letters in).
    /// `bubbleFill`: the speech bubble's interior colour (0…1 RGB), when the text sits in a light bubble. If the
    /// ring test fails (letters poking out of a tight box make the ring look busy), the whole bubble interior is
    /// erased against that colour instead of going to the inpainter, which left a faded copy of the letters.
    static func erase(_ image: CGImage, box: CGRect, plate: CGRect? = nil, bubbleFill: [Double]? = nil) -> Result {
        let core = box.insetBy(dx: -4, dy: -4)
        let first = erase(image, region: core, core: core)
        if first.result.patch == nil, let bubbleFill, let plate {
            let c = erase(image, region: plate.union(box).insetBy(dx: -4, dy: -4), core: core, fill: bubbleFill)
            if c.result.patch != nil, c.result.maskFraction < 0.9 { return c.result }
        }
        guard first.result.patch != nil, first.result.tier == .flat, first.edgeInk > maxEdgeInk else { return first.result }
        // Ink runs out of the region. Often the detector's box is tight and letters stick out of it ("URGH!!"
        // kept its "H!!"), and inside the small region they can't be told from a bubble outline. In a larger
        // region whole letters are islands while the outline still reaches the edge, so only letters go.
        // The bubble colour is the one already measured around the box: the larger region's own edge usually
        // crosses the outline and the art outside, which says nothing about the bubble.
        let step = max(8, min(box.width, box.height) * 0.15)
        var regions = [box.insetBy(dx: -(4 + step), dy: -(4 + step)), box.insetBy(dx: -(4 + step * 2.5), dy: -(4 + step * 2.5))]
        if let plate { regions.append(plate.union(box).insetBy(dx: -4, dy: -4)) }
        var best = first
        for region in regions {
            let c = erase(image, region: region, core: core, fill: first.result.background)
            if c.result.patch != nil, c.edgeInk < best.edgeInk * 0.5 { best = c }
        }
        return best.result
    }

    /// One attempt over `region`. Only ink connected to something inside `core` (the text box) is erased.
    /// `edgeInk`: ink inside `core` that is connected to the region's edge and therefore kept, as a share of `core`.
    /// `fill`: known flat background (0…1 RGB); skips the ring test.
    private static func erase(_ image: CGImage, region: CGRect, core: CGRect, fill: [Double]? = nil) -> (result: Result, edgeInk: Double) {
        let R = region.integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let none = Result(tier: .none, rect: R, patch: nil, background: [1, 1, 1], maskFraction: 0, residualInk: 0)
        guard R.width >= 8, R.height >= 8, let crop = image.cropping(to: R) else { return (none, 0) }
        let w = Int(R.width), h = Int(R.height)
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return (none, 0) }
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))   // buffer row 0 = top of the crop

        // Ring = outer `ringWidth` pixels of the region.
        var ring: [(Int, Int)] = []
        for y in 0..<h { for x in 0..<w where x < ringWidth || y < ringWidth || x >= w - ringWidth || y >= h - ringWidth { ring.append((x, y)) } }
        func rgb(_ x: Int, _ y: Int) -> (Double, Double, Double) {
            let i = (y * w + x) * 4; return (Double(px[i]), Double(px[i + 1]), Double(px[i + 2]))
        }

        // Tier 1: median colour and its spread.
        func median(_ v: [Double]) -> Double { let s = v.sorted(); return s[s.count / 2] }
        let rr = ring.map { rgb($0.0, $0.1) }
        let med = fill.map { ($0[0] * 255, $0[1] * 255, $0[2] * 255) } ?? (median(rr.map(\.0)), median(rr.map(\.1)), median(rr.map(\.2)))
        func dev(_ c: (Double, Double, Double), _ m: (Double, Double, Double)) -> Double { max(abs(c.0 - m.0), abs(c.1 - m.1), abs(c.2 - m.2)) }
        // Ring is "flat" when ≥ 80 % of it is within tolerance of the median: a bubble border or a stray
        // furigana clipping a few ring pixels mustn't block erasing (the mask never reaches the ring anyway).
        let flatShare = Double(rr.filter { dev($0, med) <= flatTolerance }.count) / Double(max(rr.count, 1))
        let p90flat = fill != nil || flatShare >= 0.8 ? 0 : percentile(rr.map { dev($0, med) }, 0.9)

        // Tier 2: least-squares plane per channel, c = a·x + b·y + d.
        var plane: [(Double, Double, Double)] = []   // (a, b, d) per channel
        var p90plane = Double.infinity
        if p90flat > flatTolerance {
            plane = (0..<3).map { ch in fitPlane(ring.map { (Double($0.0), Double($0.1), channel(rgb($0.0, $0.1), ch)) }) }
            let resid = ring.map { p -> Double in
                let c = rgb(p.0, p.1)
                let e = (0..<3).map { ch in plane[ch].0 * Double(p.0) + plane[ch].1 * Double(p.1) + plane[ch].2 }
                return max(abs(c.0 - e[0]), abs(c.1 - e[1]), abs(c.2 - e[2]))
            }
            p90plane = Double(resid.filter { $0 <= flatTolerance }.count) / Double(max(resid.count, 1)) >= 0.8 ? 0 : percentile(resid, 0.9)
        }
        let tier: Tier = p90flat <= flatTolerance ? .flat : (p90plane <= flatTolerance ? .smooth : .none)
        // Scalars, not arrays: this runs per pixel (allocating per call made erase ~0.4 s/page).
        let smooth = tier == .smooth
        let pl = smooth ? plane : [(0.0, 0.0, 0.0), (0.0, 0.0, 0.0), (0.0, 0.0, 0.0)]
        let (ra, rb, rd) = pl[0], (ga, gb, gd) = pl[1], (ba, bb, bd) = pl[2]
        @inline(__always) func clamp(_ v: Double) -> Double { min(255, max(0, v)) }
        let bgAt: (Int, Int) -> (Double, Double, Double) = { x, y in
            guard smooth else { return med }
            let fx = Double(x), fy = Double(y)
            return (clamp(ra * fx + rb * fy + rd), clamp(ga * fx + gb * fy + gd), clamp(ba * fx + bb * fy + bd))
        }
        let centreBG = bgAt(w / 2, h / 2)
        let background = [centreBG.0 / 255, centreBG.1 / 255, centreBG.2 / 255]
        guard tier != .none else { return (Result(tier: .none, rect: R, patch: nil, background: background, maskFraction: 0, residualInk: 0), 0) }

        // Glyph mask: differs from the local background estimate; then dilate.
        // Only inside the text box + 2 px: the 4 px margin (and the ring) is never erased, so a bubble outline
        // that sits next to the text survives.
        let inner = 2
        // On a flat ring we can afford a low threshold, which also catches the light anti-aliased glyph edges
        // (they showed as grey ghosts at 36).
        // Above the background's own variation: a semi-transparent box over a photo varies by more than 20, and
        // then the whole background counted as ink, touched the edge and took the letters with it (nothing erased).
        let spread = percentile(ring.map { p in dev(rgb(p.0, p.1), bgAt(p.0, p.1)) }, 0.95)
        let threshold = min(90, max(tier == .flat ? 20.0 : inkThreshold, spread + 14))
        var mask = [Bool](repeating: false, count: w * h)
        for y in inner..<max(inner, h - inner) { for x in inner..<max(inner, w - inner) where dev(rgb(x, y), bgAt(x, y)) > threshold { mask[y * w + x] = true } }
        // Glyphs live inside the box; anything ink-like that is connected to the region's edge is background
        // crossing the box (dark panel outside a bubble, bubble outline, art) → keep it.
        var touches = [Bool](repeating: false, count: w * h)
        var stack: [Int] = []
        for y in inner..<max(inner, h - inner) {
            for x in [inner, w - inner - 1] where x >= 0 && x < w && mask[y * w + x] { stack.append(y * w + x) }
        }
        for x in inner..<max(inner, w - inner) {
            for y in [inner, h - inner - 1] where y >= 0 && y < h && mask[y * w + x] { stack.append(y * w + x) }
        }
        while let i = stack.popLast() {
            if touches[i] { continue }
            touches[i] = true
            let x = i % w, y = i / w
            for n in 0..<8 {
                let nx = x + Self.nbx[n], ny = y + Self.nby[n]
                if nx >= 0, ny >= 0, nx < w, ny < h, mask[ny * w + nx], !touches[ny * w + nx] { stack.append(ny * w + nx) }
            }
        }
        let cx0 = max(0, Int(core.minX - R.minX)), cx1 = min(w, Int((core.maxX - R.minX).rounded(.up)))
        let cy0 = max(0, Int(core.minY - R.minY)), cy1 = min(h, Int((core.maxY - R.minY).rounded(.up)))
        var touched = 0
        for i in mask.indices where touches[i] {
            mask[i] = false
            let x = i % w, y = i / w
            if x >= cx0, x < cx1, y >= cy0, y < cy1 { touched += 1 }
        }
        if cx0 > 0 || cy0 > 0 || cx1 < w || cy1 < h {
            // Larger region than the text box: keep only ink that belongs to the text (reaches into the box).
            var keep = [Bool](repeating: false, count: w * h)
            if cx0 < cx1, cy0 < cy1 { for y in cy0..<cy1 { for x in cx0..<cx1 where mask[y * w + x] { stack.append(y * w + x) } } }
            while let i = stack.popLast() {
                if keep[i] { continue }
                keep[i] = true
                let x = i % w, y = i / w
                for n in 0..<8 {
                    let nx = x + Self.nbx[n], ny = y + Self.nby[n]
                    if nx >= 0, ny >= 0, nx < w, ny < h, mask[ny * w + nx], !keep[ny * w + nx] { stack.append(ny * w + nx) }
                }
            }
            mask = keep
        }
        for _ in 0..<dilation {
            var grown = mask
            for y in inner..<max(inner, h - inner) { for x in inner..<max(inner, w - inner) where !mask[y * w + x] {
                if (x > 0 && mask[y * w + x - 1]) || (x < w - 1 && mask[y * w + x + 1]) ||
                   (y > 0 && mask[(y - 1) * w + x]) || (y < h - 1 && mask[(y + 1) * w + x]) { grown[y * w + x] = true }
            } }
            mask = grown
        }
        if tier == .flat || tier == .smooth {
            // Flat or smoothly shaded background: fill the whole text block (with the fitted colour), not just the ink. Thresholding leaves the faint anti-aliased
            // edges of the letters, which showed as a grey ghost of the original under the translation. Pixels
            // near ink that touches the region edge (the bubble outline, art) are left alone.
            var bx0 = w, by0 = h, bx1 = -1, by1 = -1
            for y in 0..<h { for x in 0..<w where mask[y * w + x] { bx0 = min(bx0, x); bx1 = max(bx1, x); by0 = min(by0, y); by1 = max(by1, y) } }
            if bx1 >= bx0 {
                let pad = 3
                bx0 = max(inner, bx0 - pad); by0 = max(inner, by0 - pad)
                bx1 = min(w - inner - 1, bx1 + pad); by1 = min(h - inner - 1, by1 + pad)
                if bx1 >= bx0 && by1 >= by0 {
                    // Edge-connected ink grown by 3 px, in two separable passes (a 7×7 check per pixel took
                    // seconds on large blocks).
                    var rowGrown = [Bool](repeating: false, count: w * h)
                    for y in 0..<h {
                        var last = -100
                        for x in 0..<w { if touches[y * w + x] { last = x }; if x - last <= 3 { rowGrown[y * w + x] = true } }
                        last = 1_000_000
                        for x in stride(from: w - 1, through: 0, by: -1) { if touches[y * w + x] { last = x }; if last - x <= 3 { rowGrown[y * w + x] = true } }
                    }
                    var near = [Bool](repeating: false, count: w * h)
                    for x in 0..<w {
                        var last = -100
                        for y in 0..<h { if rowGrown[y * w + x] { last = y }; if y - last <= 3 { near[y * w + x] = true } }
                        last = 1_000_000
                        for y in stride(from: h - 1, through: 0, by: -1) { if rowGrown[y * w + x] { last = y }; if last - y <= 3 { near[y * w + x] = true } }
                    }
                    for y in by0...by1 { for x in bx0...bx1 where !mask[y * w + x] && !near[y * w + x] { mask[y * w + x] = true } }
                }
            }
        }

        // Fill and measure. Each masked run of a row is filled by blending the real pixels just left and right of
        // it, so shading in the bubble carries through; one fitted colour showed as a grey box in shaded bubbles.
        // A neighbour that looks like ink (outline, art) is replaced by the estimate.
        var masked = 0
        for y in 0..<h {
            var x = 0
            while x < w {
                guard mask[y * w + x] else { x += 1; continue }
                let a = x
                while x < w && mask[y * w + x] { x += 1 }
                let b = x - 1
                func side(_ sx: Int) -> (Double, Double, Double) {
                    let est = bgAt(min(max(sx, 0), w - 1), y)
                    guard sx >= 0, sx < w else { return est }
                    let c = rgb(sx, y)
                    return dev(c, est) <= threshold ? c : est
                }
                let l = side(a - 1), r = side(b + 1)
                let n = Double(b - a + 2)
                for xx in a...b {
                    let t = Double(xx - a + 1) / n
                    let i = (y * w + xx) * 4
                    px[i] = UInt8(clamp(l.0 + (r.0 - l.0) * t))
                    px[i + 1] = UInt8(clamp(l.1 + (r.1 - l.1) * t))
                    px[i + 2] = UInt8(clamp(l.2 + (r.2 - l.2) * t))
                    masked += 1
                }
            }
        }
        // Residual ink: text-box pixels that still look like ink after filling (plan §2.5 target < 2 %).
        var residual = 0, boxPx = 0
        for y in 4..<max(4, h - 4) { for x in 4..<max(4, w - 4) {
            boxPx += 1
            if dev(rgb(x, y), bgAt(x, y)) > threshold && !touches[y * w + x] { residual += 1 }
        } }

        let patch = ctx.makeImage()
        return (Result(tier: tier, rect: R, patch: patch, background: background,
                       maskFraction: Double(masked) / Double(w * h),
                       residualInk: boxPx == 0 ? 0 : Double(residual) / Double(boxPx)),
                Double(touched) / Double(max(1, (cx1 - cx0) * (cy1 - cy0))))
    }

    private static func channel(_ c: (Double, Double, Double), _ ch: Int) -> Double { ch == 0 ? c.0 : ch == 1 ? c.1 : c.2 }

    static func percentile(_ v: [Double], _ q: Double) -> Double {
        guard !v.isEmpty else { return 0 }
        let s = v.sorted(); return s[min(s.count - 1, Int(Double(s.count) * q))]
    }

    /// Least squares for v = a·x + b·y + d (normal equations, 3×3).
    static func fitPlane(_ pts: [(Double, Double, Double)]) -> (Double, Double, Double) {
        var sxx = 0.0, sxy = 0.0, syy = 0.0, sx = 0.0, sy = 0.0, n = 0.0, sxv = 0.0, syv = 0.0, sv = 0.0
        for (x, y, v) in pts { sxx += x*x; sxy += x*y; syy += y*y; sx += x; sy += y; n += 1; sxv += x*v; syv += y*v; sv += v }
        // Solve [[sxx sxy sx][sxy syy sy][sx sy n]]·[a b d] = [sxv syv sv] by Cramer's rule.
        let m = [[sxx, sxy, sx], [sxy, syy, sy], [sx, sy, n]], r = [sxv, syv, sv]
        func det(_ a: [[Double]]) -> Double {
            a[0][0]*(a[1][1]*a[2][2]-a[1][2]*a[2][1]) - a[0][1]*(a[1][0]*a[2][2]-a[1][2]*a[2][0]) + a[0][2]*(a[1][0]*a[2][1]-a[1][1]*a[2][0])
        }
        let D = det(m)
        guard abs(D) > 1e-9 else { return (0, 0, sv / max(n, 1)) }
        func col(_ c: Int) -> [[Double]] { m.enumerated().map { i, row in row.enumerated().map { j, v in j == c ? r[i] : v } } }
        return (det(col(0)) / D, det(col(1)) / D, det(col(2)) / D)
    }
}
