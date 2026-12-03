import Foundation

/// Mihon / Tachiyomi backup (`.tachibk`, gzip'd protobuf). Field numbers follow Mihon's BackupManga/BackupChapter/
/// BackupHistory/BackupSource/BackupExtensionRepos/BackupCategory models. Tracking and preferences are skipped.
nonisolated enum Tachibk {
    // Mihon status codes ↔ our strings.
    static let statusNames = [1: "ongoing", 2: "completed", 3: "licensed", 4: "publishing finished", 5: "cancelled", 6: "on hiatus"]

    static func decode(_ data: Data) throws -> BackupSnapshot {
        var s = BackupSnapshot()
        var r = Proto.Reader(data)
        for (f, v) in try r.fields() {
            switch f {
            case 1: s.manga.append(try manga(v.data))
            case 2:
                // BackupCategory: 1 name, 2 order.
                var cr = Proto.Reader(v.data); var name = "", order: Int64 = 0
                for (k, x) in try cr.fields() { if k == 1 { name = x.string } else if k == 2 { order = x.int } }
                if !name.isEmpty { s.categories = (s.categories ?? []) + [.init(name: name, order: Int(order))] }
            case 101:
                var sr = Proto.Reader(v.data); var name = "", id: Int64 = 0
                for (k, x) in try sr.fields() { if k == 1 { name = x.string } else if k == 2 { id = x.int } }
                s.sources.append(.init(id: String(id), name: name))
            case 106:
                var rr = Proto.Reader(v.data)
                for (k, x) in try rr.fields() where k == 1 {
                    let base = x.string
                    s.repos.append(base.hasSuffix("repo.json") ? base : base.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/repo.json")
                }
            default: break
            }
        }
        if s.manga.isEmpty && s.sources.isEmpty { throw BackupError.unknownFormat }
        // Titles list their categories by order; turn those into names.
        let byOrder = Dictionary((s.categories ?? []).map { ($0.order, $0.name) }, uniquingKeysWith: { a, _ in a })
        for i in s.manga.indices {
            s.manga[i].categories = (s.manga[i].categoryOrders ?? []).compactMap { byOrder[$0] }
            s.manga[i].categoryOrders = nil
        }
        return s
    }

    private static func date(_ ms: Int64) -> Date? { ms > 0 ? Date(timeIntervalSince1970: Double(ms) / 1000) : nil }

    private static func manga(_ d: Data) throws -> BackupSnapshot.Manga {
        var m = BackupSnapshot.Manga(sourceId: "", url: "", title: "", genres: [], inLibrary: true, chapters: [])
        var history: [String: Date] = [:]
        var r = Proto.Reader(d)
        for (f, v) in try r.fields() {
            switch f {
            case 1: m.sourceId = String(v.int)
            case 2: m.url = v.string
            case 3: m.title = v.string
            case 4: m.artist = v.string
            case 5: m.author = v.string
            case 6: m.summary = v.string
            case 7: m.genres.append(v.string)
            case 8: m.status = statusNames[Int(v.int)]
            case 9: m.coverURL = v.string
            case 13: m.dateAdded = date(v.int)
            case 16: m.chapters.append(try chapter(v.data))
            case 17:
                // Category orders: one varint each, or packed.
                if case .bytes(let d) = v {
                    var pr = Proto.Reader(d)
                    m.categoryOrders = (m.categoryOrders ?? []) + ((try? pr.packedVarints()) ?? []).map { Int($0) }
                } else { m.categoryOrders = (m.categoryOrders ?? []) + [Int(v.int)] }
            case 100: m.inLibrary = v.bool
            case 104:
                var hr = Proto.Reader(v.data); var url = "", last: Int64 = 0
                for (k, x) in try hr.fields() { if k == 1 { url = x.string } else if k == 2 { last = x.int } }
                if let dt = date(last) { history[url] = dt }
            default: break
            }
        }
        for i in m.chapters.indices { if let h = history[m.chapters[i].url] { m.chapters[i].lastRead = h } }
        return m
    }

    private static func chapter(_ d: Data) throws -> BackupSnapshot.Chapter {
        var c = BackupSnapshot.Chapter(url: "", name: "", read: false, lastPageRead: 0, pageCount: 0, dateFetched: .now)
        var r = Proto.Reader(d)
        for (f, v) in try r.fields() {
            switch f {
            case 1: c.url = v.string
            case 2: c.name = v.string
            case 3: c.scanlator = v.string
            case 4: c.read = v.bool
            case 5: c.bookmark = v.bool
            case 6: c.lastPageRead = Int(v.int)
            case 7: c.dateFetched = date(v.int) ?? .now
            case 8: c.uploadDate = date(v.int)
            case 9: let n = Double(v.float); c.number = n >= 0 ? n : nil
            default: break
            }
        }
        return c
    }

    /// Export: only titles from Mihon sources (numeric ids) — JS sources mean nothing to Mihon.
    static func encode(_ s: BackupSnapshot) -> Data {
        var w = Proto.Writer()
        let statusCode = Dictionary(uniqueKeysWithValues: statusNames.map { ($1, $0) })
        let orderOf = Dictionary((s.categories ?? []).map { ($0.name, $0.order) }, uniquingKeysWith: { a, _ in a })
        for m in s.manga {
            guard let src = Int64(m.sourceId) else { continue }
            var mw = Proto.Writer()
            mw.int(1, src); mw.string(2, m.url); mw.string(3, m.title)
            mw.string(4, m.artist); mw.string(5, m.author); mw.string(6, m.summary)
            for g in m.genres { mw.string(7, g) }
            mw.int(8, Int64(statusCode[m.status ?? ""] ?? 0))
            mw.string(9, m.coverURL)
            mw.int(13, Int64((m.dateAdded ?? .now).timeIntervalSince1970 * 1000))
            for (i, c) in m.chapters.enumerated() {
                var cw = Proto.Writer()
                cw.string(1, c.url); cw.string(2, c.name); cw.string(3, c.scanlator)
                cw.bool(4, c.read); cw.bool(5, c.bookmark ?? false); cw.int(6, Int64(c.lastPageRead))
                cw.int(7, Int64(c.dateFetched.timeIntervalSince1970 * 1000))
                cw.int(8, Int64((c.uploadDate ?? .distantPast).timeIntervalSince1970 * 1000).clampedPositive)
                cw.float(9, Float(c.number ?? -1))
                cw.int(10, Int64(m.chapters.count - 1 - i))
                mw.message(16, cw)
            }
            for name in m.categories ?? [] { if let o = orderOf[name] { mw.intAlways(17, Int64(o)) } }
            mw.bool(100, m.inLibrary, always: true)
            for c in m.chapters { if let d = c.lastRead {
                var hw = Proto.Writer(); hw.string(1, c.url); hw.int(2, Int64(d.timeIntervalSince1970 * 1000))
                mw.message(104, hw)
            } }
            w.message(1, mw)
        }
        for c in s.categories ?? [] {
            var cw = Proto.Writer(); cw.string(1, c.name); cw.int(2, Int64(c.order)); w.message(2, cw)
        }
        for src in s.sources { guard let id = Int64(src.id) else { continue }
            var sw = Proto.Writer(); sw.string(1, src.name); sw.int(2, id); w.message(101, sw)
        }
        for repo in s.repos {
            var rw = Proto.Writer()
            let base = repo.hasSuffix("/repo.json") ? String(repo.dropLast("/repo.json".count)) : repo
            rw.string(1, base); w.message(106, rw)
        }
        return w.data
    }
}

private extension Int64 { nonisolated var clampedPositive: Int64 { Swift.max(0, self) } }
