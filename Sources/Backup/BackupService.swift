import CommonCrypto
import CryptoKit
import Foundation
import Security
import SwiftData

@MainActor
enum BackupService {
    // MARK: Capture / restore

    /// Settings worth carrying to a new install (not caches, queues or debug switches).
    static let settingKeys = [SettingsKeys.layoutDirection, SettingsKeys.theme, SettingsKeys.translationTarget, SettingsKeys.autoTranslate,
                              SettingsKeys.libraryColumns, SettingsKeys.librarySort, SettingsKeys.libraryUnreadOnly, SettingsKeys.downloadedOnly,
                              SettingsKeys.libFilterDownloaded, SettingsKeys.libFilterUnread, SettingsKeys.libFilterStarted, SettingsKeys.libFilterBookmarked,
                              SettingsKeys.libFilterCompleted, SettingsKeys.librarySortAscending, SettingsKeys.libraryDisplay, SettingsKeys.libBadgeUnread,
                              SettingsKeys.libBadgeDownloaded, SettingsKeys.libBadgeLanguage, SettingsKeys.libShowTabs, SettingsKeys.libShowTabCounts,
                              SettingsKeys.libContinueButton, SettingsKeys.defaultCategory, SettingsKeys.translationService, SettingsKeys.sourceLanguages, SourceLanguages.searchOrderKey, SettingsKeys.showNSFW,
                              SettingsKeys.defaultReadingMode, SettingsKeys.keepScreenOn, SettingsKeys.continuousChapters, SettingsKeys.autoscrollSpeed, SettingsKeys.smartBackground,
                              SettingsKeys.skipReadChapters, SettingsKeys.skipDuplicateChapters, SettingsKeys.markDuplicatesRead,
                              SettingsKeys.showPageNumber, SettingsKeys.webtoonSidePadding, SettingsKeys.relativeDates,
                              SettingsKeys.swipeLeftAction, SettingsKeys.swipeRightAction, SettingsKeys.hideInLibrary,
                              SettingsKeys.updateDetails, SettingsKeys.updateTitles, SettingsKeys.clearCacheOnLaunch,
                              ReadingDownloads.deleteManualKey, ReadingDownloads.deleteBookmarkedKey, ReadingDownloads.deleteExcludedKey,
                              AppLock.requireKey, AppLock.afterKey, AppLock.secureKey, AppDate.dateKey, AppDate.timeKey, LibraryRemoval.deleteKey, CoverTint.key, DownloadManager.sourcesKey, DownloadManager.pagesKey,
                              LibraryUpdater.alertsKey, LibraryUpdater.autoDownloadKey,
                              ReadingDownloads.aheadKey, ReadingDownloads.wifiOnlyKey, ReadingDownloads.deleteAfterReadKey, LibraryUpdater.skipCompletedKey,
                              LibraryUpdater.smartUpdateKey, LibraryUpdater.skipUnreadKey, LibraryUpdater.skipNotStartedKey]

    /// Library titles plus anything with reading history.
    static func capture(_ context: ModelContext) throws -> BackupSnapshot {
        var s = BackupSnapshot()
        let cats = try context.fetch(FetchDescriptor<MangaCategory>(sortBy: [SortDescriptor(\.order)]))
        let catName = Dictionary(uniqueKeysWithValues: cats.map { ($0.id, $0.name) })
        s.categories = cats.map { .init(name: $0.name, order: $0.order) }
        let all = try context.fetch(FetchDescriptor<Manga>())
        for m in all where m.inLibrary || m.chapters.contains(where: { $0.lastRead != nil || $0.read }) {
            s.manga.append(.init(sourceId: m.sourceId, url: m.url, title: m.title, coverURL: m.coverURL, author: m.author,
                                 artist: m.artist, summary: m.summary, status: m.status, genres: m.genres, inLibrary: m.inLibrary,
                                 dateAdded: m.dateAdded, lastUpdateCheck: m.lastUpdateCheck, sourceLanguage: m.sourceLanguage,
                                 memo: m.memo, readingMode: m.readingMode, scanlatorPref: m.scanlatorPref, glossary: m.glossary,
                                 chapters: m.chapters.map { c in
                                     .init(url: c.url, name: c.name, number: c.number, uploadDate: c.uploadDate, scanlator: c.scanlator,
                                           read: c.read, lastPageRead: c.lastPageRead, pageCount: c.pageCount, lastRead: c.lastRead,
                                           dateFetched: c.dateFetched, memo: c.memo, bookmark: c.bookmark ? true : nil)
                                 }, categories: m.categoryIDs.compactMap { catName[$0] },
                                 mergedKeys: m.mergedKeys.isEmpty ? nil : m.mergedKeys, mergedInto: m.mergedInto))
        }
        let used = Set(s.manga.map(\.sourceId))
        s.sources = try context.fetch(FetchDescriptor<InstalledSource>()).filter { used.contains($0.id) }.map { .init(id: $0.id, name: $0.name) }
        s.repos = ExtensionManager.shared.repos.map(\.url)
        var dict: [String: Any] = [:]
        for k in settingKeys { if let v = UserDefaults.standard.object(forKey: k) { dict[k] = v } }
        s.settings = try? PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
        return s
    }

