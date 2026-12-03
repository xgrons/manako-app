#if DEBUG
import Foundation
import UIKit
import Translation
import FoundationModels
import SwiftData

/// Debug-only hooks driven by launch arguments, so the engine and screens can be checked
/// headlessly (`simctl launch … -ManakoSelfTest`, `-ManakoTab browse`, `-ManakoOpenFirst`).
@MainActor
enum DebugHooks {
    static var args: [String] { ProcessInfo.processInfo.arguments }
    static var initialTab: AppTab? {
        guard let i = args.firstIndex(of: "-ManakoTab"), i + 1 < args.count else { return nil }
        return ["library": .library, "discover": .discover, "updates": .updates, "browse": .browse, "more": .more][args[i + 1]]
    }
    static var openFirstSource: Bool { args.contains("-ManakoOpenFirst") }
    static var openFirstManga: Bool { args.contains("-ManakoOpenManga") }
    static var forceRTL: Bool { args.contains("-ManakoRTL") }
    static var preferMihon: Bool { args.contains("-ManakoPreferMihon") }
    static var openExtensions: Bool { args.contains("-ManakoOpenExtensions") }

    /// `-ManakoBench <pkg:lang,pkg:lang…> <pages per source>`: M3 partial benchmark (plan §2.8) on device.
    /// Writes Documents/bench/report.json and a few rendered sample pages (bench/<lang>-<n>.jpg).
    static func benchIfRequested(context: ModelContext) async {
        guard let i = args.firstIndex(of: "-ManakoBench"), i + 2 < args.count else { return }
        let specs = args[i + 1].split(separator: ",").map { $0.split(separator: ":").map(String.init) }
        let perSource = Int(args[i + 2]) ?? 8
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("bench")
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var report: [[String: Any]] = []
        let m = ExtensionManager.shared
        if m.repos.isEmpty { try? await m.addRepo(ExtensionManager.keiyoushiRepoURL) } else { await m.refreshIndex() }
        for spec in specs where spec.count == 2 {
            let (pkg, expected) = (spec[0], spec[1])
            var row: [String: Any] = ["pkg": pkg, "expected": expected]
            var analyzeMs: [Int] = [], translateMs: [Int] = [], pagesDone = 0
            var items = 0, sfx = 0, credits = 0, translatable = 0, translated = 0, langOK = 0, langTotal = 0
            var langs: [String: Int] = [:], samples: [[String: String]] = [], saved = 0, errors: [String] = []
            var tierInpaint = 0.0, inpaintMs: [Int] = []
            var tierFlat = 0.0, tierSmooth = 0.0, tierPlate = 0.0, residualSum = 0.0, residualN = 0.0, eraseMs: [Int] = []
            do {
                if !(try context.fetch(FetchDescriptor<InstalledExtension>()).contains { $0.pkg == pkg }) {
                    guard let ext = m.available.first(where: { $0.pkg == pkg }) else { throw SourceError.notInstalled(pkg) }
                    try await m.install(ext, context: context)
                }
                guard let src = try context.fetch(FetchDescriptor<InstalledSource>()).first(where: { $0.extensionPkg == pkg }) else { throw SourceError.notInstalled(pkg) }
                let titles = try await SourceRouter.home(src, latest: false, page: 1, context: context).items
                titleLoop: for it in titles.prefix(8) where pagesDone < perSource {
                    guard let chs = try? await SourceRouter.update(src, url: it.url, title: it.title, memo: it.memo, context: context).1, !chs.isEmpty else { continue }
                    // Oldest chapters first: they're the ones that are free on official sources.
                    for ch in chs.reversed().prefix(3) {
                        guard let pages = try? await SourceRouter.pages(src, chapterURL: ch.url, memo: ch.memo, context: context), !pages.isEmpty else { continue }
                        // Skip covers/credits: sample from the middle of the chapter.
                        let mid = pages.count > 6 ? Array(pages[2..<(pages.count - 2)]) : pages
                        let step = max(1, mid.count / max(1, perSource / 3))
                        for p in stride(from: 0, to: mid.count, by: step).map({ mid[$0] }).prefix(max(1, perSource / 3)) where pagesDone < perSource {
                            guard let img = try? await PageImageLoader.load(p, source: src, maxPixel: 1320), let cg = img.cgImage else { continue }
                            var t = Date()
                            let a = try await Task.detached { try await PageAnalyzer.analyze(cg, languageHint: UserDefaults.standard.bool(forKey: "benchHint") ? expected : nil) }.value
                            analyzeMs.append(ms(t)); t = Date()
                            tierFlat += a.eraseStats["flat"] ?? 0; tierSmooth += a.eraseStats["smooth"] ?? 0; tierPlate += a.eraseStats["plate"] ?? 0
                            if (a.eraseStats["flat"] ?? 0) + (a.eraseStats["smooth"] ?? 0) > 0 { residualSum += a.eraseStats["residualInk"] ?? 0; residualN += 1 }
                            eraseMs.append(a.timings["erase"] ?? 0)
                            tierInpaint += a.eraseStats["inpaint"] ?? 0
                            if (a.eraseStats["inpaint"] ?? 0) > 0 { inpaintMs.append(a.timings["inpaint"] ?? 0) }
                            var tr: [Int: String] = [:]
                            do { tr = try await TranslationCoordinator.shared.translate(a.items, target: "ar") }
                            catch { errors.append("\(error.localizedDescription)") }
                            translateMs.append(ms(t)); pagesDone += 1
                            items += a.items.count
                            for x in a.items {
                                if x.skipReason == .sfx { sfx += 1 } else if x.skipReason == .credit { credits += 1 }
                                langs[x.sourceLanguage ?? "?", default: 0] += 1
                                if !x.skipped {
                                    translatable += 1; if tr[x.id] != nil { translated += 1 }
                                    langTotal += 1
                                    if let l = x.sourceLanguage, l.hasPrefix(String(expected.prefix(2))) { langOK += 1 }
                                    if samples.count < 6, let t2 = tr[x.id] { samples.append(["src": x.source, "ar": t2, "lang": x.sourceLanguage ?? "?"]) }
                                }
                            }
                            // Originals + boxes for the offline eraser benchmark (Tools/EraserBench).
                            if let png = img.pngData() {
                                let stem = "\(expected)-p\(pagesDone)"
                                try? png.write(to: dir.appendingPathComponent("\(stem).png"))
                                let boxes: [[String: Any]] = a.items.map { x in
                                    ["id": x.id, "x": x.rect.minX, "y": x.rect.minY, "w": x.rect.width, "h": x.rect.height,
                                     "px": x.plate.minX, "py": x.plate.minY, "pw": x.plate.width, "ph": x.plate.height,
                                     "kind": x.kind.rawValue, "skipped": x.skipped, "tier": a.patches[x.id]?.tier.rawValue ?? 3,
                                     "onArt": a.patches[x.id]?.onArt ?? false,
                                     "src": x.source, "lang": x.sourceLanguage ?? "", "tr": tr[x.id] ?? ""]
                                }
                                if let d = try? JSONSerialization.data(withJSONObject: boxes) { try? d.write(to: dir.appendingPathComponent("\(stem).json")) }
                            }
                            if saved < 9, !tr.isEmpty {
                                var done = a; for k in done.items.indices { done.items[k].translation = tr[done.items[k].id] }
                                done.fontSizes = Typesetter.pageFontSizes(done)
                                let out = TranslationRenderer.render(img, analysis: done)
                                try? out.jpegData(compressionQuality: 0.7)?.write(to: dir.appendingPathComponent("\(expected)-r\(pagesDone).jpg"))
                                saved += 1
                            }
                        }
                        if pagesDone >= perSource { break titleLoop }
                    }
                }
            } catch { errors.append(error.localizedDescription) }
            func pct(_ a: [Int], _ q: Double) -> Int { a.isEmpty ? -1 : a.sorted()[min(a.count - 1, Int(Double(a.count) * q))] }
            row["pages"] = pagesDone; row["items"] = items; row["sfxSkipped"] = sfx; row["creditsSkipped"] = credits
            row["translatable"] = translatable; row["translated"] = translated
            row["coverage"] = translatable == 0 ? 0 : Double(translated) / Double(translatable)
            row["langAccuracy"] = langTotal == 0 ? 0 : Double(langOK) / Double(langTotal)
            row["langs"] = langs
            row["analyzeP50"] = pct(analyzeMs, 0.5); row["analyzeP95"] = pct(analyzeMs, 0.95)
            row["translateP50"] = pct(translateMs, 0.5); row["translateP95"] = pct(translateMs, 0.95)
            let tiers = max(1, tierFlat + tierSmooth + tierPlate + tierInpaint)
            row["tierInpaint"] = tierInpaint / tiers; row["inpaintP50"] = pct(inpaintMs, 0.5); row["inpaintMax"] = inpaintMs.max() ?? -1
            row["memMB"] = ScrollBenchView.footprintMB()
            row["tierFlat"] = tierFlat / tiers; row["tierSmooth"] = tierSmooth / tiers; row["tierPlate"] = tierPlate / tiers
            row["residualInk"] = residualN == 0 ? 0 : residualSum / residualN
            row["eraseP50"] = pct(eraseMs, 0.5)
            row["samples"] = samples; row["errors"] = Array(Set(errors)).prefix(3).map { $0 }
            report.append(row)
            log("BENCH \(pkg): pages=\(pagesDone) items=\(items) coverage=\(row["coverage"]!) lang=\(row["langAccuracy"]!) analyze p50/p95=\(row["analyzeP50"]!)/\(row["analyzeP95"]!) translate=\(row["translateP50"]!)/\(row["translateP95"]!) tiers flat/smooth/plate=\(row["tierFlat"]!)/\(row["tierSmooth"]!)/\(row["tierPlate"]!) residual=\(row["residualInk"]!) inpaint=\(row["tierInpaint"]!) inpaintMs p50/max=\(row["inpaintP50"]!)/\(row["inpaintMax"]!) memMB=\(row["memMB"]!) errors=\(row["errors"]!)")
        }
        if let d = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: dir.appendingPathComponent("report.json"))
        }
        log("BENCH DONE")
    }

    /// `-ManakoReaderTest <extension pkg>`: open the first title's newest chapter in the reader with translation on.
    /// Webtoon pages that came on screen as a placeholder (wrong height until the image arrives).
    static var placeholdersShown = 0
    static var scrollBench: Bool { args.contains("-ManakoScrollBench") }
    private static var savedAutoTranslate: Bool?
    /// The bench sets the translate switch from its argument; put the user's own setting back afterwards.
    static func scrollBenchFinished() {
        if let v = savedAutoTranslate { UserDefaults.standard.set(v, forKey: SettingsKeys.autoTranslate) }
    }

    static func readerTestRoute(context: ModelContext) async -> ReaderRoute? {
        guard let i = args.firstIndex(of: "-ManakoReaderTest") ?? args.firstIndex(of: "-ManakoScrollBench"), i + 1 < args.count else { return nil }
        let pkg = args[i + 1]
        if scrollBench {
            // Wait for installed extensions to be registered with the JVM host.
            try? await Task.sleep(for: .seconds(2))
        }
        guard let src = try? context.fetch(FetchDescriptor<InstalledSource>()).first(where: { $0.extensionPkg == pkg }),
              let items = try? await SourceRouter.home(src, latest: false, page: 1, context: context).items else { return nil }
        for it in items.prefix(5) {
            let m = MangaRepository.upsert(sourceId: src.id, url: it.url, title: it.title, cover: it.cover, memo: it.memo, context: context)
            _ = try? await MangaRepository.refresh(m, context: context)
            if let newest = m.sortedChapters.first {
                // Near-end check needs a chapter that has a next one.
                let ch = args.contains("-ManakoBenchNearEnd") && m.sortedChapters.count > 1 ? m.sortedChapters[1] : newest
                if scrollBench {
                    savedAutoTranslate = UserDefaults.standard.bool(forKey: SettingsKeys.autoTranslate)
                    UserDefaults.standard.set(i + 2 < args.count && args[i + 2] == "1", forKey: SettingsKeys.autoTranslate)
                    log("SCROLL chapter: \(m.title) / \(ch.name)")
                    return ReaderRoute(mangaKey: m.key, chapterURL: ch.url)
                }
                UserDefaults.standard.set(true, forKey: SettingsKeys.autoTranslate)
                return ReaderRoute(mangaKey: m.key, chapterURL: ch.url)
            }
        }
        return nil
    }

    /// `-ManakoTranslateTest <extension pkg>`: install → first title with chapters → newest chapter → translate the first pages into Arabic.
    static func translateTestIfRequested(context: ModelContext) async {
        guard let i = args.firstIndex(of: "-ManakoTranslateTest"), i + 1 < args.count else { return }
        let pkg = args[i + 1]   // Mihon extension package, e.g. eu.kanade.tachiyomi.extension.ko.navercomic
        do {
            let m = ExtensionManager.shared
            if m.repos.isEmpty { try await m.addRepo(ExtensionManager.keiyoushiRepoURL) } else { await m.refreshIndex() }
            if !(try context.fetch(FetchDescriptor<InstalledExtension>()).contains { $0.pkg == pkg }) {
                guard let ext = m.available.first(where: { $0.pkg == pkg }) else { log("TR FAIL: \(pkg) not in index"); return }
                try await m.install(ext, context: context)
            }
            guard let src = try context.fetch(FetchDescriptor<InstalledSource>()).first(where: { $0.extensionPkg == pkg }) else { log("TR FAIL: no source"); return }
            var item: SMangaItem?; var chs: [SChapter] = []
            for it in try await SourceRouter.home(src, latest: false, page: 1, context: context).items.prefix(5) {
                chs = try await SourceRouter.update(src, url: it.url, title: it.title, memo: it.memo, context: context).1
                if !chs.isEmpty { item = it; break }
            }
            guard let item, let ch = chs.first else { log("TR FAIL: no chapters"); return }
            let pages = try await SourceRouter.pages(src, chapterURL: ch.url, memo: ch.memo, context: context)
            log("TR \(item.title) / \(ch.name): \(pages.count) pages")
            for p in pages.prefix(3) {
                let img = try await PageImageLoader.load(p, source: src, maxPixel: 1320)
                guard let cg = img.cgImage else { continue }
                var t = Date()
                let a = try await Task.detached { try await PageAnalyzer.analyze(cg) }.value
                let analyzeMs = ms(t); t = Date()
                let tr = try await TranslationCoordinator.shared.translate(a.items, target: "ar")
                log("TR page \(cg.width)x\(cg.height): items=\(a.items.count) skipped=\(a.items.filter(\.skipped).count) analyze=\(analyzeMs)ms \(a.timings) translate=\(ms(t))ms")
                for it in a.items.prefix(6) {
                    log("TR   [\(it.kind) \(it.sourceLanguage ?? "?")\(it.skipped ? " SFX" : "")] \(it.source.prefix(60)) → \(tr[it.id]?.prefix(60) ?? "-")")
                }
            }
            log("TR OK")
        } catch {
            log("TR FAIL: \(error.localizedDescription) (\(error))")
        }
        log("TR DONE")
    }

    /// `-ManakoAheadCheck <pkg>`: M4 translate-ahead + disk cache. Page 1 is requested as on screen, pages 2–4 ahead;
    /// then the session cache is cleared and all four are requested again (should come from disk).
    static func aheadTestIfRequested(context: ModelContext) async {
        guard let i = args.firstIndex(of: "-ManakoAheadCheck"), i + 1 < args.count else { return }
        let pkg = args[i + 1]
        let g = Glossary("Hunter = صياد\nسيد = سيدي")
        log("AH glossary pre: \(g?.pre("The Hunter is here") ?? "-") post: \(g?.post("سيد السيف") ?? "-")")
        do {
            guard let src = try context.fetch(FetchDescriptor<InstalledSource>()).first(where: { $0.extensionPkg == pkg }) else { log("AH FAIL: no source"); return }
            var chs: [SChapter] = []
            for it in try await SourceRouter.home(src, latest: false, page: 1, context: context).items.prefix(5) {
                chs = try await SourceRouter.update(src, url: it.url, title: it.title, memo: it.memo, context: context).1
                if !chs.isEmpty { break }
            }
            guard let ch = chs.first else { log("AH FAIL: no chapters"); return }
            let pages = Array(try await SourceRouter.pages(src, chapterURL: ch.url, memo: ch.memo, context: context).prefix(4))
            let store = TranslationStore.shared
            let maxPixel = UIScreen.main.bounds.width * UIScreen.main.scale
            var imgs: [UIImage] = []
            for p in pages { imgs.append(try await PageImageLoader.load(p, source: src, maxPixel: maxPixel)) }
            let keys = pages.map { TranslationStore.pageKey($0, target: "ar", hint: src.lang) }
            func run(_ label: String) async {
                let t = Date()
                for (n, k) in keys.enumerated() { store.request(key: k, image: imgs[n], target: "ar", hint: src.lang, ahead: n > 0) }
                var doneAt: [Int: Int] = [:]
                while doneAt.count < keys.count, Date().timeIntervalSince(t) < 120 {
                    for (n, k) in keys.enumerated() where doneAt[n] == nil {
                        if case .done(let a)? = store.state(k), a.timings["translate"] != nil || a.timings["cache"] != nil || a.items.allSatisfy({ $0.skipped }) {
                            doneAt[n] = ms(t)
                        } else if case .failed(let e)? = store.state(k) { log("AH \(label) page \(n + 1) failed: \(e)"); doneAt[n] = -1 }
                    }
                    try? await Task.sleep(for: .milliseconds(20))
                }
                log("AH \(label): pages done at \(keys.indices.map { doneAt[$0] ?? -1 }) ms")
            }
            await run("first")
            for k in keys { if case .done(let a)? = store.state(k) {
                log("AH timings \(a.timings)")
                for it in a.items.prefix(5) where it.translation != nil { log("AH   \(it.source.prefix(70)) → \(it.translation!)") }
            } }
            try? await Task.sleep(for: .seconds(1))   // disk writes are utility priority
            store.reset()
            await run("again")
            log("AH cache size \(TranslationDiskCache.sizeBytes() / 1024) KB")
        } catch { log("AH FAIL: \(error.localizedDescription)") }
        log("AH DONE")
    }

    /// `-ManakoRenderCheck <pkg> [titles] [pages]`: translate the first pages of a few titles and save the finished
    /// pages to Documents/render (copy them off with devicectl), logging each bubble's font size as % of page width.
    static func renderCheckIfRequested(context: ModelContext) async {
        guard let i = args.firstIndex(of: "-ManakoRenderCheck"), i + 1 < args.count else { return }
        let pkg = args[i + 1]
        let nTitles = i + 2 < args.count ? Int(args[i + 2]) ?? 2 : 2
        let nPages = i + 3 < args.count ? Int(args[i + 3]) ?? 4 : 4
        let out = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("render")
        try? FileManager.default.removeItem(at: out)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        do {
            guard let src = try context.fetch(FetchDescriptor<InstalledSource>()).first(where: { $0.extensionPkg == pkg }) else { log("RC FAIL: no source"); return }
            var done = 0
            for it in try await SourceRouter.home(src, latest: false, page: 1, context: context).items {
                guard done < nTitles else { break }
                let chs = try await SourceRouter.update(src, url: it.url, title: it.title, memo: it.memo, context: context).1
                guard let ch = chs.first else { continue }
                done += 1
                let pages = try await SourceRouter.pages(src, chapterURL: ch.url, memo: ch.memo, context: context)
                for (n, p) in pages.prefix(nPages).enumerated() {
                    if n == 0, let rq = try? await PageImageLoader.request(for: p, source: src) {
                        log("RC image request \(rq.url?.absoluteString ?? "-") headers=\(rq.allHTTPHeaderFields ?? [:])")
                    }
                    let img = try await PageImageLoader.load(p, source: src, maxPixel: UIScreen.main.bounds.width * UIScreen.main.scale)
                    guard let cg = img.cgImage else { continue }
                    let lang = src.lang
                    var a = try await Task.detached { try await PageAnalyzer.analyze(cg, languageHint: lang) }.value
                    let tr = try await TranslationCoordinator.shared.translate(a.items, target: "ar")
                    for k in a.items.indices { a.items[k].translation = tr[a.items[k].id] }
                    let snapshot = a
                    a = await Task.detached { Typesetter.fitPage(snapshot) }.value
                    let w = a.imageSize.width
                    let sizes = a.items.compactMap { item -> String? in
                        guard let fs = a.fontSizes[item.id] else { return nil }
                        let erased = a.patches[item.id] != nil
                        let role = Typesetter.role(for: item, erased: erased)
                        let base = Typesetter.style(role: role, background: item.background, onArt: false, size: 10).font
                        let l = Typesetter.layout(item.translation ?? "", region: Typesetter.region(for: item, erased: erased), maxSize: fs) { base.withSize($0) }
                        return String(format: "%@%.1f%%%@", role == .dialogue ? "" : "\(role.rawValue.prefix(2)):", l.size / w * 100, l.fits ? "" : "!")
                    }
                    log("RC \(done)-\(n + 1) \(it.title.prefix(30)) items=\(a.items.count) sizes(% of width)=\(sizes)")
                    if args.contains("-savePatches") {
                        for (id, pt) in a.patches { try? UIImage(cgImage: pt.image).pngData()?.write(to: out.appendingPathComponent("patch-\(done)-\(n + 1)-\(id).png")) }
                    }
                    let tiers = a.items.map { item in a.patches[item.id].map { "\($0.tier)" } ?? (item.skipped ? "skip" : "plate") }
                    log("RC \(done)-\(n + 1) tiers=\(tiers) timings=\(a.timings)")
                    for item in a.items {
                        log("RC   [\(item.kind) \(item.sourceLanguage ?? "?")\(item.skipped ? " SKIP" : "")] \(item.source.prefix(80)) → \(item.translation?.prefix(80) ?? "-")  conf=\(item.ocrConfidence.map { String(format: "%.2f", $0) } ?? "-")  patch=\(a.patches[item.id].map { "\($0.tier) \($0.rect.integral)" } ?? "none") layout=\(item.layout.map { "\($0.integral)\(item.layoutPlate ? " plate" : "")" } ?? "-")  rect=\(item.rect.integral) plate=\(item.plate.integral) bubble=\(item.bubble.map { "\($0.integral)" } ?? "nil")")
                    }
                    try? UIImage(cgImage: cg).jpegData(compressionQuality: 0.85)?.write(to: out.appendingPathComponent("\(done)-\(n + 1)-raw.jpg"))
                    let rendered = TranslationRenderer.render(UIImage(cgImage: cg), analysis: a)
                    try? rendered.jpegData(compressionQuality: 0.85)?.write(to: out.appendingPathComponent("\(done)-\(n + 1).jpg"))
                }
            }
        } catch { log("RC FAIL: \(error.localizedDescription)") }
        log("RC DONE")
    }

    /// `-ManakoArabicPolish`: is Apple's on-device model usable for Arabic, and what does it make of real drafts.
    static func rewriteProbeIfRequested() async {
        guard args.contains("-ManakoArabicPolish") else { return }
        log("RW status: \(ArabicRewriter.status())")
        log("RW languages: \(SystemLanguageModel.default.supportedLanguages.map { $0.minimalIdentifier }.sorted())")
        let lines: [ArabicRewriter.Input] = [
            .init(id: 1, original: "You should wait until we're done talking, then come out slowly.", draft: "يجب عليك الانتظار حتى ننتهي من الحديث، ثم اخرج ببطء."),
            .init(id: 2, original: "What difference does it make whether you're startled now or later?", draft: "ما الفرق في الأمر سواء كان مندهشا الآن أم لاحقا؟"),
            .init(id: 3, original: "How long do I have to hide here?", draft: "كم من الوقت يجب أن أختفي هنا؟"),
            .init(id: 4, original: "I didn't do anything wrong.", draft: "لم أفعل شيئًا خاطئًا."),
            .init(id: 5, original: "예상대로, 죽음의 기운이다.", draft: "كما توقعت، إنه طاقة الموت."),
        ]
        let t = Date()
        do {
            let r = try await ArabicRewriter.rewrite(lines, glossary: nil)
            log("RW took \(ms(t)) ms")
            for l in lines { log("RW \(l.id): \(l.draft)  →  \(r[l.id] ?? "(kept)")") }
        } catch { log("RW FAIL \(ms(t)) ms: \(error)") }
        log("RW DONE")
    }

    /// `-ManakoM4Bench`: plan §2.8, phone side. Translates the first pages of a few titles per language through the
    /// real pipeline, records per-page latency (analysis + translation + layout, not the download), erase residue,
    /// item counts and thermal state, and samples ~50 translated bubbles (original + translated crops) for the
    /// owner to rate in More → Settings → Rate translations. Output: Documents/bench (results.json, samples.json).
    static func m4BenchIfRequested(context: ModelContext) async {
        guard args.contains("-ManakoM4Bench") else { return }
        let plan: [(lang: String, pkgs: [String], quota: Int)] = [
            ("ko", ["eu.kanade.tachiyomi.extension.ko.toonkor", "eu.kanade.tachiyomi.extension.ko.goodtoon", "eu.kanade.tachiyomi.extension.ko.mangatoki"], 20),
            ("en", ["eu.kanade.tachiyomi.extension.en.asurascans"], 12),
            ("ja", ["eu.kanade.tachiyomi.extension.ja.rawkuma", "eu.kanade.tachiyomi.extension.ja.raw1001"], 12),
            ("zh", ["eu.kanade.tachiyomi.extension.zh.manhuagui"], 6),
        ]
        let dir = BenchStore.directory
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var results: [[String: Any]] = []
        var candidates: [String: [BenchSample]] = [:]
        var thermal: [String: Int] = [:]
        let tBench = Date()
        func thermalName() -> String {
            switch ProcessInfo.processInfo.thermalState { case .nominal: "nominal"; case .fair: "fair"; case .serious: "serious"; case .critical: "critical"; @unknown default: "?" }
        }
        log("BENCH start thermal=\(thermalName())")
        for entry in plan {
            var latencies: [Int] = [], residual: [Double] = [], items = 0, skipped = 0, translated = 0, inpainted = 0, pages = 0
            for pkg in entry.pkgs {
                guard let src = try? context.fetch(FetchDescriptor<InstalledSource>()).first(where: { $0.extensionPkg == pkg }) else { log("BENCH skip \(pkg): not installed"); continue }
                var titles = 0
                for it in (try? await SourceRouter.home(src, latest: false, page: 1, context: context).items) ?? [] {
                    guard titles < 2 else { break }
                    guard let chs = try? await SourceRouter.update(src, url: it.url, title: it.title, memo: it.memo, context: context).1,
                          let ch = chs.first,
                          let pgs = try? await SourceRouter.pages(src, chapterURL: ch.url, memo: ch.memo, context: context) else { continue }
                    titles += 1
                    for p in pgs.prefix(4) {
                        guard let img = try? await PageImageLoader.load(p, source: src, maxPixel: UIScreen.main.bounds.width * UIScreen.main.scale),
                              let cg = img.cgImage else { continue }
                        let lang = src.lang
                        let t0 = Date()
                        guard var a = try? await Task.detached(operation: { try await PageAnalyzer.analyze(cg, languageHint: lang) }).value else { continue }
                        if let tr = try? await TranslationCoordinator.shared.translate(a.items, target: "ar") {
                            for k in a.items.indices { a.items[k].translation = tr[a.items[k].id].map(TranslationStore.stripCJK) }
                        }
                        let snap = a
                        a = await Task.detached { Typesetter.fitPage(snap) }.value
                        latencies.append(ms(t0)); pages += 1
                        thermal[thermalName(), default: 0] += 1
                        if let r = a.eraseStats["residualInk"] { residual.append(r) }
                        items += a.items.count; skipped += a.items.filter(\.skipped).count
                        inpainted += Int(a.eraseStats["inpaint"] ?? 0)
                        let rendered = TranslationRenderer.render(UIImage(cgImage: cg), analysis: a)
                        for item in a.items where !item.skipped && item.translation != nil {
                            translated += 1
                            let box = item.rect.union(item.layout ?? item.plate).insetBy(dx: -10, dy: -10).integral
                                .intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
                            guard let o = cg.cropping(to: box), let t = rendered.cgImage?.cropping(to: box) else { continue }
                            let id = "\(entry.lang)-\(pages)-\(item.id)"
                            try? UIImage(cgImage: o).pngData()?.write(to: dir.appendingPathComponent("\(id)-o.png"))
                            try? UIImage(cgImage: t).pngData()?.write(to: dir.appendingPathComponent("\(id)-t.png"))
                            candidates[entry.lang, default: []].append(BenchSample(id: id, lang: entry.lang, source: item.source,
                                                                               translation: item.translation ?? "", rating: nil))
                        }
                    }
                }
            }
            let sorted = latencies.sorted()
            func pct(_ q: Double) -> Int { sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * q + 0.5))] }
            let res: [String: Any] = ["lang": entry.lang, "pages": pages, "p50ms": pct(0.5), "p95ms": pct(0.95), "maxms": sorted.last ?? 0,
                                      "items": items, "translated": translated, "skipped": skipped, "inpainted": inpainted,
                                      "meanResidualInk": residual.isEmpty ? 0 : residual.reduce(0, +) / Double(residual.count)]
            results.append(res)
            log("BENCH \(entry.lang): \(res)")
        }
        // Sample bubbles to rate: a fixed shuffle per language, up to its quota.
        var rng = SeededGenerator(seed: 2026)
        var chosen: [BenchSample] = []
        for entry in plan { chosen += (candidates[entry.lang] ?? []).shuffled(using: &rng).prefix(entry.quota) }
        let keep = Set(chosen.map(\.id))
        for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasSuffix(".png") {
            if !keep.contains(String(f.dropLast(6))) { try? FileManager.default.removeItem(at: dir.appendingPathComponent(f)) }
        }
        BenchStore.save(chosen)
        let summary: [String: Any] = ["results": results, "thermal": thermal, "minutes": Double(ms(tBench)) / 60000, "samples": chosen.count]
        if let d = try? JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: dir.appendingPathComponent("results.json"))
        }
        log("BENCH thermal=\(thermal) samples=\(chosen.count) end thermal=\(thermalName())")
        log("BENCH DONE")
    }

    /// `-ManakoPageCheck <pkg>`: Latest and Popular, pages 1–2: first titles and hasNext (pagination bugs).
    static func pageCheckIfRequested(context: ModelContext) async {
        guard let i = args.firstIndex(of: "-ManakoPageCheck"), i + 1 < args.count,
              let src = try? context.fetch(FetchDescriptor<InstalledSource>()).first(where: { $0.extensionPkg == args[i + 1] }) else { return }
        for latest in [true, false] {
            for page in 1...2 {
                do {
                    let r = try await SourceRouter.home(src, latest: latest, page: page, context: context)
                    log("PG \(latest ? "latest" : "popular") p\(page): \(r.items.count) items, hasNext \(r.hasNext), first \(r.items.prefix(3).map(\.title))")
                } catch { log("PG \(latest ? "latest" : "popular") p\(page) FAIL \(error.localizedDescription)") }
            }
        }
        log("PG DONE")
    }

    /// `-ManakoStrategyCheck`: Apple Translation `.lowLatency` vs `.highFidelity` on real bubbles (iOS 26.4+).
    static func strategyCheckIfRequested() async {
        guard args.contains("-ManakoStrategyCheck"), #available(iOS 26.4, *) else { return }
        let lines: [(String, String)] = [
            ("ko", "이 애는 이예진 키는 159cm에 42kg으로 조금 작고 마른편인데 성격은 개싸가지없다, 맨날 내 돈으로 매점을 갔다온다.."),
            ("ko", "긴 시간 함께 해 주신"), ("ko", "예상대로, 죽음의 기운이다."), ("ko", "그런 고충은 알지도 못하면서 맨날 이런얘기 꺼내면 배부른년 소리를 들어야한다고!"),
            ("en", "You should wait until we're done talking, then come out slowly."),
            ("en", "What difference does it make whether you're startled now or later?"),
            ("ja", "さすがお嬢様だな"), ("ja", "もっと早く「不眠不休薬」をお渡ししていれば"),
        ]
        for strategy in [TranslationSession.Strategy.lowLatency, .highFidelity] {
            let name = strategy == .highFidelity ? "high" : "low"
            for (src, text) in lines {
                let t = Date()
                do {
                    let session = TranslationSession(installedSource: Locale.Language(identifier: src), target: Locale.Language(identifier: "ar"), preferredStrategy: strategy)
                    let r = try await session.translate(text)
                    log("ST \(name) \(ms(t))ms [\(src)] \(r.targetText)")
                } catch { log("ST \(name) FAIL [\(src)] \(error)") }
            }
        }
        log("ST DONE")
    }

    /// `-ManakoDeepLCheck`: the saved DeepL key works (usage, never the key itself) and DeepL's Arabic for test lines.
    static func deepLCheckIfRequested() async {
        guard args.contains("-ManakoDeepLCheck") else { return }
        log("DL key saved: \(DeepLClient.key != nil), free key: \(DeepLClient.key?.hasSuffix(":fx") ?? false), service: \(TranslationService.current.rawValue)")
        do { let u = try await DeepLClient.usage(); log("DL usage \(u.character_count)/\(u.character_limit)") } catch { log("DL usage FAIL \(error.localizedDescription)") }
        let lines: [(String, String)] = [
            ("ko", "이 애는 이예진 키는 159cm에 42kg으로 조금 작고 마른편인데 성격은 개싸가지없다, 맨날 내 돈으로 매점을 갔다온다.."),
            ("ko", "긴 시간 함께 해 주신"), ("ko", "예상대로, 죽음의 기운이다."), ("ko", "그런 고충은 알지도 못하면서 맨날 이런얘기 꺼내면 배부른년 소리를 들어야한다고!"),
            ("en", "You should wait until we're done talking, then come out slowly."),
            ("en", "What difference does it make whether you're startled now or later?"),
            ("ja", "さすがお嬢様だな"), ("ja", "もっと早く「不眠不休薬」をお渡ししていれば"),
        ]
        for (src, text) in lines {
            let t = Date()
            do { log("DL \(ms(t))ms [\(src)] \(try await DeepLClient.translate([text], source: src, target: "ar")[0])") }
            catch { log("DL FAIL [\(src)] \(error.localizedDescription)") }
        }
        log("DL DONE")
    }

    /// `-ManakoFilterCheck <pkg>`: filters, a filtered search (first select/tristate changed), settings list, and a
    /// no-op setting write (same value back).
    static func filterCheckIfRequested(context: ModelContext) async {
        guard let i = args.firstIndex(of: "-ManakoFilterCheck"), i + 1 < args.count,
              let src = try? context.fetch(FetchDescriptor<InstalledSource>()).first(where: { $0.extensionPkg == args[i + 1] }) else { return }
        do {
            let f = try await SourceRouter.filters(src, context: context)
            log("FC \(src.name): \(f.count) filters: \(f.map { "\($0.type.rawValue):\($0.name)" }.prefix(12))")
            var g = f
            if let k = g.firstIndex(where: { $0.type == .select && ($0.values?.count ?? 0) > 1 }) {
                g[k].int = 1; log("FC set select '\(g[k].name)' = \(g[k].values?[1] ?? "")")
            } else if let k = g.firstIndex(where: { $0.type == .group }), let c = g[k].children?.firstIndex(where: { $0.type == .tristate || $0.type == .checkbox }) {
                if g[k].children![c].type == .tristate { g[k].children![c].int = 1 } else { g[k].children![c].bool = true }
                log("FC include '\(g[k].children![c].name)' in '\(g[k].name)'")
            }
            let plain = try await SourceRouter.search(src, query: "", page: 1, filters: f, context: context)
            let filtered = try await SourceRouter.search(src, query: "", page: 1, filters: g, context: context)
            log("FC default search: \(plain.items.count) first \(plain.items.prefix(3).map(\.title))")
            log("FC filtered search: \(filtered.items.count) first \(filtered.items.prefix(3).map(\.title))")
        } catch { log("FC filters FAIL \(error.localizedDescription)") }
        do {
            let p = try await SourceRouter.preferences(src, context: context)
            log("FC \(p.count) settings: \(p.map { "\($0.type.rawValue):\($0.title)=\($0.text ?? $0.bool.map { "\($0)" } ?? $0.set?.joined(separator: ",") ?? "")" }.prefix(10))")
            if let first = p.first(where: { $0.type == .list || $0.type == .switch }) {
                let v: Any = first.type == .switch ? (first.bool ?? false) : (first.text ?? "")
                let after = try await SourceRouter.setPreference(src, index: first.index, value: v, context: context)
                log("FC no-op write '\(first.title)': ok, \(after.count) settings")
            }
        } catch { log("FC settings FAIL \(error.localizedDescription)") }
        log("FC DONE")
    }

    /// `-ManakoDemoLibrary`: fills an empty library from the first source's popular list (README screenshots in
    /// the Simulator, where only the bundled JS source works).
    static func demoLibraryIfRequested(context: ModelContext) async {
        guard args.contains("-ManakoDemoLibrary"),
              ((try? context.fetchCount(FetchDescriptor<Manga>(predicate: #Predicate { $0.inLibrary }))) ?? 0) == 0,
              let src = try? context.fetch(FetchDescriptor<InstalledSource>()).first,
              let items = try? await SourceRouter.home(src, latest: false, page: 1, context: context).items else { return }
        for it in items.prefix(12) {
            let m = MangaRepository.upsert(sourceId: src.id, url: it.url, title: it.title, cover: it.cover, memo: it.memo, context: context)
            m.inLibrary = true
            m.dateAdded = .now.addingTimeInterval(-30 * 86400)   // chapters fetched now show in Updates
            _ = try? await MangaRepository.refresh(m, context: context)
        }
        try? context.save()
        log("DEMO library filled")
    }

    /// `-ManakoPush <manga|upcoming>`: opens that screen on the starting tab (screenshots).
    static func pushIfRequested(_ router: TabRouter, context: ModelContext) async {
        guard let i = args.firstIndex(of: "-ManakoPush"), i + 1 < args.count else { return }
        try? await Task.sleep(for: .seconds(1.5))
        switch args[i + 1] {
        case "upcoming": router.push(UpcomingRoute())
        case "manga":
            var d = FetchDescriptor<Manga>(predicate: #Predicate { $0.inLibrary }, sortBy: [SortDescriptor(\.title)])
            d.fetchLimit = 1
            if let m = try? context.fetch(d).first {
                router.push(MangaRoute(sourceId: m.sourceId, url: m.url, title: m.title, cover: m.coverURL, memo: m.memo))
            }
        default: break
        }
    }

    /// `-ManakoMergeCheck`: merge rules on made-up titles in a throwaway in-memory store (the library isn't touched).
    static func mergeCheckIfRequested() {
        guard args.contains("-ManakoMergeCheck") else { return }
        do {
            let c = try ModelContainer(for: Manga.self, Chapter.self, InstalledSource.self, InstalledExtension.self, MangaCategory.self,
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            let ctx = ModelContext(c)
            let a = Manga(sourceId: "A", url: "/a", title: "Test"), b = Manga(sourceId: "B", url: "/b", title: "Test")
            ctx.insert(a); ctx.insert(b)
            // A has 1, 2, 4; B has 1, 2, 3, 4, 5. Chapter 2 was started on B.
            for n in [1.0, 2, 4] { ctx.insert(Chapter(manga: a, url: "/a/\(Int(n))", name: "A \(Int(n))", number: n, uploadDate: nil, scanlator: nil)) }
            for n in [1.0, 2, 3, 4, 5] {
                let ch = Chapter(manga: b, url: "/b/\(Int(n))", name: "B \(Int(n))", number: n, uploadDate: nil, scanlator: nil)
                if n == 2 { ch.lastPageRead = 3 }
                ctx.insert(ch)
            }
            a.mergedKeys = [b.key]; b.mergedInto = a.key
            try ctx.save()
            let got = a.readingChapters.reversed().map(\.name)
            let want = ["A 1", "B 2", "B 3", "A 4", "B 5"]
            log("MERGE order=\(got) \(got == want ? "OK" : "FAIL want \(want)")")
            log("MERGE unmerged=\(b.readingChapters.count == 5 && a.visibleChapters.count == 3 ? "OK" : "FAIL")")
        } catch { log("MERGE FAIL \(error)") }
        log("MERGE DONE")
    }

    /// `-ManakoAniListCheck`: Discover list, AniList matches for library titles, alternative-name search on Team X.
    static func aniListCheckIfRequested(context: ModelContext) async {
        guard args.contains("-ManakoAniListCheck") else { return }
        do {
            let t = try await AniList.list(.trending, country: .manhwa)
            log("AL trending manhwa: \(t.count): \(t.prefix(5).map(\.displayTitle))")
        } catch { log("AL list FAIL \(error)") }
        let lib = (try? context.fetch(FetchDescriptor<Manga>(predicate: #Predicate { $0.inLibrary }))) ?? []
        for m in lib.prefix(8) {
            let hit = await AniList.bestMatch(m.title)
            log("AL match '\(m.title.prefix(35))' → \(hit.map { "\($0.id) \($0.displayTitle) ★\($0.averageScore ?? 0)" } ?? "none")")
        }
        let names = await GlobalSearchView.otherNames("Omniscient Reader's Viewpoint", given: [])
        log("AL other names: \(names.prefix(6))")
        if let src = try? context.fetch(FetchDescriptor<InstalledSource>()).first(where: { $0.extensionPkg == "eu.kanade.tachiyomi.extension.ar.teamx" }) {
            for n in ["Omniscient Reader's Viewpoint"] + names.prefix(4) {
                let r = (try? await SourceRouter.search(src, query: n, page: 1, context: context).items) ?? []
                log("AL Team X '\(n)': \(r.count) \(r.prefix(2).map(\.title))")
            }
        }
        log("AL DONE")
    }

    /// `-ManakoRefreshLibrary`: run a library refresh (as pull-to-refresh does) and log its progress.
    static func refreshTestIfRequested(context: ModelContext) async {
        guard args.contains("-ManakoRefreshLibrary") else { return }
        let r = LibraryRefresh.shared
        let watcher = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                log("RF \(r.done)/\(r.total) now: \(r.current.map(\.title)) new: \(r.newChapters) failed: \(r.failures.count) eta: \(r.eta(now: .now).map { Int($0) } ?? -1)s")
            }
        }
        // Main-thread stall meter: a background thread pings the main queue every 50 ms.
        let hangs = HangMeter(); hangs.start()
        let t = Date()
        await r.run(context)
        watcher.cancel()
        let h = hangs.stop()
        log("RF HANGS worst \(h.worst) ms, stalls>250ms: \(h.over250), >1s: \(h.over1000)")
        // Same after a refresh: open History/Updates data and save once, as the reader does.
        let t2 = Date(); try? context.save(); log("RF save after: \(ms(t2)) ms")
        log("RF not due (skipped): \(r.notDue)")
        if let lib = try? context.fetch(FetchDescriptor<Manga>(predicate: #Predicate { $0.inLibrary })) {
            for m in lib.prefix(8) { log("RF schedule \(m.title.prefix(28)): every \(m.fetchInterval)d, next \(m.nextUpdate.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "-")") }
        }
        log("RF DONE \(r.done)/\(r.total) in \(ms(t)) ms, new \(r.newChapters) in \(r.updated.count) titles, failed \(r.failures.map { "\($0.title): \($0.error)" }.prefix(5))")
    }

    /// `-ManakoBackupTest`: plan M6 exit check on throwaway in-memory stores (the real library is never touched):
    /// 500-title library → encrypted Manako backup → restore into an empty store → compare; same via .tachibk;
    /// then Documents/test.tmb (a Tachimanga backup copied onto the phone) if present.
    static func backupTestIfRequested() async {
        guard args.contains("-ManakoBackupTest") else { return }
        func store() throws -> ModelContext {
            ModelContext(try ModelContainer(for: Manga.self, Chapter.self, InstalledSource.self, InstalledExtension.self, MangaCategory.self,
                                            configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
        }
        struct Sig: Equatable { var manga = 0, library = 0, chapters = 0, read = 0, pages = 0, history = 0, categories = "" }
        func sig(_ c: ModelContext) throws -> Sig {
            var g = Sig()
            for m in try c.fetch(FetchDescriptor<Manga>()) {
                g.manga += 1; if m.inLibrary { g.library += 1 }
                for ch in m.chapters { g.chapters += 1; if ch.read { g.read += 1 }; g.pages += ch.lastPageRead; if ch.lastRead != nil { g.history += 1 } }
            }
            // Category names in order, and how many titles are in each.
            let cats = try c.fetch(FetchDescriptor<MangaCategory>(sortBy: [SortDescriptor(\.order)]))
            let all = try c.fetch(FetchDescriptor<Manga>())
            g.categories = cats.map { cat in "\(cat.name):\(all.filter { $0.categoryIDs.contains(cat.id) }.count)" }.joined(separator: ",")
            return g
        }
        do {
            let a = try store()
            var rng = SystemRandomNumberGenerator()
            for i in 0..<500 {
                let m = Manga(sourceId: "\(1000 + i % 7)", url: "/series/\(i)", title: "Title \(i)", coverURL: "https://x/\(i).jpg")
                m.inLibrary = true; m.dateAdded = .now; m.genres = ["Action", "عربي"]
                a.insert(m)
                for k in 0..<30 {
                    let c = Chapter(manga: m, url: "/series/\(i)/\(k)", name: "Chapter \(k)", number: Double(k), uploadDate: .now, scanlator: k % 3 == 0 ? "Team A" : nil)
                    c.read = Bool.random(using: &rng); c.lastPageRead = c.read ? 0 : Int.random(in: 0...20, using: &rng)
                    if c.read || c.lastPageRead > 0 { c.lastRead = Date(timeIntervalSince1970: Double(Int.random(in: 1_700_000_000...1_790_000_000, using: &rng))) }
                    a.insert(c)
                }
            }
            // Three categories; titles spread over none, one or two of them.
            let cats = ["Reading", "Weekly", "مكتملة"].enumerated().map { MangaCategory(name: $0.element, order: $0.offset) }
            for c in cats { a.insert(c) }
            for (i, m) in try a.fetch(FetchDescriptor<Manga>()).enumerated() {
                if i % 3 == 1 { m.categoryIDs = [cats[0].id] }
                if i % 3 == 2 { m.categoryIDs = [cats[1].id, cats[2].id] }
            }
            try a.save()
            let original = try sig(a)
            var t = Date()
            let snap = try BackupService.capture(a)
            let file = try BackupService.encodeNative(snap, password: "test-pass")
            log("BK capture+encrypt \(ms(t)) ms, \(file.count / 1024) KB; original \(original)")
            do { _ = try BackupService.decode(file, password: "wrong"); log("BK FAIL: wrong password accepted") } catch BackupError.wrongPassword { log("BK wrong password rejected") }
            t = Date()
            let b = try store()
            _ = try BackupService.restore(try BackupService.decode(file, password: "test-pass"), into: b, applySettings: false)
            let restored = try sig(b)
            log("BK manako restore \(ms(t)) ms → \(restored) \(restored == original ? "MATCH" : "MISMATCH")")
            t = Date()
            let tb = try Gzip.compress(Tachibk.encode(snap))
            let c = try store()
            _ = try BackupService.restore(try BackupService.decode(tb, password: nil), into: c, applySettings: false)
            let viaMihon = try sig(c)
            log("BK tachibk \(tb.count / 1024) KB, restore \(ms(t)) ms → \(viaMihon) \(viaMihon == original ? "MATCH" : "MISMATCH")")
            // Restoring twice must not duplicate anything.
            _ = try BackupService.restore(try BackupService.decode(file, password: "test-pass"), into: b, applySettings: false)
            log("BK restore twice → \(try sig(b) == original ? "no duplicates" : "DUPLICATED")")
            let tmb = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("test.tmb")
            if let d = try? Data(contentsOf: tmb) {
                defer { try? FileManager.default.removeItem(at: tmb) }   // the owner's data: don't leave a copy around
                t = Date()
                let s = try BackupService.decode(d, password: nil)
                let decodeMs = ms(t); t = Date()
                let e = try store()
                let r = try BackupService.restore(s, into: e, applySettings: false)
                log("BK tachimanga decode \(decodeMs) ms, restore \(ms(t)) ms → \(try sig(e)); missing sources: \(r.missingSources.map(\.name))")
            }
            log(restored == original && viaMihon == original ? "BK OK" : "BK FAIL")
        } catch { log("BK FAIL: \(error)") }
        log("BK DONE")
    }

    /// `-ManakoDownloadTest <pkg>`: download the first chapter of the source's first popular title through the
    /// DownloadManager, then read every page back from disk the way the reader does.
    static func downloadTestIfRequested(context: ModelContext) async {
        guard let i = args.firstIndex(of: "-ManakoDownloadTest"), i + 1 < args.count else { return }
        let pkg = args[i + 1]
        do {
            guard let src = try context.fetch(FetchDescriptor<InstalledSource>()).first(where: { $0.extensionPkg == pkg }) else { log("DL FAIL: \(pkg) not installed"); return }
            let item = try await SourceRouter.home(src, latest: false, page: 1, context: context).items.first!
            let m = MangaRepository.upsert(sourceId: src.id, url: item.url, title: item.title, cover: item.cover, memo: item.memo, context: context)
            try await MangaRepository.refresh(m, context: context)
            guard let ch = m.visibleChapters.last else { log("DL FAIL: no chapters"); return }
            DownloadManager.shared.delete(ch)
            let t = Date()
            DownloadManager.shared.enqueue([ch])
            while ch.downloadedAt == nil {
                if let j = DownloadManager.shared.queue.first(where: { $0.id == ch.key }), let e = j.error { log("DL FAIL: \(e)"); return }
                try await Task.sleep(for: .milliseconds(300))
                if Date().timeIntervalSince(t) > 180 { log("DL FAIL: timeout"); return }
            }
            let pages = DownloadStore.pages(mangaKey: m.key, chapterURL: ch.url) ?? []
            let bytes = DownloadStore.size(of: DownloadStore.chapterDir(mangaKey: m.key, chapterURL: ch.url))
            log("DL \(m.title) / \(ch.name): \(pages.count) pages, \(bytes / 1024) KB, \(Int(Date().timeIntervalSince(t) * 1000)) ms")
            var ok = 0
            for p in pages { if (try? await PageImageLoader.load(p, source: nil, maxPixel: 1320)) != nil { ok += 1 } }   // source nil: no network path
            log("DL read back from disk: \(ok)/\(pages.count)")
            log(ok == pages.count && ok > 0 ? "DL OK" : "DL FAIL: unreadable pages")
        } catch { log("DL FAIL: \(error.localizedDescription)") }
        log("DL DONE")
    }

    /// `-ManakoMihonTest <pkg>`: add Keiyoushi, install <pkg>, then popular → update → pages → first image.
    static func mihonTestIfRequested(context: ModelContext) async {
        guard let i = args.firstIndex(of: "-ManakoMihonTest"), i + 1 < args.count else { return }
        let pkg = args[i + 1]
        let m = ExtensionManager.shared
        do {
            var t = Date()
            if m.repos.isEmpty { try await m.addRepo(ExtensionManager.keiyoushiRepoURL) } else { await m.refreshIndex() }
            log("repo index: \(m.available.count) extensions, \(ms(t)) ms")
            guard let ext = m.available.first(where: { $0.pkg == pkg }) else { log("MIHON FAIL: \(pkg) not in index"); return }
            t = Date()
            try await m.install(ext, context: context)
            log("installed \(ext.displayName) v\(ext.versionName) (signature verified), \(ms(t)) ms; JVM boot \(MihonHost.shared.bootMillis ?? -1) ms")
            let srcs = try context.fetch(FetchDescriptor<InstalledSource>()).filter { $0.extensionPkg == pkg }
            guard let s = srcs.first(where: { $0.lang == "en" }) ?? srcs.first else { log("MIHON FAIL: no sources"); return }
            log("sources registered: \(srcs.count); using \(s.name) [\(s.lang)]")
            t = Date()
            let pop = try await SourceRouter.home(s, latest: false, page: 1, context: context)
            log("popular: \(pop.items.count), \(ms(t)) ms; first=\(pop.items.first?.title ?? "-")")
            t = Date()
            let found = try await SourceRouter.search(s, query: "solo", page: 1, context: context)
            log("search 'solo': \(found.items.count), \(ms(t)) ms")
            for item in pop.items.prefix(6) {
                t = Date()
                let (d, chs) = try await SourceRouter.update(s, url: item.url, title: item.title, memo: item.memo, context: context)
                log("update: \(d?.title ?? item.title) chapters=\(chs.count) status=\(d?.status ?? "-"), \(ms(t)) ms")
                guard let ch = chs.first else { continue }
                t = Date()
                let pages = try await SourceRouter.pages(s, chapterURL: ch.url, memo: ch.memo, context: context)
                log("pages: \(pages.count), \(ms(t)) ms")
                if let p = pages.first {
                    t = Date()
                    let img = try await PageImageLoader.load(p, source: s, maxPixel: 1320)   // same path as the reader
                    log("image: \(ms(t)) ms, \(Int(img.size.width))x\(Int(img.size.height))")
                }
                break
            }
            log("MIHON OK")
        } catch {
            log("MIHON FAIL: \(error.localizedDescription)")
        }
        log("MIHON DONE")
    }

    /// Runs home → details → chapters → pages on every installed source and logs timings.
    static func selfTestIfRequested(context: ModelContext) async {
        guard args.contains("-ManakoSelfTest") else { return }
        let sources = (try? context.fetch(FetchDescriptor<InstalledSource>())) ?? []
        log("sources installed: \(sources.map(\.id))")
        for s in sources {
            let engine = JSSourceEngine.shared
            do {
                var t = Date()
                let home = try await engine.home(s, query: "popular", page: 1)
                log("[\(s.id)] home: \(home.items.count) items, hasNext=\(home.hasNext), \(ms(t)) ms; first=\(home.items.first?.title ?? "-")")
                t = Date()
                let latest = try await engine.home(s, query: "latest", page: 1)
                log("[\(s.id)] latest: \(latest.items.count) items, \(ms(t)) ms")
                t = Date()
                let search = try await engine.search(s, query: "solo", page: 1)
                log("[\(s.id)] search 'solo': \(search.items.count) items, \(ms(t)) ms; first=\(search.items.first?.title ?? "-")")
                var chs: [SChapter] = []
                for item in home.items.prefix(6) {
                    t = Date()
                    let d = try await engine.details(s, url: item.url)
                    log("[\(s.id)] details: title=\(d.title ?? "-") author=\(d.author ?? "-") genres=\(d.genres.prefix(4)) \(ms(t)) ms")
                    t = Date()
                    chs = try await engine.chapters(s, url: item.url)
                    log("[\(s.id)] chapters: \(chs.count), \(ms(t)) ms; newest=\(chs.first?.name ?? "-") #\(chs.first?.number ?? -1)")
                    if !chs.isEmpty { break }
                }
                guard let ch = chs.first else { continue }
                t = Date()
                let pages = try await engine.pages(s, url: ch.url)
                log("[\(s.id)] pages: \(pages.count), \(ms(t)) ms; first=\(pages.first?.url.prefix(80) ?? "-")")
                if let p = pages.first, let u = URL(string: p.url) {
                    t = Date()
                    let img = try await ImagePipeline.shared.image(url: u, referer: s.baseURL, maxPixel: 1320)
                    log("[\(s.id)] page image: \(Int(img.size.width))x\(Int(img.size.height)), \(ms(t)) ms")
                }
                log("[\(s.id)] SELFTEST OK")
            } catch {
                log("[\(s.id)] SELFTEST FAIL: \(error.localizedDescription) (\(error))")
            }
        }
        log("SELFTEST DONE")
    }

    private static func ms(_ t: Date) -> Int { Int(Date().timeIntervalSince(t) * 1000) }
    static func log(_ s: String) { print("MANAKO_SELFTEST \(s)") }
}
#endif

#if DEBUG
/// Measures how long the main queue takes to answer a ping (debug only).
nonisolated final class HangMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var running = true
    private var worst = 0, over250 = 0, over1000 = 0

    func start() {
        Thread.detachNewThread { [self] in
            while lock.withLock({ running }) {
                let sent = DispatchTime.now()
                let sem = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { sem.signal() }
                sem.wait()
                let ms = Int((DispatchTime.now().uptimeNanoseconds - sent.uptimeNanoseconds) / 1_000_000)
                lock.withLock {
                    worst = max(worst, ms)
                    if ms > 250 { over250 += 1 }
                    if ms > 1000 { over1000 += 1 }
                }
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
    }

    func stop() -> (worst: Int, over250: Int, over1000: Int) {
        lock.withLock { running = false; return (worst, over250, over1000) }
    }
}

/// Deterministic RNG for reproducible benchmark samples.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
#endif
