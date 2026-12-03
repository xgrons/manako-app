import Foundation
import CryptoKit

/// Per-series glossary: one `original = translation` pair per line (names, attack names, titles).
/// Apple Translation has no glossary API, so it's applied around it: before translating, an original term in the
/// source text is replaced by its translation (the translator leaves foreign-script words alone); after
/// translating, the same pairs fix wrong output too ("wrong Arabic = right Arabic").
nonisolated struct Glossary: Sendable, Hashable {
    let pairs: [(from: String, to: String)]
    /// Part of the translation cache key, so editing the glossary re-translates.
    let salt: String

    init?(_ text: String?) {
        guard let text else { return nil }
        var p: [(String, String)] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { continue }
            p.append((parts[0], parts[1]))
        }
        guard !p.isEmpty else { return nil }
        // Longest first, so "Sword King" wins over "King".
        pairs = p.sorted { $0.0.count > $1.0.count }
        salt = SHA256.hash(data: Data(pairs.map { "\($0.from)=\($0.to)" }.joined(separator: "\n").utf8))
            .prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func == (a: Glossary, b: Glossary) -> Bool { a.salt == b.salt }
    func hash(into h: inout Hasher) { h.combine(salt) }

    /// Source text with glossary terms swapped for their translations.
    func pre(_ text: String) -> String { apply(text) }
    /// Translated text with listed corrections applied.
    func post(_ text: String) -> String { apply(text) }

    private func apply(_ text: String) -> String {
        var t = text
        for (from, to) in pairs where t.range(of: from, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
            t = t.replacingOccurrences(of: from, with: to, options: [.caseInsensitive, .diacriticInsensitive])
        }
        return t
    }
}
