import Foundation
import SQLite3

/// Tachimanga's own backup (`.tmb`): zip { meta.json, contents.zip { tachimanga.db (SQLite, Suwayomi schema), prefs… } }.
/// Its free "Create Backup" — the Mihon-compatible export is a paid feature. Titles and chapters use the extensions'
/// own URLs, so they map 1:1 onto Mihon sources here.
nonisolated enum TachimangaBackup {
    static func isTMB(_ data: Data) -> Bool {
        guard data.starts(with: [0x50, 0x4B, 0x03, 0x04]), let z = try? ZipReader(data) else { return false }
        return z.entries.contains { $0.name == "contents.zip" }
    }

    static func decode(_ data: Data) throws -> BackupSnapshot {
        guard let inner = try ZipReader(data).read("contents.zip"),
              let db = try ZipReader(inner).read("tachimanga.db") else { throw BackupError.unknownFormat }
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("tachimanga-\(UUID().uuidString).db")
        try db.write(to: path)
        defer { try? FileManager.default.removeItem(at: path) }
        return try read(path.path)
    }

    static func read(_ path: String) throws -> BackupSnapshot {
        var h: OpaquePointer?
        guard sqlite3_open_v2(path, &h, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db = h else { throw BackupError.corrupt("database") }
        defer { sqlite3_close(db) }

        func rows(_ sql: String, _ each: (OpaquePointer) -> Void) throws {
            var st: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else {
                throw BackupError.corrupt(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(st) }
            while sqlite3_step(st) == SQLITE_ROW { each(st) }
        }
        func text(_ st: OpaquePointer, _ i: Int32) -> String? { sqlite3_column_text(st, i).map { String(cString: $0) } }
        func int(_ st: OpaquePointer, _ i: Int32) -> Int64 { sqlite3_column_int64(st, i) }
        func isNull(_ st: OpaquePointer, _ i: Int32) -> Bool { sqlite3_column_type(st, i) == SQLITE_NULL }
        func secs(_ v: Int64) -> Date? { v > 0 ? Date(timeIntervalSince1970: Double(v > 100_000_000_000 ? v / 1000 : v)) : nil }

        var s = BackupSnapshot()
        try rows("SELECT id, name FROM Source WHERE id <> 0") { st in s.sources.append(.init(id: String(int(st, 0)), name: text(st, 1) ?? "")) }

        // Library titles + any title with reading progress (like Mihon's backup). Local-source titles are skipped.
        var byID: [Int64: Int] = [:]
        try rows("""
            SELECT id, source, url, title, artist, author, description, genre, status, thumbnail_url, in_library, in_library_at, memo
            FROM Manga WHERE source <> 0 AND (in_library = 1 OR id IN (SELECT DISTINCT manga FROM Chapter WHERE read = 1 OR last_page_read > 0 OR last_read_at > 0))
            """) { st in
            let genres = (text(st, 7) ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let m = BackupSnapshot.Manga(sourceId: String(int(st, 1)), url: text(st, 2) ?? "", title: text(st, 3) ?? "",
                                         coverURL: text(st, 9), author: text(st, 5), artist: text(st, 4), summary: text(st, 6),
                                         status: Tachibk.statusNames[Int(int(st, 8))], genres: genres, inLibrary: int(st, 10) != 0,
                                         dateAdded: secs(int(st, 11)), memo: text(st, 12), chapters: [])
            byID[int(st, 0)] = s.manga.count
            s.manga.append(m)
        }
        // Chapters: all for library titles; only the ones with progress for history-only titles (keeps import small).
        try rows("""
            SELECT manga, url, name, date_upload, chapter_number, scanlator, read, last_page_read, last_read_at, fetched_at, page_count, memo, bookmark
            FROM Chapter ORDER BY manga, source_order DESC
            """) { st in
            guard let mi = byID[int(st, 0)] else { return }
            let read = int(st, 6) != 0, page = Int(int(st, 7)), lastRead = secs(int(st, 8))
            let bookmark = int(st, 12) != 0
            guard s.manga[mi].inLibrary || read || page > 0 || lastRead != nil || bookmark else { return }
            let n = isNull(st, 4) ? -1 : sqlite3_column_double(st, 4)
            s.manga[mi].chapters.append(.init(url: text(st, 1) ?? "", name: text(st, 2) ?? "", number: n >= 0 ? n : nil,
                                              uploadDate: secs(int(st, 3)), scanlator: text(st, 5).flatMap { $0.isEmpty ? nil : $0 },
                                              read: read, lastPageRead: page, pageCount: Int(int(st, 10)),
                                              lastRead: lastRead, dateFetched: secs(int(st, 9)) ?? .now, memo: text(st, 11),
                                              bookmark: bookmark ? true : nil))
        }
        // Categories (Suwayomi schema: Category id/name/sort, id 0 is its built-in Default; CategoryManga links).
        // Optional: older or empty databases may not have them.
        var catName: [Int64: String] = [:]
        try? rows("SELECT id, name, sort FROM Category WHERE id <> 0 ORDER BY sort") { st in
            let name = text(st, 1) ?? ""
            guard !name.isEmpty else { return }
            catName[int(st, 0)] = name
            s.categories = (s.categories ?? []) + [.init(name: name, order: Int(int(st, 2)))]
        }
        if !catName.isEmpty {
            try? rows("SELECT category, manga FROM CategoryManga") { st in
                guard let name = catName[int(st, 0)], let mi = byID[int(st, 1)] else { return }
                s.manga[mi].categories = (s.manga[mi].categories ?? []) + [name]
            }
        }
        return s
    }
}