    struct RestoreResult { var added = 0, merged = 0, chapters = 0; var missingSources: [BackupSnapshot.Source] = [] }

    /// Merge into the library: never deletes; read state only moves forward (read stays read, furthest page wins).
    static func restore(_ s: BackupSnapshot, into context: ModelContext, applySettings: Bool = true) throws -> RestoreResult {
        var r = RestoreResult()
        // Categories by name: existing ones are reused, missing ones added after them in the backup's order.
        var cats = Dictionary(try context.fetch(FetchDescriptor<MangaCategory>()).map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        var nextOrder = (cats.values.map(\.order).max() ?? -1) + 1
        for c in (s.categories ?? []).sorted(by: { $0.order < $1.order }) where cats[c.name.lowercased()] == nil {
            let n = MangaCategory(name: c.name, order: nextOrder); nextOrder += 1
            context.insert(n); cats[c.name.lowercased()] = n
        }
        let existing = Dictionary(try context.fetch(FetchDescriptor<Manga>()).map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        for b in s.manga {
            let key = Manga.makeKey(sourceId: b.sourceId, url: b.url)
            let m: Manga
            if let e = existing[key] { m = e; r.merged += 1 } else {
                m = Manga(sourceId: b.sourceId, url: b.url, title: b.title, coverURL: b.coverURL)
                context.insert(m); r.added += 1
            }
            if m.coverURL == nil { m.coverURL = b.coverURL }
            m.author = m.author ?? b.author; m.artist = m.artist ?? b.artist; m.summary = m.summary ?? b.summary
            m.status = m.status ?? b.status; if m.genres.isEmpty { m.genres = b.genres }
            if b.inLibrary { m.inLibrary = true; m.dateAdded = m.dateAdded ?? b.dateAdded ?? .now }
            m.sourceLanguage = m.sourceLanguage ?? b.sourceLanguage; m.memo = m.memo ?? b.memo
            m.readingMode = m.readingMode ?? b.readingMode; m.scanlatorPref = m.scanlatorPref ?? b.scanlatorPref
            m.glossary = m.glossary ?? b.glossary
            if m.mergedKeys.isEmpty, let k = b.mergedKeys { m.mergedKeys = k }
            m.mergedInto = m.mergedInto ?? b.mergedInto
            for name in b.categories ?? [] {
                if let c = cats[name.lowercased()], !m.categoryIDs.contains(c.id) { m.categoryIDs.append(c.id) }
            }
            let known = Dictionary(m.chapters.map { ($0.url, $0) }, uniquingKeysWith: { a, _ in a })
            for bc in b.chapters {
                let c: Chapter
                if let k = known[bc.url] { c = k } else {
                    c = Chapter(manga: m, url: bc.url, name: bc.name, number: bc.number, uploadDate: bc.uploadDate, scanlator: bc.scanlator)
                    c.dateFetched = bc.dateFetched; c.memo = bc.memo
                    context.insert(c); r.chapters += 1
                }
                c.read = c.read || bc.read
                c.bookmark = c.bookmark || (bc.bookmark ?? false)
                c.lastPageRead = max(c.lastPageRead, bc.lastPageRead)
                c.pageCount = max(c.pageCount, bc.pageCount)
                if let d = bc.lastRead, d > (c.lastRead ?? .distantPast) { c.touch(d) }
            }
        }
        try context.save()
        let installed = Set(try context.fetch(FetchDescriptor<InstalledSource>()).map(\.id))
        let needed = Set(s.manga.map(\.sourceId)).subtracting(installed)
        let available = ExtensionManager.shared.available
        r.missingSources = needed.map { id in
            if let named = s.sources.first(where: { $0.id == id }), named.name != id { return named }
            return .init(id: id, name: available.first { $0.sourceIDs.contains(id) }?.displayName ?? "Unknown source \(id.suffix(4))")
        }.sorted { $0.name < $1.name }
        if applySettings, let data = s.settings,
           let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            for (k, v) in dict where settingKeys.contains(k) { UserDefaults.standard.set(v, forKey: k) }
        }
        return r
    }

    // MARK: Manako format: "MNKB" 1 | flags | [salt(16) | AES-GCM combined] or gzip(JSON)

    nonisolated private static let magic = Data("MNKB".utf8)

    static func encodeNative(_ s: BackupSnapshot, password: String?) throws -> Data {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .millisecondsSince1970
        let gz = try Gzip.compress(try enc.encode(s))
        var out = magic; out.append(1)
        guard let password, !password.isEmpty else { out.append(0); out.append(gz); return out }
        let salt = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        let sealed = try AES.GCM.seal(gz, using: key(password, salt: salt))
        out.append(1); out.append(salt); out.append(sealed.combined!)
        return out
    }

    nonisolated static func isEncrypted(_ data: Data) -> Bool { data.starts(with: magic) && data.count > 6 && data[data.startIndex + 5] == 1 }

    nonisolated static func decodeOffMain(_ data: Data, password: String?) throws -> BackupSnapshot { try decode(data, password: password) }

    nonisolated static func decode(_ data: Data, password: String?) throws -> BackupSnapshot {
        if data.starts(with: magic) {
            let body = data.dropFirst(6)
            let gz: Data
            if isEncrypted(data) {
                guard let password, !password.isEmpty else { throw BackupError.needsPassword }
                guard body.count > 16 else { throw BackupError.corrupt("short") }
                let salt = Data(body.prefix(16))
                do { gz = try AES.GCM.open(try AES.GCM.SealedBox(combined: Data(body.dropFirst(16))), using: key(password, salt: salt)) }
                catch { throw BackupError.wrongPassword }
            } else { gz = Data(body) }
            let dec = JSONDecoder(); dec.dateDecodingStrategy = .millisecondsSince1970
            return try dec.decode(BackupSnapshot.self, from: try Gzip.decompress(gz))
        }
        if TachimangaBackup.isTMB(data) { return try TachimangaBackup.decode(data) }
        // Mihon / Tachiyomi: gzip'd protobuf (sometimes plain protobuf).
        let raw = Gzip.isGzip(data) ? try Gzip.decompress(data) : data
        return try Tachibk.decode(raw)
    }

    /// PBKDF2-SHA256, 210 000 rounds (OWASP 2023) → AES-256 key.
    nonisolated private static func key(_ password: String, salt: Data) -> SymmetricKey {
        var out = [UInt8](repeating: 0, count: 32)
        let pw = Array(password.utf8)
        salt.withUnsafeBytes { s in
            _ = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pw.map { CChar(bitPattern: $0) }, pw.count,
                                     s.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 210_000, &out, out.count)
        }
        return SymmetricKey(data: out)
    }

