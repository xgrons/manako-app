import Foundation

/// gzip (RFC 1952) around Foundation's raw-DEFLATE codec (`.zlib` in NSData is raw deflate, no zlib header).
nonisolated enum Gzip {
    static func isGzip(_ d: Data) -> Bool { d.count > 18 && d[d.startIndex] == 0x1F && d[d.startIndex + 1] == 0x8B }

    static func decompress(_ data: Data) throws -> Data {
        let d = [UInt8](data)
        guard isGzip(data), d[2] == 8 else { throw BackupError.corrupt("not gzip") }
        let flags = d[3]
        var i = 10
        if flags & 4 != 0 { i += 2 + Int(d[i]) | Int(d[i + 1]) << 8 }     // FEXTRA
        if flags & 8 != 0 { while i < d.count && d[i] != 0 { i += 1 }; i += 1 }   // FNAME
        if flags & 16 != 0 { while i < d.count && d[i] != 0 { i += 1 }; i += 1 }  // FCOMMENT
        if flags & 2 != 0 { i += 2 }                                           // FHCRC
        guard i < d.count - 8 else { throw BackupError.corrupt("gzip header") }
        let deflated = Data(d[i..<(d.count - 8)])
        return try (deflated as NSData).decompressed(using: .zlib) as Data
    }

    static func compress(_ data: Data) throws -> Data {
        let deflated = try (data as NSData).compressed(using: .zlib) as Data
        var out = Data([0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 0xFF])
        out.append(deflated)
        var crc = crc32(data), size = UInt32(truncatingIfNeeded: data.count)
        withUnsafeBytes(of: &crc) { out.append(contentsOf: $0) }     // little-endian on Apple platforms
        withUnsafeBytes(of: &size) { out.append(contentsOf: $0) }
        return out
    }

    private static let table: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFFFFFF
        for b in data { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFFFFFF
    }
}
