import SwiftUI
import SwiftData
import Photos
import Network

/// Long-press a page (Mihon): share, save to Photos, copy, or set it as the title's cover.
@MainActor
@Observable
final class PageActions {
    static let shared = PageActions()
    /// Short confirmation shown over the reader.
    private(set) var toast: String?
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    func show(_ text: String) {
        toast = text
        toastTask?.cancel()
        toastTask = Task { try? await Task.sleep(for: .seconds(1.6)); if !Task.isCancelled { toast = nil } }
    }

    func save(_ image: UIImage) {
        Task {
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else { show("Allow Photos access in Settings"); return }
            do {
                try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.creationRequestForAsset(from: image) }
                show("Saved to Photos")
            } catch { show("Couldn't save") }
        }
    }

    func copy(_ image: UIImage) {
        UIPasteboard.general.image = image
        show("Copied")
    }

    /// The top of the page in the cover's shape (a whole webtoon strip would be a sliver), saved as the custom cover.
    func setCover(_ image: UIImage, mangaKey: String) {
        let context = ManakoApp.sharedContainer.mainContext
        guard let m = MangaRepository.manga(key: mangaKey, context: context), let cg = image.cgImage else { return }
        let h = min(cg.height, Int(CGFloat(cg.width) / Theme.coverAspect))
        guard let top = cg.cropping(to: CGRect(x: 0, y: 0, width: cg.width, height: h)),
              let jpg = UIImage(cgImage: top).jpegData(compressionQuality: 0.9) else { return }
        // A new name each time, so cached copies of the old one aren't shown.
        let name = "\(DownloadStore.hash(mangaKey))-\(Int(Date().timeIntervalSince1970)).jpg"
        do {
            try jpg.write(to: Manga.customCoverDir.appendingPathComponent(name), options: .atomic)
            if let old = m.customCover { try? FileManager.default.removeItem(at: Manga.customCoverDir.appendingPathComponent(old)) }
            m.customCover = name
            try? context.save()
            show("Cover set")
        } catch { show("Couldn't set cover") }
    }
}

extension View {
    /// The long-press menu for a reader page.
    func pageActions(_ image: UIImage?, mangaKey: String?) -> some View {
        contextMenu {
            if let image {
                ShareLink(item: Image(uiImage: image), preview: SharePreview("Page", image: Image(uiImage: image)))
                Button("Save to Photos", systemImage: "square.and.arrow.down") { PageActions.shared.save(image) }
                Button("Copy", systemImage: "doc.on.doc") { PageActions.shared.copy(image) }
                if let mangaKey {
                    Button("Set as cover", systemImage: "photo.artframe") { PageActions.shared.setCover(image, mangaKey: mangaKey) }
                }
            }
        } preview: {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: 320, maxHeight: 520)
            }
        }
    }
}

private struct ReaderMangaKey: EnvironmentKey { static let defaultValue: String? = nil }
extension EnvironmentValues {
    /// The title the reader shows (page actions: set as cover).
    var readerMangaKey: String? {
        get { self[ReaderMangaKey.self] }
        set { self[ReaderMangaKey.self] = newValue }
    }
}

/// Download ahead and delete after reading (Mihon's reader download settings).
@MainActor
enum ReadingDownloads {
    static let aheadKey = "downloadAhead"
    static let wifiOnlyKey = "downloadAheadWifiOnly"
    static let deleteAfterReadKey = "deleteAfterRead"

    /// Queues the next unread chapters after `current` (library titles only; not on mobile data unless allowed).
    static func downloadAhead(after current: Chapter, ordered: [Chapter]) {
        let n = UserDefaults.standard.integer(forKey: aheadKey)
        guard n > 0, current.manga?.inLibrary == true, let i = ordered.firstIndex(where: { $0 === current }) else { return }
        let wifiOnly = UserDefaults.standard.object(forKey: wifiOnlyKey) as? Bool ?? true
        if wifiOnly && Network.shared.expensive { return }
        let next = ordered[(i + 1)...].filter { !$0.read && $0.downloadedAt == nil }.prefix(n)
        if !next.isEmpty { DownloadManager.shared.enqueue(Array(next)) }
    }

    /// Deletes the downloads of chapters finished in this reader session (not bookmarked ones), when the reader
    /// closes: deleting while open could pull pages from under the strip.
    static let deleteManualKey = "deleteAfterManualRead"
    static let deleteBookmarkedKey = "deleteBookmarked"
    static let deleteExcludedKey = "deleteExcludedCategories"

    /// `manual`: chapters marked read by hand on the title page (Mihon's "After manually marked as read").
    static func deleteRead(_ chapters: [Chapter], manual: Bool = false) {
        let d = UserDefaults.standard
        guard d.bool(forKey: manual ? deleteManualKey : deleteAfterReadKey) else { return }
        let allowBookmarked = d.bool(forKey: deleteBookmarkedKey)
        let excluded = Set((d.string(forKey: deleteExcludedKey) ?? "").split(separator: ",").map(String.init))
        for ch in chapters where ch.read && (allowBookmarked || !ch.bookmark) && ch.downloadedAt != nil {
            if !excluded.isEmpty, let m = ch.manga, !excluded.isDisjoint(with: categories(of: m)) { continue }
            DownloadManager.shared.delete(ch)
        }
    }

    /// The title's categories (a merged-in source uses the title it belongs to).
    private static func categories(of m: Manga) -> [String] {
        guard let root = m.mergedInto, let ctx = m.modelContext,
              let r = try? ctx.fetch(FetchDescriptor<Manga>(predicate: #Predicate { $0.key == root })).first else { return m.categoryIDs }
        return r.categoryIDs
    }

    /// Whether the current connection is cellular / hotspot.
    nonisolated final class Network: @unchecked Sendable {
        static let shared = Network()
        private let monitor = NWPathMonitor()
        private(set) var expensive = false
        init() {
            monitor.pathUpdateHandler = { @Sendable [weak self] p in self?.expensive = p.isExpensive || p.isConstrained }
            monitor.start(queue: DispatchQueue(label: "manako.network"))
        }
    }
}
