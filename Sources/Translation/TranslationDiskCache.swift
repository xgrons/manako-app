import Foundation
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

/// Translated pages on disk (Caches/translations), so a page is analysed and translated once, not again on every
/// visit. One folder per page: `page.json` (text items, translations, font sizes) and one PNG per erased patch.
/// Bump `version` when the pipeline's output changes so stale results are ignored.
nonisolated enum TranslationDiskCache {
    static let version = 14   // 3: light bubbles erased against the bubble colour, not inpainted
    /// Oldest pages are deleted past this size.
    static let maxBytes = 400 * 1024 * 1024

    static let directory: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("translations", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private static func folder(_ key: String, salt: String) -> URL {
        let h = SHA256.hash(data: Data("\(version)|\(salt)|\(key)".utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(h, isDirectory: true)
    }

    // MARK: Format

    private struct Item: Codable {
        var id: Int, rect: CGRect, plate: CGRect, kind: Int, source: String, sourceLanguage: String?
        var translation: String?, skipped: Bool, skipReason: String?, background: [Double]
        var bubble: CGRect?, bubbleRound: Bool
        var layout: CGRect? = nil
        var layoutPlate: Bool? = nil
    }
    private struct Patch: Codable { var id: Int, rect: CGRect, tier: Int, onArt: Bool }
    private struct Page: Codable {
        var imageSize: CGSize, items: [Item], patches: [Patch], fontSizes: [Int: Double]
        var eraseStats: [String: Double], timings: [String: Int]
    }

    // MARK: API

    static func load(_ key: String, salt: String = "") -> PageAnalysis? {
        let dir = folder(key, salt: salt)
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("page.json")),
              let p = try? JSONDecoder().decode(Page.self, from: data) else { return nil }
        var patches: [Int: ErasePatch] = [:]
        for pt in p.patches {
            let url = dir.appendingPathComponent("p\(pt.id).png") as CFURL
            guard let src = CGImageSourceCreateWithURL(url, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
                  let tier = TextEraser.Tier(rawValue: pt.tier) else { return nil }   // incomplete: treat as a miss
            patches[pt.id] = ErasePatch(rect: pt.rect, image: img, tier: tier, onArt: pt.onArt)
        }
        let items = p.items.map { i in
            PageTextItem(id: i.id, rect: i.rect, plate: i.plate, kind: BubbleDetector.Label(rawValue: i.kind) ?? .textBubble,
                         source: i.source, sourceLanguage: i.sourceLanguage, translation: i.translation, skipped: i.skipped,
                         skipReason: i.skipReason.flatMap(SkipReason.init(rawValue:)), background: i.background,
                         bubble: i.bubble, bubbleRound: i.bubbleRound, layout: i.layout, layoutPlate: i.layoutPlate ?? false)
        }
        // Touch so pruning keeps recently read pages.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: dir.path)
        var timings = p.timings; timings["cache"] = 1
        return PageAnalysis(items: items, patches: patches, eraseStats: p.eraseStats, imageSize: p.imageSize,
                            timings: timings, fontSizes: p.fontSizes.mapValues { CGFloat($0) })
    }

    static func save(_ a: PageAnalysis, key: String, salt: String = "") {
        let dir = folder(key, salt: salt)
        let fm = FileManager.default
        try? fm.removeItem(at: dir)
        guard (try? fm.createDirectory(at: dir, withIntermediateDirectories: true)) != nil else { return }
        for (id, patch) in a.patches {
            let url = dir.appendingPathComponent("p\(id).png") as CFURL
            guard let dest = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(dest, patch.image, nil)
            guard CGImageDestinationFinalize(dest) else { try? fm.removeItem(at: dir); return }
        }
        let page = Page(
            imageSize: a.imageSize,
            items: a.items.map { i in
                Item(id: i.id, rect: i.rect, plate: i.plate, kind: i.kind.rawValue, source: i.source, sourceLanguage: i.sourceLanguage,
                     translation: i.translation, skipped: i.skipped, skipReason: i.skipReason?.rawValue, background: i.background,
                     bubble: i.bubble, bubbleRound: i.bubbleRound, layout: i.layout, layoutPlate: i.layoutPlate)
            },
            patches: a.patches.map { Patch(id: $0.key, rect: $0.value.rect, tier: $0.value.tier.rawValue, onArt: $0.value.onArt) },
            fontSizes: a.fontSizes.mapValues { Double($0) }, eraseStats: a.eraseStats, timings: a.timings)
        // Written last: a folder without page.json is never read.
        if let data = try? JSONEncoder().encode(page) { try? data.write(to: dir.appendingPathComponent("page.json"), options: .atomic) }
    }

    /// Deletes the least recently used pages past `maxBytes`. Run occasionally, off the main thread.
    static func prune() {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        var entries: [(url: URL, date: Date, bytes: Int)] = []
        var total = 0
        for d in dirs {
            let date = (try? d.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            var bytes = 0
            for f in (try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: [.fileSizeKey])) ?? [] {
                bytes += (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            }
            entries.append((d, date, bytes)); total += bytes
        }
        guard total > maxBytes else { return }
        for e in entries.sorted(by: { $0.date < $1.date }) {
            try? fm.removeItem(at: e.url); total -= e.bytes
            if total <= maxBytes * 8 / 10 { break }
        }
    }

    static func clear() {
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    static func sizeBytes() -> Int {
        let fm = FileManager.default
        var total = 0
        for case let f as URL in fm.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey]) ?? FileManager.DirectoryEnumerator() {
            total += (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        return total
    }
}
