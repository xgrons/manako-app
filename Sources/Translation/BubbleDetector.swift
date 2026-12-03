import CoreML
import CoreGraphics
import Foundation

/// Comic text & bubble detector (RT-DETR-v2, Core ML fp16). Classes: 0 bubble, 1 text_bubble, 2 text_free.
/// Input: 640×640 RGB scaled to 0…1 (no mean/std), output: 300 queries of logits + normalised cx,cy,w,h.
nonisolated final class BubbleDetector: @unchecked Sendable {
    enum Label: Int, Sendable { case bubble = 0, textBubble = 1, textFree = 2 }

    struct Detection: Sendable {
        var rect: CGRect      // in the input image's pixel coordinates (top-left origin)
        var score: Double
        var label: Label
    }

    static let shared = BubbleDetector()
    private let side = 640
    private var model: MLModel?
    private let lock = NSLock()

    private func loadModel() throws -> MLModel {
        lock.lock(); defer { lock.unlock() }
        if let model { return model }
        guard let url = Bundle.main.url(forResource: "ComicTextDetector", withExtension: "mlmodelc") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .all
        let m = try MLModel(contentsOf: url, configuration: cfg)
        model = m
        return m
    }

    func detect(_ image: CGImage, threshold: Double = 0.4) throws -> [Detection] {
        let model = try loadModel()
        let input = try makeInput(image)
        let provider = try MLDictionaryFeatureProvider(dictionary: ["pixel_values": MLFeatureValue(multiArray: input)])
        let out = try model.prediction(from: provider)
        guard let logits = out.featureValue(for: "logits")?.multiArrayValue,
              let boxes = out.featureValue(for: "pred_boxes")?.multiArrayValue else { return [] }

        let w = Double(image.width), h = Double(image.height)
        let n = logits.shape[1].intValue, classes = logits.shape[2].intValue
        var dets: [Detection] = []
        for q in 0..<n {
            var best = -Double.infinity, label = 0
            for c in 0..<classes {
                let v = logits[[0, q, c] as [NSNumber]].doubleValue
                if v > best { best = v; label = c }
            }
            let score = 1 / (1 + exp(-best))
            guard score >= threshold, let l = Label(rawValue: label) else { continue }
            let cx = boxes[[0, q, 0] as [NSNumber]].doubleValue, cy = boxes[[0, q, 1] as [NSNumber]].doubleValue
            let bw = boxes[[0, q, 2] as [NSNumber]].doubleValue, bh = boxes[[0, q, 3] as [NSNumber]].doubleValue
            let r = CGRect(x: (cx - bw / 2) * w, y: (cy - bh / 2) * h, width: bw * w, height: bh * h)
                .intersection(CGRect(x: 0, y: 0, width: w, height: h))
            if !r.isNull && r.width > 4 && r.height > 4 { dets.append(Detection(rect: r, score: score, label: l)) }
        }
        return dets
    }

    /// Resize to 640×640 RGB and pack as [1,3,640,640] fp16 in 0…1.
    private func makeInput(_ image: CGImage) throws -> MLMultiArray {
        let s = side
        var rgba = [UInt8](repeating: 0, count: s * s * 4)
        guard let ctx = CGContext(data: &rgba, width: s, height: s, bitsPerComponent: 8, bytesPerRow: s * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw CocoaError(.featureUnsupported) }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: s, height: s))
        let arr = try MLMultiArray(shape: [1, 3, NSNumber(value: s), NSNumber(value: s)], dataType: .float16)
        let plane = s * s
        arr.withUnsafeMutableBufferPointer(ofType: Float16.self) { ptr, _ in
            for i in 0..<plane {
                ptr[i] = Float16(Float(rgba[i * 4]) / 255)
                ptr[plane + i] = Float16(Float(rgba[i * 4 + 1]) / 255)
                ptr[2 * plane + i] = Float16(Float(rgba[i * 4 + 2]) / 255)
            }
        }
        return arr
    }
}
