import CoreGraphics
import CoreML
import Foundation

/// Korean line recogniser (PaddleOCR korean_PP-OCRv5_mobile_rec, Apache-2.0; 13 MB). Re-reads the Vision lines
/// Vision isn't sure of (confidence below 1.0): on 18 Korean webtoon pages Vision's meaning-changing misreads
/// (함께→하께, 직전→직선, 셔틀→셔들, stylised lines) all but one came with lower confidence, and this model read
/// them correctly. One line at a time: 48 px tall, width padded up to the next of 320/480/640/800 (one Core ML
/// package, four functions sharing weights; padding far past the text changed what the model read). CTC output.
/// Conversion: `Tools/korean_ocr` (paddle2onnx → constants folded → onnx2torch → coremltools, fp32).
nonisolated final class KoreanLineReader: @unchecked Sendable {
    static let shared = KoreanLineReader()
    private static let widths = [320, 480, 640, 800]
    private let height = 48
    private var models: [Int: MLModel] = [:]
    private var vocab: [String] = []
    private let lock = NSLock()

    private func load(width: Int) throws -> (MLModel, [String]) {
        lock.lock(); defer { lock.unlock() }
        if vocab.isEmpty {
            guard let v = Bundle.main.url(forResource: "KoreanOCRVocab", withExtension: "txt") else { throw CocoaError(.fileNoSuchFile) }
            vocab = try String(contentsOf: v, encoding: .utf8).components(separatedBy: "\n")
        }
        if let m = models[width] { return (m, vocab) }
        guard let url = Bundle.main.url(forResource: "KoreanOCR", withExtension: "mlmodelc") else { throw CocoaError(.fileNoSuchFile) }
        let cfg = MLModelConfiguration()
        cfg.functionName = "w\(width)"
        cfg.computeUnits = .all
        let m = try MLModel(contentsOf: url, configuration: cfg)
        models[width] = m
        return (m, vocab)
    }

    /// Frees the loaded widths; they reload on the next Korean page that needs them.
    func unload() { lock.lock(); models.removeAll(); lock.unlock() }

    /// Text of one line at `rect` (page pixels, top-left origin), or nil.
    func recognize(_ image: CGImage, line rect: CGRect) -> String? { read(image, line: rect, against: nil)?.text }

    struct Reading { var text: String; var score: Double; var otherScore: Double? }

    /// The model's reading of the line and its CTC log-likelihood; with `other`, also the log-likelihood of that
    /// text (Vision's reading) under the same output, so the caller can keep Vision unless the model's reading is
    /// clearly more likely. Spaces are left out of both scores (the two readers space differently).
    func read(_ image: CGImage, line rect: CGRect, against other: String?) -> Reading? {
        let r = rect.insetBy(dx: -2, dy: -2).integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard r.width >= 4, r.height >= 4, let crop = image.cropping(to: r) else { return nil }
        let need = Int((CGFloat(height) * r.width / r.height).rounded())
        let W = Self.widths.first { $0 >= need } ?? Self.widths.last!
        let nw = max(1, min(W, need))
        guard let (model, vocab) = try? load(width: W) else { return nil }

        // Line resized to 48 px tall, RGBA buffer (row 0 = top).
        var px = [UInt8](repeating: 0, count: nw * height * 4)
        guard let ctx = CGContext(data: &px, width: nw, height: height, bitsPerComponent: 8, bytesPerRow: nw * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: nw, height: height))
        guard let x = try? MLMultiArray(shape: [1, 3, NSNumber(value: height), NSNumber(value: W)], dataType: .float32) else { return nil }
        let plane = height * W
        x.withUnsafeMutableBufferPointer(ofType: Float32.self) { p, _ in
            for i in 0..<(3 * plane) { p[i] = 0 }   // padding = 0 after normalising, as PaddleOCR pads
            for yy in 0..<height { for xx in 0..<nw {
                let s = (yy * nw + xx) * 4, d = yy * W + xx
                // BGR, (v / 255 − 0.5) / 0.5
                p[d] = Float32(px[s + 2]) / 127.5 - 1
                p[plane + d] = Float32(px[s + 1]) / 127.5 - 1
                p[2 * plane + d] = Float32(px[s]) / 127.5 - 1
            } }
        }
        guard let out = try? model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["x": MLFeatureValue(multiArray: x)])),
              let probs = out.featureValue(for: "probs")?.multiArrayValue, probs.shape.count == 3 else { return nil }
        let T = probs.shape[1].intValue, C = probs.shape[2].intValue, st = probs.strides.map(\.intValue)
        var text = "", prev = -1
        var logp = [[Double]](repeating: [], count: T)
        probs.withUnsafeBufferPointer(ofType: Float32.self) { p in
            for t in 0..<T {
                var best = 0, m = -Float32.infinity
                var row = [Double](repeating: 0, count: C)
                for c in 0..<C { let v = p[t * st[1] + c * st[2]]; row[c] = log(max(Double(v), 1e-12)); if v > m { m = v; best = c } }
                logp[t] = row
                if best != prev, best > 0, best - 1 < vocab.count { text += vocab[best - 1] }
                prev = best
            }
        }
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return nil }
        let index = indexMap()
        // Letters only: spacing and punctuation («...», «~») differ between the readers and shouldn't decide.
        func ids(_ s: String) -> [Int]? {
            var out: [Int] = []
            for ch in s where ch.isLetter || ch.isNumber { guard let i = index[String(ch)] else { return nil }; out.append(i) }
            return out.isEmpty ? nil : out
        }
        guard let mine = ids(t) else { return Reading(text: t, score: 0, otherScore: nil) }
        let skip = nonLetterIDs()
        let otherScore = other.flatMap(ids).map { Self.ctcLogLikelihood(logp, labels: $0, blank: 0, fillers: skip) }
        return Reading(text: t, score: Self.ctcLogLikelihood(logp, labels: mine, blank: 0, fillers: skip), otherScore: otherScore)
    }

    private var fillerCache: [Int]?
    /// Class ids of spaces and punctuation: in scoring they count like blanks.
    private func nonLetterIDs() -> [Int] {
        lock.lock(); defer { lock.unlock() }
        if let fillerCache { return fillerCache }
        let f = vocab.enumerated().filter { !$0.element.contains(where: { $0.isLetter || $0.isNumber }) }.map { $0.offset + 1 }
        fillerCache = f
        return f
    }

    private var indexCache: [String: Int]?
    private func indexMap() -> [String: Int] {
        lock.lock(); defer { lock.unlock() }
        if let indexCache { return indexCache }
        var m: [String: Int] = [:]
        for (i, v) in vocab.enumerated() where m[v] == nil { m[v] = i + 1 }
        indexCache = m
        return m
    }

    /// log P(labels | output) by the CTC forward algorithm, over letters only (spaces and punctuation count as
    /// blanks).
    static func ctcLogLikelihood(_ logp: [[Double]], labels: [Int], blank: Int, fillers: [Int]) -> Double {
        let T = logp.count, S = 2 * labels.count + 1
        guard T > 0 else { return -.infinity }
        func lse(_ a: Double, _ b: Double) -> Double {
            if a == -.infinity { return b }; if b == -.infinity { return a }
            let m = max(a, b); return m + log(exp(a - m) + exp(b - m))
        }
        // Blank, space or punctuation: all "no letter here".
        let blanks = (0..<T).map { t in fillers.reduce(logp[t][blank]) { lse($0, logp[t][$1]) } }
        func blankish(_ t: Int) -> Double { blanks[t] }
        var alpha = [Double](repeating: -.infinity, count: S)
        alpha[0] = blankish(0)
        if S > 1 { alpha[1] = logp[0][labels[0]] }
        for t in 1..<T {
            var next = [Double](repeating: -.infinity, count: S)
            for s in 0..<S {
                var a = alpha[s]
                if s > 0 { a = lse(a, alpha[s - 1]) }
                if s > 1, s % 2 == 1, labels[s / 2] != labels[(s - 2) / 2] { a = lse(a, alpha[s - 2]) }
                guard a > -.infinity else { continue }
                next[s] = a + (s % 2 == 0 ? blankish(t) : logp[t][labels[s / 2]])
            }
            alpha = next
        }
        return S > 1 ? lse(alpha[S - 1], alpha[S - 2]) : alpha[0]
    }
}
