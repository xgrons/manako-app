import CoreGraphics
import Foundation

/// Splits a tall webtoon strip into detector-sized tiles without cutting speech bubbles (plan §2.3).
///
/// 1. Safe rows: a row is "flat" when the std-dev of its luminance is below `flatStdDev` (works on dark and
///    coloured gutters, not just white), and a *safe run* needs `minRunPx` consecutive flat rows so a plain
///    sky or wall inside a panel isn't mistaken for a gutter.
/// 2. Cut inside the nearest *strong* gutter (≥ `strongRunPx`) within ±`searchWindowPx` of the target height,
///    falling back to the nearest ≥ `minRunPx` run. Line gaps in borderless narration are short flat runs, so
///    preferring long runs keeps cuts out of text blocks (benchmark: spikes/TilerBench).
/// 3. No safe run in range: overlap-slice. The next tile starts `overlapPx` before the cut, and the overlap is
///    wider than the largest expected bubble so every bubble is whole in at least one tile.
///
/// Pure CoreGraphics + Foundation so the same file runs on device and in the Mac benchmark (spikes/TilerBench).
public nonisolated struct StripTiler: Sendable {
    public struct Config: Sendable {
        /// Target tile height as a multiple of the strip width (≈ 2.5 suits 640 px square detector inputs).
        public var targetAspect: CGFloat = 2.5
        public var searchWindowPx: Int = 600
        public var flatStdDev: Double = 3.0
        /// Consecutive flat rows needed for a cut (scaled from 800 px wide strips). Gaps between text lines in
        /// borderless narration are ~15–20 px, so anything shorter than this is never a cut candidate.
        public var minRunPx: Int = 24
        /// Runs at least this long are "strong" gutters and preferred over nearer, shorter runs.
        public var strongRunPx: Int = 48
        /// Overlap when no gutter is found, as a multiple of width (bubbles are rarely taller than ~0.6 w).
        public var overlapAspect: CGFloat = 0.75
        /// Width used for row statistics (speed); heights are kept at full resolution.
        public var analysisWidth: Int = 256
        public init() {}
    }

    public enum Edge: String, Sendable, Codable { case start, end, gutter, overlap }

    public struct Tile: Sendable, Codable, Equatable {
        /// Rows [y0, y1) in strip pixel coordinates.
        public var y0: Int
        public var y1: Int
        public var top: Edge
        public var bottom: Edge
        public var height: Int { y1 - y0 }
    }

    public var config: Config
    public init(config: Config = Config()) { self.config = config }

    // MARK: Row statistics

    /// Per-row luminance std-dev at full row resolution (columns sampled down to `analysisWidth`).
    public func rowStdDev(_ image: CGImage) -> [Double] {
        let h = image.height, w = image.width
        let aw = max(1, min(config.analysisWidth, w))
        guard let ctx = CGContext(data: nil, width: aw, height: h, bitsPerComponent: 8, bytesPerRow: aw,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return Array(repeating: 99, count: h) }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: aw, height: h))
        guard let data = ctx.data else { return Array(repeating: 99, count: h) }
        let px = data.bindMemory(to: UInt8.self, capacity: aw * h)
        var out = [Double](repeating: 0, count: h)
        // Skip the outermost columns: scanlation edges are often 1–2 px off-colour.
        let x0 = aw > 16 ? 2 : 0, x1 = aw > 16 ? aw - 2 : aw
        let n = Double(x1 - x0)
        for row in 0..<h {
            // CGContext's origin is bottom-left; row 0 of the buffer is the top of the image.
            let base = row * aw
            var s = 0.0, s2 = 0.0
            for x in x0..<x1 { let v = Double(px[base + x]); s += v; s2 += v * v }
            let mean = s / n
            out[row] = max(0, s2 / n - mean * mean).squareRoot()
        }
        return out
    }

    /// Safe runs as (start, end) row ranges, end exclusive.
    func minRunScaled(_ width: Int) -> Int { max(4, config.minRunPx * width / 800) }

    public func safeRuns(_ std: [Double], width: Int) -> [Range<Int>] {
        let minRun = minRunScaled(width)
        var runs: [Range<Int>] = []
        var start: Int?
        for (y, v) in std.enumerated() {
            if v < config.flatStdDev { if start == nil { start = y } }
            else if let s = start { if y - s >= minRun { runs.append(s..<y) }; start = nil }
        }
        if let s = start, std.count - s >= minRun { runs.append(s..<std.count) }
        return runs
    }

    // MARK: Tiling

    public func tiles(for image: CGImage) -> [Tile] {
        tiles(height: image.height, width: image.width, std: rowStdDev(image))
    }

    /// Core algorithm on precomputed row statistics (testable without images).
    public func tiles(height: Int, width: Int, std: [Double]) -> [Tile] {
        let target = max(64, Int(CGFloat(width) * config.targetAspect))
        if height <= Int(Double(target) * 1.25) { return [Tile(y0: 0, y1: height, top: .start, bottom: .end)] }
        let window = config.searchWindowPx * max(width, 1) / 800
        let overlap = Int(CGFloat(width) * config.overlapAspect)
        let minTile = target / 3
        let runs = safeRuns(std, width: width)

        var out: [Tile] = []
        var y = 0
        var topEdge: Edge = .start
        while y < height {
            let desired = y + target
            if desired >= height - minTile {
                out.append(Tile(y0: y, y1: height, top: topEdge, bottom: .end))
                break
            }
            // Leave a minimal tile on both sides of any cut.
            let lo = max(y + minTile, desired - window), hi = min(height - minTile, desired + window)
            let strong = max(minRunScaled(width) * 2, config.strongRunPx * width / 800)
            let margin = max(2, minRunScaled(width) / 3)
            var best: (cut: Int, dist: Int, strong: Bool)?
            for r in runs where r.upperBound - margin > lo && r.lowerBound + margin < hi {
                // Cut at the point of the run nearest `desired`, keeping a margin from the run's ends.
                let cut = min(max(desired, max(r.lowerBound + margin, lo)), min(r.upperBound - margin, hi))
                let d = abs(cut - desired)
                let isStrong = r.count >= strong
                if best == nil || (isStrong && !best!.strong) || (isStrong == best!.strong && d < best!.dist) {
                    best = (cut, d, isStrong)
                }
            }
            if let best {
                out.append(Tile(y0: y, y1: best.cut, top: topEdge, bottom: .gutter))
                y = best.cut; topEdge = .gutter
            } else {
                let cut = min(desired, height)
                out.append(Tile(y0: y, y1: cut, top: topEdge, bottom: .overlap))
                y = max(y + minTile, cut - overlap); topEdge = .overlap
            }
        }
        return out
    }
}

