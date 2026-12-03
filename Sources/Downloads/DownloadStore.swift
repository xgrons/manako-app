import CryptoKit
import Foundation

/// On-disk layout of downloaded chapters: Documents/downloads/<manga hash>/<chapter hash>/0001.jpg … + manifest.json.
/// Hashed names because chapter URLs aren't safe file names; the manifest keeps the readable titles.
nonisolated enum DownloadStore {
    struct Manifest: Codable {
        var manga: String
        var chapter: String
        var files: [String]
    }

    static var root: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func hash(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    static func mangaDir(_ mangaKey: String) -> URL { root.appendingPathComponent(hash(mangaKey), isDirectory: true) }
    static func chapterDir(mangaKey: String, chapterURL: String) -> URL {
        mangaDir(mangaKey).appendingPathComponent(hash(chapterURL), isDirectory: true)
    }

    /// Local pages of a downloaded chapter (file URLs), or nil if it isn't (fully) on disk.
    @MainActor static func pages(mangaKey: String, chapterURL: String) -> [SPage]? {
        let dir = chapterDir(mangaKey: mangaKey, chapterURL: chapterURL)
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("manifest.json")),
              let m = try? JSONDecoder().decode(Manifest.self, from: data), !m.files.isEmpty else { return nil }
        return m.files.enumerated().map { i, f in SPage(url: dir.appendingPathComponent(f).absoluteString, pageURL: nil, index: i) }
    }

    static func write(_ m: Manifest, to dir: URL) throws {
        try JSONEncoder().encode(m).write(to: dir.appendingPathComponent("manifest.json"), options: .atomic)
    }

    static func delete(mangaKey: String, chapterURL: String) {
        try? FileManager.default.removeItem(at: chapterDir(mangaKey: mangaKey, chapterURL: chapterURL))
    }

    static func deleteAll(mangaKey: String) { try? FileManager.default.removeItem(at: mangaDir(mangaKey)) }

    static func size(of url: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let f as URL in e { total += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return total
    }
}
