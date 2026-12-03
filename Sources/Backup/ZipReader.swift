import Foundation

/// Minimal ZIP reader (stored + deflate entries, zip64 sizes) for importing other apps' backups.
nonisolated struct ZipReader {
    struct Entry { var name: String; var method: UInt16; var compressed: Int; var size: Int; var localOffset: Int }
    let data: Data
    private(set) var entries: [Entry] = []

    init(_ data: Data) throws {
        self.data = data
        let b = [UInt8](data)
        func u16(_ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 }
        func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
        func u64(_ o: Int) -> Int { u32(o) | u32(o + 4) << 32 }
        // End of central directory (scan back over a possible comment).
        guard b.count >= 22, let eocd = stride(from: b.count - 22, through: max(0, b.count - 22 - 65_535), by: -1)
            .first(where: { u32($0) == 0x06054B50 }) else { throw BackupError.corrupt("zip directory") }
        var count = u16(eocd + 10), cdOffset = u32(eocd + 16)
        if (count == 0xFFFF || cdOffset == 0xFFFF_FFFF), eocd >= 20, u32(eocd - 20) == 0x07064B50 {   // zip64
            let z = u64(eocd - 20 + 8)
            if u32(z) == 0x06064B50 { count = u64(z + 32); cdOffset = u64(z + 48) }
        }
        var p = cdOffset
        for _ in 0..<count {
            guard p + 46 <= b.count, u32(p) == 0x02014B50 else { throw BackupError.corrupt("zip entry") }
            let method = UInt16(u16(p + 10))
            var comp = u32(p + 20), size = u32(p + 24)
            let nameLen = u16(p + 28), extraLen = u16(p + 30), commentLen = u16(p + 32)
            var local = u32(p + 42)
            let name = String(decoding: b[(p + 46)..<(p + 46 + nameLen)], as: UTF8.self)
            var e = p + 46 + nameLen
            let extraEnd = e + extraLen
            while e + 4 <= extraEnd {   // zip64 extended information
                let id = u16(e), len = u16(e + 2)
                if id == 1 {
                    var q = e + 4
                    if size == 0xFFFF_FFFF { size = u64(q); q += 8 }
                    if comp == 0xFFFF_FFFF { comp = u64(q); q += 8 }
                    if local == 0xFFFF_FFFF { local = u64(q) }
                }
                e += 4 + len
            }
            entries.append(Entry(name: name, method: method, compressed: comp, size: size, localOffset: local))
            p = extraEnd + commentLen
        }
    }

    func read(_ name: String) throws -> Data? {
        guard let e = entries.first(where: { $0.name == name }) else { return nil }
        return try read(e)
    }

    func read(_ e: Entry) throws -> Data {
        let o = e.localOffset
        let b = data
        func u16(_ o: Int) -> Int { Int(b[b.startIndex + o]) | Int(b[b.startIndex + o + 1]) << 8 }
        guard o + 30 <= b.count else { throw BackupError.corrupt("zip local header") }
        let start = o + 30 + u16(o + 26) + u16(o + 28)
        guard start + e.compressed <= b.count else { throw BackupError.corrupt("zip data") }
        let raw = b.subdata(in: (b.startIndex + start)..<(b.startIndex + start + e.compressed))
        switch e.method {
        case 0: return raw
        case 8: return try (raw as NSData).decompressed(using: .zlib) as Data
        default: throw BackupError.corrupt("zip method \(e.method)")
        }
    }
}
