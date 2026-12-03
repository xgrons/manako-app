import Foundation
import SwiftData

/// Bridges source results into SwiftData.
@MainActor
enum MangaRepository {
    static func source(id: String, context: ModelContext) -> InstalledSource? {
        try? SourceStore.shared.fetch(id: id, context: context)
    }

    static func manga(key: String, context: ModelContext) -> Manga? {
        try? context.fetch(FetchDescriptor<Manga>(predicate: #Predicate { $0.key == key })).first
    }

    /// Find or create the local record for a browsed title.
    static func upsert(sourceId: String, url: String, title: String, cover: String?, memo: String? = nil, context: ModelContext) -> Manga {
        let key = Manga.makeKey(sourceId: sourceId, url: url)
        if let m = manga(key: key, context: context) {
            if m.coverURL == nil { m.coverURL = cover }
            if let memo { m.memo = memo }
            return m
        }
        let m = Manga(sourceId: sourceId, url: url, title: title, coverURL: cover)
        m.memo = memo
        context.insert(m)
        return m
    }

    /// Fetch details + chapters from the source and merge them in.
    /// Returns the number of chapters that weren't known before.
    @discardableResult
    /// `details: false` = chapters only (library updates, like Mihon): title, cover and description stay as they are.
    static func refresh(_ manga: Manga, details: Bool = true, keepTitle: Bool = false, save: Bool = true, context: ModelContext) async throws -> Int {
        guard let src = source(id: manga.sourceId, context: context) else { throw SourceError.notInstalled(manga.sourceId) }
        let (det, chs) = try await SourceRouter.update(src, url: manga.url, title: manga.title, memo: manga.memo, details: details, context: context)
        if let d = det {
            if let memo = d.memo { manga.memo = memo }
            if let c = d.cover { manga.coverURL = c }
            manga.genres = d.genres
            // Edited by hand (Edit info): keep the owner's text.
            if !manga.infoEdited {
                if !keepTitle, let t = d.title, !t.isEmpty { manga.title = t }
                manga.author = d.author; manga.artist = d.artist
                manga.summary = d.description; manga.status = d.status
            }
        }

        let known = Dictionary(manga.chapters.map { ($0.url, $0) }, uniquingKeysWith: { a, _ in a })
        var added = 0
        for (i, c) in chs.enumerated() {
            if let existing = known[c.url] {
                if existing.sourceOrder != i { existing.sourceOrder = i }
                // Only write what changed: dirtying every chapter made each save rewrite the whole list.
                if existing.name != c.name { existing.name = c.name }
                if existing.number != c.number { existing.number = c.number }
                if existing.uploadDate != c.date { existing.uploadDate = c.date }
                if existing.scanlator != c.scanlator { existing.scanlator = c.scanlator }
                if existing.memo != c.memo { existing.memo = c.memo }
            } else {
                let ch = Chapter(manga: manga, url: c.url, name: c.name, number: c.number, uploadDate: c.date, scanlator: c.scanlator)
                ch.memo = c.memo
                ch.sourceOrder = i
                context.insert(ch)
                added += 1
            }
        }
        manga.lastUpdateCheck = .now
        manga.updateSchedule()
        if save { try? context.save() }
        return manga.chapters.count == added ? 0 : added   // first fetch isn't "new"
    }

    /// Moves a title to another source (Mihon's migration): fetches the new entry's chapters, marks every chapter up to
    /// the highest chapter read on the old source as read, carries over the in-progress page and the per-series
    /// settings, and takes the old entry's place in the library.
    @discardableResult
    static func migrate(_ old: Manga, to src: InstalledSource, item: SMangaItem, copyProgress: Bool, removeOld: Bool,
                        context: ModelContext) async throws -> Manga {
        let new = upsert(sourceId: src.id, url: item.url, title: item.title, cover: item.cover, memo: item.memo, context: context)
        try await refresh(new, context: context)
        moveProgress(from: old, to: new, copyProgress: copyProgress, removeOld: removeOld, context: context)
        return new
    }

    /// The part of migration after the new entry's chapters are known (also: the duplicate warning's "move here").
    static func moveProgress(from old: Manga, to new: Manga, copyProgress: Bool, removeOld: Bool, context: ModelContext) {
        if copyProgress {
            let read = old.chapters.filter(\.read).compactMap(\.number)
            if let highest = read.max() {
                for ch in new.chapters where (ch.number ?? .infinity) <= highest { ch.read = true }
            }
            // The chapter being read on the old source, matched by number.
            if let current = old.chapters.filter({ !$0.read && $0.lastPageRead > 0 }).max(by: { ($0.lastRead ?? .distantPast) < ($1.lastRead ?? .distantPast) }),
               let n = current.number, let match = new.chapters.first(where: { $0.number == n }) {
                match.lastPageRead = current.lastPageRead
                if let d = current.lastRead { match.touch(d) }
            }
        }
        new.readingMode = new.readingMode ?? old.readingMode
        new.sourceLanguage = new.sourceLanguage ?? old.sourceLanguage
        if old.inLibrary || !removeOld {
            new.inLibrary = true
            new.dateAdded = old.dateAdded ?? .now
        }
        if removeOld { old.inLibrary = false; old.dateAdded = nil }
        new.categoryIDs = new.categoryIDs.isEmpty ? old.categoryIDs : new.categoryIDs
        try? context.save()
    }

    /// Merge sources: adds `item` on `src` to `root` as another source of the same title. Its chapters fill the
    /// numbers `root`'s sources are missing; it's updated with the library but not listed on its own.
    @discardableResult
    static func merge(_ root: Manga, with src: InstalledSource, item: SMangaItem, context: ModelContext) async throws -> Manga {
        let other = upsert(sourceId: src.id, url: item.url, title: item.title, cover: item.cover, memo: item.memo, context: context)
        guard other.key != root.key else { return other }
        try await refresh(other, save: false, context: context)
        attach(other, to: root, context: context)
        return other
    }

    /// Makes `other` (chapters already loaded) a merged source of `root`.
    static func attach(_ other: Manga, to root: Manga, context: ModelContext) {
        guard other.key != root.key else { return }
        // A title that had its own merged sources brings them along.
        let carried = other.mergedKeys
        other.mergedKeys = []
        for k in [other.key] + carried where k != root.key && !root.mergedKeys.contains(k) {
            root.mergedKeys.append(k)
            if let m = manga(key: k, context: context) { m.mergedInto = root.key; m.inLibrary = root.inLibrary; if m.dateAdded == nil { m.dateAdded = .now } }
        }
        try? context.save()
    }

    /// Takes a merged-in source back out (it's no longer in the library on its own).
    static func unmerge(_ key: String, from root: Manga, context: ModelContext) {
        root.mergedKeys.removeAll { $0 == key }
        if let m = manga(key: key, context: context) { m.mergedInto = nil; m.inLibrary = false; m.dateAdded = nil }
        try? context.save()
    }

    static func toggleLibrary(_ manga: Manga, context: ModelContext) {
        manga.inLibrary.toggle()
        manga.dateAdded = manga.inLibrary ? .now : nil
        // Merged-in sources follow the title (they're updated with the library).
        for m in manga.mergedTitles { m.inLibrary = manga.inLibrary; m.dateAdded = manga.dateAdded }
        // New library titles go into the chosen default category (Settings → Library), if it still exists.
        if manga.inLibrary, manga.categoryIDs.isEmpty,
           let def = UserDefaults.standard.string(forKey: SettingsKeys.defaultCategory), !def.isEmpty,
           ((try? context.fetch(FetchDescriptor<MangaCategory>(predicate: #Predicate { $0.id == def }))) ?? []).isEmpty == false {
            manga.categoryIDs = [def]
        }
        try? context.save()
    }
}