// MARK: - Merging detections from overlapping tiles

public nonisolated struct StripBox: Sendable, Codable, Equatable {
    public var rect: CGRect      // strip coordinates
    public var score: Double
    public var label: Int
    /// Tile index where the box is whole (seam rule: OCR/inpaint from this tile).
    public var tile: Int
    public init(rect: CGRect, score: Double, label: Int, tile: Int) {
        self.rect = rect; self.score = score; self.label = label; self.tile = tile
    }
}

public nonisolated enum StripMerge {
    /// Gutter cuts run through rows that are flat across the full width, so they never cross ink. They *can*
    /// fall between the lines of a text block (credits, borderless narration), splitting one box into two
    /// halves in adjacent tiles. Rejoin such halves: same label, one ends at the cut and the other starts there,
    /// and they overlap horizontally by at least half the narrower box.
    public static func stitchAcrossGutters(_ boxes: [StripBox], tiles: [StripTiler.Tile], slack: CGFloat = 24) -> [StripBox] {
        let cuts = tiles.filter { $0.bottom == .gutter }.map { CGFloat($0.y1) }
        guard !cuts.isEmpty else { return boxes }
        var out = boxes
        var merged = true
        while merged {
            merged = false
            outer: for i in out.indices {
                for j in out.indices where j != i {
                    let a = out[i], b = out[j]
                    guard a.label == b.label, a.rect.minY < b.rect.minY else { continue }
                    guard cuts.contains(where: { abs(a.rect.maxY - $0) <= slack && abs(b.rect.minY - $0) <= slack }) else { continue }
                    let xo = min(a.rect.maxX, b.rect.maxX) - max(a.rect.minX, b.rect.minX)
                    guard xo >= 0.5 * min(a.rect.width, b.rect.width) else { continue }
                    out[i] = StripBox(rect: a.rect.union(b.rect), score: max(a.score, b.score), label: a.label, tile: a.tile)
                    out.remove(at: j)
                    merged = true
                    break outer
                }
            }
        }
        return out
    }

    /// Intersection over the *smaller* area. A clipped copy of a bubble in an overlap is much smaller than
    /// the whole one, so IoU would report a low value; this measure reports ~1.
    public static func overlapOverSmaller(_ a: CGRect, _ b: CGRect) -> Double {
        let i = a.intersection(b)
        guard !i.isNull, i.width > 0, i.height > 0 else { return 0 }
        let small = min(a.width * a.height, b.width * b.height)
        return small > 0 ? Double(i.width * i.height / small) : 0
    }

    /// Larger boxes first; drop any box whose overlap-over-smaller with a kept box ≥ threshold.
    public static func dedupe(_ boxes: [StripBox], threshold: Double = 0.6) -> [StripBox] {
        var kept: [StripBox] = []
        for b in boxes.sorted(by: { $0.rect.width * $0.rect.height > $1.rect.width * $1.rect.height }) {
            if !kept.contains(where: { $0.label == b.label && overlapOverSmaller($0.rect, b.rect) >= threshold }) {
                kept.append(b)
            }
        }
        return kept
    }

    /// Reading order for horizontal (ko/en/zh) text: rows top-to-bottom with tolerance, then left-to-right.
    public static func readingOrder(_ boxes: [StripBox], rowTolerance: CGFloat = 40, rtl: Bool = false) -> [StripBox] {
        boxes.sorted { a, b in
            let ra = Int(a.rect.minY / rowTolerance), rb = Int(b.rect.minY / rowTolerance)
            if ra != rb { return ra < rb }
            return rtl ? a.rect.minX > b.rect.minX : a.rect.minX < b.rect.minX
        }
    }

    /// Detections in a tile's coordinates → strip coordinates, discarding boxes that touch an overlap edge
    /// (they're cut copies; the whole bubble lives in the neighbouring tile).
    public static func toStrip(_ rects: [(CGRect, Double, Int)], tile: StripTiler.Tile, tileIndex: Int, edgeSlack: CGFloat = 4) -> [StripBox] {
        rects.compactMap { r, score, label in
            let s = r.offsetBy(dx: 0, dy: CGFloat(tile.y0))
            if tile.top == .overlap && s.minY <= CGFloat(tile.y0) + edgeSlack { return nil }
            if tile.bottom == .overlap && s.maxY >= CGFloat(tile.y1) - edgeSlack { return nil }
            return StripBox(rect: s, score: score, label: label, tile: tileIndex)
        }
    }
}
