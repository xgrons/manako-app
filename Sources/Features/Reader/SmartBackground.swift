import SwiftUI
import UIKit

/// Smart reader background (TachiyomiSY): the colour of each page's edges, so the space around a page (paged
/// letterboxing, landscape margins, a webtoon page still loading) matches the art instead of flashing black.
@MainActor
@Observable
final class PageEdgeColors {
    static let shared = PageEdgeColors()

    struct Edges: Sendable, Equatable {
        /// All four edges (paged background).
        var frame: Color
        /// The bottom edge (what the next webtoon page continues from).
        var bottom: Color
    }

    /// Page key → colours. Views read one entry each, so a new page only redraws the views that show it.
    private(set) var edges: [String: Edges] = [:]

    func edges(_ key: String) -> Edges? { edges[key] }

    /// Worked out off the main thread from a tiny copy of the page.
    nonisolated static func compute(_ image: UIImage, key: String) {
        guard UserDefaults.standard.object(forKey: "smartBackground") as? Bool ?? true,
              let cg = image.cgImage else { return }
        Task.detached(priority: .utility) {
            guard let e = sample(cg) else { return }
            await MainActor.run {
                if PageEdgeColors.shared.edges.count > 400 { PageEdgeColors.shared.edges.removeAll() }
                PageEdgeColors.shared.edges[key] = e
            }
        }
    }

    /// Scales the page to 16×16 and averages its border cells (and the bottom row alone).
    nonisolated private static func sample(_ cg: CGImage) -> Edges? {
        let n = 16
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        // CGContext rows run bottom-up: row 0 of memory is the image's top.
        func avg(_ cells: [(Int, Int)]) -> Color {
            var r = 0, g = 0, b = 0
            for (x, y) in cells { let i = (y * n + x) * 4; r += Int(px[i]); g += Int(px[i + 1]); b += Int(px[i + 2]) }
            let c = Double(max(cells.count, 1)) * 255
            return Color(.sRGB, red: Double(r) / c, green: Double(g) / c, blue: Double(b) / c)
        }
        var border: [(Int, Int)] = []
        for i in 0..<n { border += [(i, 0), (i, n - 1), (0, i), (n - 1, i)] }
        let bottom = (0..<n).map { ($0, n - 1) }
        return Edges(frame: avg(border), bottom: avg(bottom))
    }
}
