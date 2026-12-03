import Foundation
import CryptoKit

/// Files in Caches kept for a while (Mihon's ChapterCache: page lists 1 hour, page images 1 day). The age is the
/// file's modification date; old files are ignored on read and removed by `prune`.
nonisolated struct DiskCache: Sendable {
    let dir: URL
    let ttl: TimeInterval
    /// `prune` removes the oldest files above this.
    let maxBytes: Int

    static let pageLists = DiskCache(name: "pagelists", ttl: 3600, maxBytes: 20 << 20)
    static let pages = DiskCache(name: "pages", ttl: 86400, maxBytes: 600 << 20)

    init(name: String, ttl: TimeInterval, maxBytes: Int) {
        dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(name, isDirectory: true)
        self.ttl = ttl
        self.maxBytes = maxBytes
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private func file(_ key: String) -> URL {
        let h = SHA256.hash(data: Data(key.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent(h)
    }

    func data(_ key: String) -> Data? {
        let f = file(key)
        guard let date = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
              date.timeIntervalSinceNow > -ttl else { return nil }
        return try? Data(contentsOf: f)
    }

    func put(_ data: Data, _ key: String) {
        try? data.write(to: file(key), options: .atomic)
    }

    func remove(_ key: String) { try? FileManager.default.removeItem(at: file(key)) }

    /// Drops expired files, then the oldest until the folder fits `maxBytes`.
    func prune() {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys) else { return }
        var live: [(URL, Date, Int)] = []
        for f in files {
            let v = try? f.resourceValues(forKeys: Set(keys))
            let date = v?.contentModificationDate ?? .distantPast
            if date.timeIntervalSinceNow < -ttl { try? FileManager.default.removeItem(at: f) } else { live.append((f, date, v?.fileSize ?? 0)) }
        }
        var total = live.reduce(0) { $0 + $1.2 }
        for (f, _, size) in live.sorted(by: { $0.1 < $1.1 }) where total > maxBytes {
            try? FileManager.default.removeItem(at: f); total -= size
        }
    }

    /// At launch, in the background.
    static func pruneAll() {
        let wipe = UserDefaults.standard.bool(forKey: "clearCacheOnLaunch")
        Task.detached(priority: .background) {
            if wipe { pageLists.removeAll(); pages.removeAll() } else { pageLists.prune(); pages.prune() }
        }
    }

    func removeAll() {
        for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: f)
        }
    }
}
