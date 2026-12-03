import Foundation

/// Just enough protobuf (proto3 wire format) for Mihon's .tachibk backups: varints, 32/64-bit fixed, length-delimited.
nonisolated enum Proto {
    enum Value { case varint(UInt64), fixed64(UInt64), bytes(Data), fixed32(UInt32) }

    struct Reader {
        private let d: [UInt8]
        private var i = 0
        init(_ data: Data) { d = [UInt8](data) }

        /// All fields of the message, in order (repeated fields appear several times).
        mutating func fields() throws -> [(Int, Value)] {
            var out: [(Int, Value)] = []
            while i < d.count {
                let key = try varint()
                let field = Int(key >> 3)
                switch key & 7 {
                case 0: out.append((field, .varint(try varint())))
                case 1: out.append((field, .fixed64(try fixed(8))))
                case 2:
                    let n = Int(try varint())
                    guard n >= 0, i + n <= d.count else { throw BackupError.corrupt("bad length") }
                    out.append((field, .bytes(Data(d[i..<i + n])))); i += n
                case 5: out.append((field, .fixed32(UInt32(try fixed(4)))))
                default: throw BackupError.corrupt("wire type \(key & 7)")
                }
            }
            return out
        }

        /// A packed repeated varint field's contents.
        mutating func packedVarints() throws -> [UInt64] {
            var out: [UInt64] = []
            while i < d.count { out.append(try varint()) }
            return out
        }

        private mutating func varint() throws -> UInt64 {
            var r: UInt64 = 0, shift: UInt64 = 0
            while true {
                guard i < d.count, shift < 64 else { throw BackupError.corrupt("varint") }
                let b = d[i]; i += 1
                r |= UInt64(b & 0x7F) << shift
                if b & 0x80 == 0 { return r }
                shift += 7
            }
        }

        private mutating func fixed(_ n: Int) throws -> UInt64 {
            guard i + n <= d.count else { throw BackupError.corrupt("fixed") }
            var r: UInt64 = 0
            for k in 0..<n { r |= UInt64(d[i + k]) << (8 * UInt64(k)) }
            i += n
            return r
        }
    }

    struct Writer {
        private(set) var data = Data()
        private mutating func varint(_ v: UInt64) {
            var v = v
            while v >= 0x80 { data.append(UInt8(v & 0x7F) | 0x80); v >>= 7 }
            data.append(UInt8(v))
        }
        private mutating func key(_ field: Int, _ wire: UInt64) { varint(UInt64(field) << 3 | wire) }

        mutating func int(_ field: Int, _ v: Int64) { if v != 0 { key(field, 0); varint(UInt64(bitPattern: v)) } }
        /// Written even when 0 (repeated values where 0 means something, e.g. category order 0).
        mutating func intAlways(_ field: Int, _ v: Int64) { key(field, 0); varint(UInt64(bitPattern: v)) }
        mutating func bool(_ field: Int, _ v: Bool, always: Bool = false) { if v || always { key(field, 0); varint(v ? 1 : 0) } }
        mutating func float(_ field: Int, _ v: Float) {
            guard v != 0 else { return }
            key(field, 5)
            let b = v.bitPattern
            for k in 0..<4 { data.append(UInt8((b >> (8 * UInt32(k))) & 0xFF)) }
        }
        mutating func string(_ field: Int, _ s: String?) { if let s, !s.isEmpty { bytes(field, Data(s.utf8)) } }
        mutating func bytes(_ field: Int, _ b: Data) { key(field, 2); varint(UInt64(b.count)); data.append(b) }
        mutating func message(_ field: Int, _ w: Writer) { bytes(field, w.data) }
    }
}

extension Proto.Value {
    nonisolated var int: Int64 { if case .varint(let v) = self { Int64(bitPattern: v) } else if case .fixed64(let v) = self { Int64(bitPattern: v) } else { 0 } }
    nonisolated var bool: Bool { int != 0 }
    nonisolated var data: Data { if case .bytes(let d) = self { d } else { Data() } }
    nonisolated var string: String { String(decoding: data, as: UTF8.self) }
    nonisolated var float: Float { if case .fixed32(let v) = self { Float(bitPattern: v) } else { Float(int) } }
}
