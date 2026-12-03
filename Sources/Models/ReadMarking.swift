import Foundation
import SwiftData

/// Marking chapters read with Mihon's "Mark duplicate read chapter as read": the other releases of the same
/// number (other translation groups, merged sources) are marked read with it.
@MainActor
enum ReadMarking {
    static func markRead(_ ch: Chapter) {
        ch.read = true
        guard UserDefaults.standard.object(forKey: SettingsKeys.markDuplicatesRead) as? Bool ?? true,
              let n = ch.number, n >= 0, let m = ch.manga else { return }
        for other in siblings(of: m) where other !== ch && other.number == n && !other.read { other.read = true }
    }

    /// Every chapter of the title, its merged sources and the title it's merged into.
    static func siblings(of m: Manga) -> [Chapter] {
        var titles = [m] + m.mergedTitles
        if let root = m.mergedInto, let ctx = m.modelContext,
           let r = try? ctx.fetch(FetchDescriptor<Manga>(predicate: #Predicate { $0.key == root })).first {
            titles += [r] + r.mergedTitles.filter { $0 !== m }
        }
        return titles.flatMap(\.chapters)
    }
}
