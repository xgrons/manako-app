import CoreGraphics
import CoreML
import Foundation

/// Japanese manga text recognition (kha-white/manga-ocr-base: ViT encoder + 2-layer BERT decoder, Apache-2.0).
/// Reads one text box at a time, vertical or horizontal, ignoring furigana. Vision's recogniser misread most
/// vertical manga lines (46 real boxes: about half came out garbled); this model read nearly all of them.
///
/// Models (`Tools/convert_manga_ocr.py`): encoder 224×224 RGB 0…1 → hidden [1,197,768] (8-bit weights; 44/46
/// boxes identical to fp16), decoder ids [1,96] + hidden → logits [1,96,6144] (fp16; 8-bit broke it). Greedy
/// decoding: on the test boxes it differed from the reference beam search only on garbage/English boxes.
nonisolated final class MangaOCR: @unchecked Sendable {
    static let shared = MangaOCR()
    /// Compiled model directory, for tools that don't run from the app bundle.
    nonisolated(unsafe) static var modelDirOverride: URL?

    private let side = 224, maxTokens = 96
    private let start: Int32 = 2, end = 3
    private var encoder: MLModel?
    private var decoder: MLModel?
    private var vocab: [String] = []
    private let lock = NSLock()

    private func load() throws -> (MLModel, MLModel, [String]) {
        lock.lock(); defer { lock.unlock() }
        if let encoder, let decoder { return (encoder, decoder, vocab) }
        func url(_ name: String, _ ext: String) -> URL? {
            if let dir = Self.modelDirOverride { return dir.appendingPathComponent("\(name).\(ext)") }
            return Bundle.main.url(forResource: name, withExtension: ext)
        }
        guard let e = url("MangaOCREncoder", "mlmodelc"), let d = url("MangaOCRDecoder", "mlmodelc"),
              let v = url("MangaOCRVocab", "txt") else { throw CocoaError(.fileNoSuchFile) }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .all
        let enc = try MLModel(contentsOf: e, configuration: cfg), dec = try MLModel(contentsOf: d, configuration: cfg)
        let words = try String(contentsOf: v, encoding: .utf8).components(separatedBy: "\n")
        encoder = enc; decoder = dec; vocab = words
        return (enc, dec, words)
    }

    /// Frees both models (about 200 MB loaded); they reload on the next Japanese page.
    func unload() { lock.lock(); encoder = nil; decoder = nil; lock.unlock() }

    /// Text in `box` (page pixels, top-left origin), or nil when the model is unavailable or reads nothing.
    func recognize(_ image: CGImage, box: CGRect) -> String? {
        let r = box.insetBy(dx: -4, dy: -4).integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard r.width >= 8, r.height >= 8, let crop = image.cropping(to: r), let (enc, dec, vocab) = try? load() else { return nil }

        // Grey, stretched to 224×224 (the model's processor resizes without keeping the aspect ratio).
        let n = side
        var grey = [UInt8](repeating: 255, count: n * n)
        guard let ctx = CGContext(data: &grey, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: n, height: n))
        guard let pixels = try? MLMultiArray(shape: [1, 3, NSNumber(value: n), NSNumber(value: n)], dataType: .float16) else { return nil }
        let plane = n * n
        pixels.withUnsafeMutableBufferPointer(ofType: Float16.self) { p, _ in
            for i in 0..<plane { let v = Float16(Float(grey[i]) / 255); p[i] = v; p[plane + i] = v; p[2 * plane + i] = v }
        }
        guard let encoded = try? enc.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(multiArray: pixels)])),
              let hidden = encoded.featureValue(for: "hidden"),
              let ids = try? MLMultiArray(shape: [1, NSNumber(value: maxTokens)], dataType: .int32) else { return nil }

        ids.withUnsafeMutableBufferPointer(ofType: Int32.self) { p, _ in for i in 0..<maxTokens { p[i] = 0 }; p[0] = start }
        var out: [Int] = []
        var k = 1
        while k < maxTokens {
            guard let res = try? dec.prediction(from: MLDictionaryFeatureProvider(dictionary: ["ids": MLFeatureValue(multiArray: ids), "hidden": hidden])),
                  let logits = res.featureValue(for: "logits")?.multiArrayValue, logits.shape.count == 3 else { return nil }
            let next = Self.argmax(logits, row: k - 1)
            if next == end { break }
            out.append(next)
            ids.withUnsafeMutableBufferPointer(ofType: Int32.self) { p, _ in p[k] = Int32(next) }
            k += 1
            // Greedy decoding can loop on one character ("!!!!!!…"); stop after a long run.
            if out.count >= 8, Set(out.suffix(8)).count == 1 { break }
        }
        let text = Self.clean(out.compactMap { $0 > 4 && $0 < vocab.count ? vocab[$0] : nil }.joined())
        return text.isEmpty ? nil : text
    }

    private static func argmax(_ a: MLMultiArray, row: Int) -> Int {
        let st = a.strides.map(\.intValue), v = a.shape[2].intValue, base = row * st[1]
        var best = 0
        switch a.dataType {
        case .float32:
            a.withUnsafeBufferPointer(ofType: Float32.self) { p in
                var m = -Float.infinity
                for i in 0..<v { let x = p[base + i * st[2]]; if x > m { m = x; best = i } }
            }
        case .float16:
            a.withUnsafeBufferPointer(ofType: Float16.self) { p in
                var m = -Float16.infinity
                for i in 0..<v { let x = p[base + i * st[2]]; if x > m { m = x; best = i } }
            }
        default: break
        }
        return best
    }

    /// Same clean-up as manga-ocr: no spaces, ellipses and dot runs as ASCII dots, long repeats cut to three.
    static func clean(_ s: String) -> String {
        var t = s.filter { !$0.isWhitespace }.replacingOccurrences(of: "…", with: "...")
        t = t.replacingOccurrences(of: #"[・.]{2,}"#, with: "...", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(.)\1{3,}"#, with: "$1$1$1", options: .regularExpression)
        return t
    }
}
