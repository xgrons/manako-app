import SwiftUI
import UIKit

/// Cover-tinted title page (J2K, Komikku): the cover's main colour, for the page's backdrop and its tint.
enum CoverTint {
    static let key = "coverTint"
    private static var cache: [String: (backdrop: Color, accent: Color)] = [:]

    /// nil when turned off or the cover isn't loaded.
    @MainActor
    static func colors(cover: String?, referer: String?) async -> (backdrop: Color, accent: Color)? {
        guard UserDefaults.standard.object(forKey: key) as? Bool ?? true, let cover, let url = URL(string: cover) else { return nil }
        if let c = cache[cover] { return c }
        guard let img = try? await ImagePipeline.shared.image(url: url, referer: referer, maxPixel: 400), let cg = img.cgImage,
              let rgb = await Task.detached(priority: .utility, operation: { dominant(cg) }).value else { return nil }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        // Buttons and links need contrast in light and dark mode: a mid brightness, some saturation.
        let accent = Color(hue: h, saturation: max(s, 0.45), brightness: min(max(b, 0.55), 0.8))
        let result = (Color(red: rgb.0, green: rgb.1, blue: rgb.2), s < 0.12 ? Theme.accent : accent)
        cache[cover] = result
        return result
    }

    /// Average of a 12×12 copy, weighted towards saturated pixels (the art's colour, not its grey background).
    nonisolated private static func dominant(_ cg: CGImage) -> (CGFloat, CGFloat, CGFloat)? {
        let n = 12
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        var r = 0.0, g = 0.0, b = 0.0, w = 0.0
        for i in stride(from: 0, to: px.count, by: 4) {
            let R = Double(px[i]) / 255, G = Double(px[i + 1]) / 255, B = Double(px[i + 2]) / 255
            let mx = max(R, G, B), mn = min(R, G, B)
            let weight = 0.1 + (mx - mn) * 2   // saturation
            r += R * weight; g += G * weight; b += B * weight; w += weight
        }
        return (CGFloat(r / w), CGFloat(g / w), CGFloat(b / w))
    }
}
