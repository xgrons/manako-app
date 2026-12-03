import CoreGraphics
import CoreML
import Foundation

/// Redraws the artwork under text that sits on art, screentone or a busy bubble (plan §2.5 tier 3), where
/// `TextEraser` can't fill with a colour and the reader used to cover the text with an opaque plate.
///
/// Model: Big-LaMa fine-tuned on manga/anime (`Resources/Models/NOTICE.md`), fixed 512×512 input, fp16.
/// Each text box is inpainted inside a square window of surrounding art (LaMa needs context), scaled to 512;
/// only the box itself is taken from the result, feathered at its edge, and returned as an `ErasePatch`.
///
/// Compute units are pinned to CPU+GPU: on the Neural Engine the fp16 graph returned garbage for some inputs
/// (mean error 108/255 against PyTorch on one of eight test crops; the GPU stayed under 1/255).
nonisolated final class TextInpainter: @unchecked Sendable {
    static let shared = TextInpainter()
    /// Compiled model location, for tools that don't run from the app bundle (Tools/EraserBench).
    nonisolated(unsafe) static var modelURLOverride: URL?

    struct Job: Sendable {
        var id: Int
        /// Text box in page pixels (top-left origin).
        var box: CGRect
    }

    struct Output: @unchecked Sendable {
        /// Region the patch covers, in page pixels.
        var rect: CGRect
        var patch: CGImage
        /// Mean colour of the redrawn region (0…1 RGB), for choosing the text colour.
        var background: [Double]
        /// The redrawn region is textured (art, screentone): typeset with an outline so the text stays readable.
        var busy: Bool
    }

    private let side = 512
    /// Grown box that is erased: boxes are often a few pixels tight, and LaMa handles a loose mask well.
    static let grow: CGFloat = 6
    static let feather = 3
    /// Luminance std-dev (0…255, at model resolution) above which the redrawn region counts as busy.
    static let busyStdDev = 14.0
    private var model: MLModel?
    private let lock = NSLock()

    private func loadModel() throws -> MLModel {
        lock.lock(); defer { lock.unlock() }
        if let model { return model }
        guard let url = Self.modelURLOverride ?? Bundle.main.url(forResource: "MangaInpainter", withExtension: "mlmodelc") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .cpuAndGPU
        let m = try MLModel(contentsOf: url, configuration: cfg)
        model = m
        return m
    }

    /// Frees the model (a few hundred MB while loaded); it reloads on the next page that needs it.
    func unload() { lock.lock(); model = nil; lock.unlock() }

    /// Inpaints every job it can; a job missing from the result keeps the plate fallback.
    func inpaint(_ image: CGImage, jobs: [Job]) -> [Int: Output] {
        guard !jobs.isEmpty, let model = try? loadModel() else { return [:] }
        let page = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        var pending = jobs.compactMap { j -> (Job, CGRect)? in
            let r = j.box.insetBy(dx: -Self.grow, dy: -Self.grow).integral.intersection(page)
            return r.width >= 8 && r.height >= 8 ? (j, r) : nil
        }
        // Biggest first, so a large box's window can take the small ones next to it in the same pass.
        pending.sort { $0.1.width * $0.1.height > $1.1.width * $1.1.height }
        var out: [Int: Output] = [:]
        while let (job, rect) = pending.first {
            pending.removeFirst()
            guard let window = Self.window(for: rect, page: page) else { continue }
            var group = [(job, rect)]
            let inner = window.insetBy(dx: 12, dy: 12)
            pending.removeAll { other in
                guard inner.contains(other.1) else { return false }
                group.append(other); return true
            }
            guard let results = try? run(model, image: image, window: window, group: group) else { continue }
            for (id, o) in results { out[id] = o }
        }
        return out
    }

    /// Square of context around the box: ≥ 384 px and ≥ 1.7× the box, inside the page. Nil when the box is too
    /// big for the model to see enough around it at 512 px.
    static func window(for rect: CGRect, page: CGRect) -> CGRect? {
        let longest = max(rect.width, rect.height)
        let limit = min(page.width, page.height, 1024)
        guard longest + 24 <= limit else { return nil }
        let s = min(max(384, longest * 1.7), limit).rounded(.down)
        let x = min(max(0, rect.midX - s / 2), page.width - s).rounded(.down)
        let y = min(max(0, rect.midY - s / 2), page.height - s).rounded(.down)
        return CGRect(x: x, y: y, width: s, height: s)
    }

    private func run(_ model: MLModel, image: CGImage, window: CGRect, group: [(Job, CGRect)]) throws -> [Int: Output] {
        let n = side, plane = n * n
        guard let crop = image.cropping(to: window) else { return [:] }
        var rgba = [UInt8](repeating: 0, count: plane * 4)
        guard let ctx = CGContext(data: &rgba, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return [:] }
        ctx.interpolationQuality = .high
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: n, height: n))   // buffer row 0 = top of the window

        // Mask at model resolution: 1 inside every box of the group.
        let k = CGFloat(n) / window.width
        var mask = [Bool](repeating: false, count: plane)
        for (_, r) in group {
            let x0 = max(0, Int(((r.minX - window.minX) * k).rounded(.down))), x1 = min(n, Int(((r.maxX - window.minX) * k).rounded(.up)))
            let y0 = max(0, Int(((r.minY - window.minY) * k).rounded(.down))), y1 = min(n, Int(((r.maxY - window.minY) * k).rounded(.up)))
            guard x0 < x1, y0 < y1 else { continue }
            for y in y0..<y1 { for x in x0..<x1 { mask[y * n + x] = true } }
        }

        let img = try MLMultiArray(shape: [1, 3, NSNumber(value: n), NSNumber(value: n)], dataType: .float16)
        let msk = try MLMultiArray(shape: [1, 1, NSNumber(value: n), NSNumber(value: n)], dataType: .float16)
        img.withUnsafeMutableBufferPointer(ofType: Float16.self) { p, _ in
            for i in 0..<plane {
                p[i] = Float16(Float(rgba[i * 4]) / 255)
                p[plane + i] = Float16(Float(rgba[i * 4 + 1]) / 255)
                p[2 * plane + i] = Float16(Float(rgba[i * 4 + 2]) / 255)
            }
        }
        msk.withUnsafeMutableBufferPointer(ofType: Float16.self) { p, _ in for i in 0..<plane { p[i] = mask[i] ? 1 : 0 } }
        let result = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: [
            "image": MLFeatureValue(multiArray: img), "mask": MLFeatureValue(multiArray: msk)]))
        guard let o = result.featureValue(for: "output")?.multiArrayValue, o.shape.count == 4 else { return [:] }

        // Model output → RGBA at model resolution (strides: the buffer isn't always contiguous).
        let st = o.strides.map(\.intValue)
        var filled = [UInt8](repeating: 255, count: plane * 4)
        var bad = false
        func store(_ read: (Int) -> Float) {
            for y in 0..<n { for x in 0..<n {
                let at = y * st[2] + x * st[3], i = (y * n + x) * 4
                for c in 0..<3 {
                    let v = read(c * st[1] + at)
                    if v.isNaN { bad = true }
                    filled[i + c] = UInt8(max(0, min(255, (v * 255).rounded())))
                }
            } }
        }
        switch o.dataType {
        case .float16: o.withUnsafeBufferPointer(ofType: Float16.self) { p in store { Float(p[$0]) } }
        case .float32: o.withUnsafeBufferPointer(ofType: Float32.self) { p in store { p[$0] } }
        default: return [:]
        }
        guard !bad else { return [:] }

        // Back to page resolution.
        let s = Int(window.width)
        guard let small = filled.withUnsafeMutableBytes({ buf -> CGImage? in
            CGContext(data: buf.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
        }) else { return [:] }
        var up = [UInt8](repeating: 0, count: s * s * 4)
        guard let upCtx = CGContext(data: &up, width: s, height: s, bitsPerComponent: 8, bytesPerRow: s * 4,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return [:] }
        upCtx.interpolationQuality = .high
        upCtx.draw(small, in: CGRect(x: 0, y: 0, width: s, height: s))

        var outputs: [Int: Output] = [:]
        for (job, r) in group {
            let w = Int(r.width), h = Int(r.height), ox = Int(r.minX - window.minX), oy = Int(r.minY - window.minY)
            guard w > 0, h > 0, ox >= 0, oy >= 0, ox + w <= s, oy + h <= s, let orig = image.cropping(to: r) else { continue }
            var px = [UInt8](repeating: 0, count: w * h * 4)
            guard let pc = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { continue }
            pc.draw(orig, in: CGRect(x: 0, y: 0, width: w, height: h))
            // Redrawn pixels, blended into the original over the outermost pixels so no seam shows.
            for y in 0..<h { for x in 0..<w {
                let d = min(x, y, w - 1 - x, h - 1 - y)
                let a = d >= Self.feather ? 256 : (d + 1) * 256 / (Self.feather + 1)
                let i = (y * w + x) * 4, j = ((oy + y) * s + ox + x) * 4
                for c in 0..<3 { px[i + c] = UInt8((Int(up[j + c]) * a + Int(px[i + c]) * (256 - a)) >> 8) }
            } }
            guard let patch = pc.makeImage() else { continue }

            // Colour and texture of the redrawn region, measured at model resolution (already low-passed, so
            // fine screentone dots don't count as texture but hatching and art do).
            // Middle 60 % only: the box of bubble text often reaches the bubble's outline and the art beyond it.
            let ix = CGFloat(w) * 0.2, iy = CGFloat(h) * 0.2
            let x0 = max(0, Int(((CGFloat(ox) + ix) * k).rounded(.up))), x1 = min(n, Int(((CGFloat(ox + w) - ix) * k).rounded(.down)))
            let y0 = max(0, Int(((CGFloat(oy) + iy) * k).rounded(.up))), y1 = min(n, Int(((CGFloat(oy + h) - iy) * k).rounded(.down)))
            var sr = 0.0, sg = 0.0, sb = 0.0, sl = 0.0, sl2 = 0.0, count = 0.0
            if x0 < x1, y0 < y1 {
                for y in y0..<y1 { for x in x0..<x1 {
                    let i = (y * n + x) * 4
                    let r = Double(filled[i]), g = Double(filled[i + 1]), b = Double(filled[i + 2])
                    let l = 0.299 * r + 0.587 * g + 0.114 * b
                    sr += r; sg += g; sb += b; sl += l; sl2 += l * l; count += 1
                } }
            }
            let cnt = max(count, 1), mean = sl / cnt
            let std = max(0, sl2 / cnt - mean * mean).squareRoot()
            outputs[job.id] = Output(rect: r, patch: patch,
                                     background: count == 0 ? [1, 1, 1] : [sr / cnt / 255, sg / cnt / 255, sb / cnt / 255],
                                     busy: std > Self.busyStdDev)
        }
        return outputs
    }
}