    /// After installing extensions: which of the restore's sources are still missing.
    static func recheck(_ r: RestoreResult, context: ModelContext) -> RestoreResult {
        var r = r
        let installed = Set(((try? context.fetch(FetchDescriptor<InstalledSource>())) ?? []).map(\.id))
        r.missingSources.removeAll { installed.contains($0.id) }
        return r
    }

    /// Extensions (from the added repos) that provide the given missing sources.
    static func extensionsFor(_ missing: [BackupSnapshot.Source]) -> [RepoExtension] {
        let ids = Set(missing.map(\.id))
        var seen = Set<String>()
        return ExtensionManager.shared.available.filter { ext in
            !ext.sourceIDs.filter(ids.contains).isEmpty && seen.insert(ext.pkg).inserted
        }
    }

    // MARK: Files

    static var backupDir: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Backups", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func fileName(tachibk: Bool) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HH-mm"
        return "manako_\(f.string(from: .now)).\(tachibk ? "tachibk" : "manako")"
    }

    /// Daily automatic backup into Documents/Backups (visible in the Files app), keeping the newest 7.
    static func autoBackupIfDue(_ context: ModelContext) {
        let last = UserDefaults.standard.double(forKey: "lastAutoBackup")
        guard Date().timeIntervalSince1970 - last > 24 * 3600 else { return }
        guard let s = try? capture(context), !s.manga.isEmpty,
              let data = try? encodeNative(s, password: Keychain.backupPassword) else { return }
        let url = backupDir.appendingPathComponent("auto_" + fileName(tachibk: false))
        guard (try? data.write(to: url, options: .atomic)) != nil else { return }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "lastAutoBackup")
        let autos = ((try? FileManager.default.contentsOfDirectory(at: backupDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("auto_") }.sorted { $0.lastPathComponent > $1.lastPathComponent }
        for old in autos.dropFirst(7) { try? FileManager.default.removeItem(at: old) }
    }
}

/// Backup password in the Keychain (this device only), used for automatic and manual encrypted backups.
nonisolated enum Keychain {
    private static var query: [String: Any] { [kSecClass as String: kSecClassGenericPassword,
                                              kSecAttrService as String: "manako.backup", kSecAttrAccount as String: "password"] }
    static var backupPassword: String? {
        get {
            var q = query; q[kSecReturnData as String] = true
            var out: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
            return String(data: d, encoding: .utf8)
        }
        set {
            SecItemDelete(query as CFDictionary)
            guard let newValue, !newValue.isEmpty else { return }
            var q = query
            q[kSecValueData as String] = Data(newValue.utf8)
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(q as CFDictionary, nil)
        }
    }
}
