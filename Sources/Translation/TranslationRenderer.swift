import UIKit

/// Draws translations into a copy of the page bitmap (used by the paged reader, where the page lives in a
/// UIKit zoom view, so a SwiftUI overlay wouldn't zoom with it). Same look as `TranslationOverlay`:
/// a plate in the sampled background colour and centred right-to-left text, fitted to the plate.
nonisolated enum TranslationRenderer {
    static func render(_ image: UIImage, analysis: PageAnalysis) -> UIImage {
        let items = analysis.items.filter { $0.translation != nil }
        guard !items.isEmpty else { return image }
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = image.scale
        fmt.opaque = true
        // Analysis coordinates are in the analysed CGImage's pixels; map to the UIImage's point size.
        let sx = image.size.width / max(analysis.imageSize.width, 1)
        let sy = image.size.height / max(analysis.imageSize.height, 1)
        return UIGraphicsImageRenderer(size: image.size, format: fmt).image { ctx in
            image.draw(at: .zero)
            // Two passes: every patch/plate first, then every text, so one bubble's patch never covers a
            // neighbour's translation where joined bubbles overlap.
            func region(_ it: PageTextItem) -> Typesetter.Region {
                let region = Typesetter.region(for: it, erased: analysis.patches[it.id] != nil)
                return Typesetter.Region(rect: CGRect(x: region.rect.minX * sx, y: region.rect.minY * sy,
                                                      width: region.rect.width * sx, height: region.rect.height * sy), round: region.round)
            }
            for it in items {
                let r = CGRect(x: it.plate.minX * sx, y: it.plate.minY * sy, width: it.plate.width * sx, height: it.plate.height * sy)
                if let p = analysis.patches[it.id] {
                    UIImage(cgImage: p.image).draw(in: CGRect(x: p.rect.minX * sx, y: p.rect.minY * sy,
                                                              width: p.rect.width * sx, height: p.rect.height * sy))
                } else if !it.layoutPlate {
                    let bg = UIColor(red: it.background[0], green: it.background[1], blue: it.background[2], alpha: 1)
                    bg.setFill()
                    UIBezierPath(roundedRect: r, cornerRadius: min(r.width, r.height) * 0.18).fill()
                }
                if it.layoutPlate, let l = it.layout {
                    // Box enlarged to fit a long translation: plate in the box colour.
                    let lr = CGRect(x: l.minX * sx, y: l.minY * sy, width: l.width * sx, height: l.height * sy)
                    UIColor(red: it.background[0], green: it.background[1], blue: it.background[2], alpha: 1).setFill()
                    UIBezierPath(roundedRect: lr, cornerRadius: min(lr.width, lr.height) * 0.08).fill()
                }
            }
            for it in items {
                let patch = analysis.patches[it.id]
                let maxSize = analysis.fontSizes[it.id].map { $0 * sx } ?? image.size.width * 0.045
                Typesetter.draw(it.translation!, in: region(it), role: Typesetter.role(for: it, erased: patch != nil),
                                background: it.background, onArt: patch?.onArt ?? false, maxSize: maxSize)
            }
            _ = ctx
        }
    }

    /// Largest font size (binary search) at which the wrapped text fits the box; then vertically centred.
    static func drawFitted(_ text: String, in box: CGRect, color: UIColor) {
        guard box.width > 4, box.height > 4 else { return }
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.baseWritingDirection = .rightToLeft
        para.lineBreakMode = .byWordWrapping
        para.lineHeightMultiple = 0.95
        func attrs(_ size: CGFloat) -> [NSAttributedString.Key: Any] {
            [.font: UIFont.systemFont(ofSize: size, weight: .semibold), .foregroundColor: color, .paragraphStyle: para]
        }
        func height(_ size: CGFloat) -> CGFloat {
            (text as NSString).boundingRect(with: CGSize(width: box.width, height: .greatestFiniteMagnitude),
                                            options: [.usesLineFragmentOrigin, .usesFontLeading],
                                            attributes: attrs(size), context: nil).height
        }
        var lo: CGFloat = 6, hi: CGFloat = max(8, min(box.height * 0.6, 64))
        for _ in 0..<12 {
            let mid = (lo + hi) / 2
            if height(mid) <= box.height { lo = mid } else { hi = mid }
        }
        let h = height(lo)
        let rect = CGRect(x: box.minX, y: box.midY - h / 2, width: box.width, height: h)
        (text as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs(lo), context: nil)
    }
}
