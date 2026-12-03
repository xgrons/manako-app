import Foundation
import Translation

/// Apple Translation, on device (plan §2.7 rules 1–4). One `TranslationSession` per language pair (sessions are
/// single-pair), created per batch with `init(installedSource:target:)` (iOS 26). When a pair isn't downloaded yet we throw
/// `.needsDownload` so the reader can present Apple's download sheet via `.translationTask`.
@MainActor
final class TranslationCoordinator {
    static let shared = TranslationCoordinator()

    enum TranslateError: LocalizedError {
        case needsDownload(source: String, target: String)
        case unsupported(source: String, target: String)
        var errorDescription: String? {
            switch self {
            case .needsDownload(let s, let t): "The \(Self.name(s)) → \(Self.name(t)) translation model isn't downloaded yet."
            case .unsupported(let s, let t): "\(Self.name(s)) → \(Self.name(t)) isn't supported by on-device translation."
            }
        }
        static func name(_ code: String) -> String { Locale.current.localizedString(forIdentifier: code) ?? code }
    }

    private var status: [String: LanguageAvailability.Status] = [:]
    /// Why the last page fell back from DeepL to Apple (shown in Settings).
    private(set) var lastDeepLError: String?
    /// Memory cache: "src>tgt|text" → translation (plan: cache per session).
    private var cache: [String: String] = [:]

    func availability(source: String, target: String) async -> LanguageAvailability.Status {
        let key = "\(source)>\(target)"
        if let s = status[key], s == .installed { return s }
        let s = await LanguageAvailability().status(from: Locale.Language(identifier: source), to: Locale.Language(identifier: target))
        status[key] = s
        return s
    }

    /// Call after Apple's download sheet finishes so the next check re-queries.
    func invalidate(source: String, target: String) { status["\(source)>\(target)"] = nil }

    /// Translate the items' source text into `target`, grouped by source language. Returns id → translation.
    /// Items already in the target language, skipped (SFX) items and unknown languages are left alone.
    func translate(_ items: [PageTextItem], target: String, includeSkipped: Bool = false) async throws -> [Int: String] {
        try await translate(items, target: target, includeSkipped: includeSkipped, onPartial: nil)
    }

    /// Same, streaming: `onPartial` gets the results so far every few responses (progressive bubbles).
    func translate(_ items: [PageTextItem], target: String, includeSkipped: Bool = false,
                   onPartial: (@MainActor ([Int: String]) -> Void)?) async throws -> [Int: String] {
        var out: [Int: String] = [:]
        let todo = items.filter { ($0.sourceLanguage ?? "") != "" && !($0.sourceLanguage!.hasPrefix(target)) && (includeSkipped || !$0.skipped) }
        let deepl = TranslationService.usesDeepL
        let svc = deepl ? "deepl|" : ""
        for (lang, group) in Dictionary(grouping: todo, by: { $0.sourceLanguage! }) {
            var pending: [PageTextItem] = []
            for it in group {
                if let c = cache["\(svc)\(lang)>\(target)|\(it.source)"] { out[it.id] = c } else { pending.append(it) }
            }
            if !out.isEmpty { onPartial?(out) }
            guard !pending.isEmpty else { continue }
            // DeepL (online) when chosen: the page's bubbles in one request, the rest of the page as context.
            // Any failure (offline, quota, key) falls back to Apple for this page.
            if deepl, DeepLClient.sourceCode(lang) != nil {
                do {
                    let texts = pending.map(\.source)
                    let context = group.map(\.source).joined(separator: "\n")
                    let result = try await DeepLClient.translate(texts, source: lang, target: target, context: context)
                    for (it, t) in zip(pending, result) { out[it.id] = t; cache["\(svc)\(lang)>\(target)|\(it.source)"] = t }
                    lastDeepLError = nil
                    onPartial?(out)
                    continue
                } catch {
                    lastDeepLError = error.localizedDescription
                }
            }
            switch await availability(source: lang, target: target) {
            case .installed: break
            case .supported: throw TranslateError.needsDownload(source: lang, target: target)
            default: continue   // unsupported pair: leave untranslated
            }
            let src = Dictionary(pending.map { ($0.id, $0.source) }, uniquingKeysWith: { a, _ in a })
            var last = Date.distantPast, unsent = 0
            for try await (id, text) in Self.stream(source: lang, target: target, texts: pending.map { ($0.id, $0.source) }) {
                out[id] = text
                if let s = src[id] { cache["\(lang)>\(target)|\(s)"] = text }
                unsent += 1
                if Date().timeIntervalSince(last) > 0.15 { onPartial?(out); last = Date(); unsent = 0 }
            }
            if unsent > 0 { onPartial?(out) }
        }
        return out
    }

    /// Session work off the main actor. TranslationSession isn't Sendable, so it lives in `SessionPool` and is only
    /// touched inside the detached task; plain (id, text) pairs cross back. One batch request per page, streamed
    /// (`translate(batch:)`), on a session reused across pages — creating a session per chunk cost seconds per page.
    nonisolated static var lanes: Int { max(1, UserDefaults.standard.integer(forKey: "translateLanes").nonZero ?? 1) }

    nonisolated private static func stream(source: String, target: String, texts: [(Int, String)]) -> AsyncThrowingStream<(Int, String), Error> {
        AsyncThrowingStream { cont in
            let task = Task.detached(priority: .userInitiated) {
                let key = "\(source)>\(target)"
                // Apple's models translate one request at a time per session; several sessions run in parallel.
                // Round-robin so each lane starts with the first bubbles in reading order.
                let lanes = min(Self.lanes, texts.count)
                do {
                    try await withThrowingTaskGroup(of: Void.self) { group in
                        for lane in 0..<lanes {
                            let mine = stride(from: lane, to: texts.count, by: lanes).map { texts[$0] }
                            group.addTask {
                                let session = try SessionPool.shared.take(key) {
                                    try TranslationSession(installedSource: Locale.Language(identifier: source), target: Locale.Language(identifier: target))
                                }
                                let requests = mine.map { TranslationSession.Request(sourceText: $0.1, clientIdentifier: String($0.0)) }
                                for try await r in session.translate(batch: requests) {
                                    if let id = r.clientIdentifier.flatMap(Int.init) { cont.yield((id, r.targetText)) }
                                }
                                SessionPool.shared.put(key, session)
                            }
                        }
                        try await group.waitForAll()
                    }
                    cont.finish()
                } catch { cont.finish(throwing: error) }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }
}

/// Reusable translation sessions, one per language pair, handed out exclusively (take/put).
nonisolated final class SessionPool: @unchecked Sendable {
    static let shared = SessionPool()
    private let lock = NSLock()
    private var idle: [String: [TranslationSession]] = [:]

    func take(_ key: String, make: () throws -> TranslationSession) rethrows -> TranslationSession {
        lock.lock()
        let s = idle[key]?.popLast()
        lock.unlock()
        return try s ?? make()
    }

    func put(_ key: String, _ s: TranslationSession) {
        lock.lock(); idle[key, default: []].append(s); lock.unlock()
    }
}

extension Int { nonisolated var nonZero: Int? { self == 0 ? nil : self } }
