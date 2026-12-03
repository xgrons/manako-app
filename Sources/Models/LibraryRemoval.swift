import SwiftUI
import SwiftData

/// Removing titles from the library (J2K): their downloads are deleted too, a few seconds later, and an Undo
/// banner puts everything back until then.
@MainActor
@Observable
final class LibraryRemoval {
    static let shared = LibraryRemoval()
    static let deleteKey = "deleteDownloadsOnRemove"

    /// Shown in the undo banner while non-nil.
    private(set) var pending: Pending?

    struct Pending: Identifiable {
        let id = UUID()
        let titles: [(manga: Manga, dateAdded: Date?)]
        let deletesDownloads: Bool
        var text: String {
            let what = titles.count == 1 ? "“\(titles[0].manga.title)”" : "\(titles.count) titles"
            return deletesDownloads ? "Removed \(what) and its downloads" : "Removed \(what)"
        }
    }

    @ObservationIgnored private var timer: Task<Void, Never>?

    func remove(_ titles: [Manga], context: ModelContext) {
        commit()   // an earlier removal still waiting: finish it first
        guard !titles.isEmpty else { return }
        let all = titles + titles.flatMap(\.mergedTitles)
        let saved = all.map { ($0, $0.dateAdded) }
        for m in all { m.inLibrary = false; m.dateAdded = nil }
        try? context.save()
        let deletes = UserDefaults.standard.object(forKey: Self.deleteKey) as? Bool ?? true
            && all.contains { m in m.chapters.contains { $0.downloadedAt != nil } }
        pending = Pending(titles: saved, deletesDownloads: deletes)
        timer = Task {
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { commit() }
        }
    }

    func undo(context: ModelContext) {
        timer?.cancel()
        guard let p = pending else { return }
        for (m, date) in p.titles { m.inLibrary = true; m.dateAdded = date ?? .now }
        try? context.save()
        pending = nil
    }

    /// Deletes the removed titles' downloads (unless they went back in the library meanwhile).
    private func commit() {
        timer?.cancel()
        guard let p = pending else { return }
        pending = nil
        guard p.deletesDownloads else { return }
        for (m, _) in p.titles where !m.inLibrary && m.chapters.contains(where: { $0.downloadedAt != nil }) {
            DownloadManager.shared.deleteAll(m)
        }
    }
}

/// The undo banner, above the tab bar.
struct LibraryRemovalBanner: View {
    @Environment(\.modelContext) private var context
    var body: some View {
        if let p = LibraryRemoval.shared.pending {
            HStack(spacing: 12) {
                Text(p.text).font(.subheadline).lineLimit(2)
                Spacer(minLength: 8)
                Button("Undo") { LibraryRemoval.shared.undo(context: context) }.fontWeight(.semibold)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(.regularMaterial, in: .rect(cornerRadius: 14))
            .padding(.horizontal, 12).padding(.bottom, 64)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .id(p.id)
        }
    }
}

/// Duplicate warning (Mihon): titles already in the library, from another source, with the same name.
@MainActor
enum DuplicateCheck {
    static func duplicates(of m: Manga, context: ModelContext) -> [Manga] {
        let name = AniList.normalized(m.title)
        guard !name.isEmpty else { return [] }
        let key = m.key
        let lib = (try? context.fetch(FetchDescriptor<Manga>(predicate: #Predicate { $0.inLibrary && $0.key != key }))) ?? []
        return lib.filter { other in
            other.mergedInto == nil && other.sourceId != m.sourceId && !other.mergedKeys.contains(key)
                && AniList.normalized(other.title) == name
        }
    }
}
