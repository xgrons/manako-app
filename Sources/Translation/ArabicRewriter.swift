import Foundation
import FoundationModels

/// Post-edits Apple Translation's Arabic with Apple's on-device language model (Apple Intelligence): the page's
/// bubbles go in together, in reading order, with their original text, so the model can fix literal or mixed
/// constructions («يجب عليك الانتظار … ثم اخرج») into natural scanlation-style dialogue. Offline and free; falls
/// back to the draft when the model is unavailable, refuses, or returns something unusable.
nonisolated enum ArabicRewriter {
    @Generable
    struct Line {
        var id: Int
        @Guide(description: "The rewritten Arabic line")
        var arabic: String
    }

    @Generable
    struct Page {
        @Guide(description: "One entry per input line, same ids")
        var lines: [Line]
    }

    struct Input: Sendable { var id: Int; var original: String; var draft: String }

    static let instructions = """
    You edit Arabic translations of Korean, Japanese, Chinese and English webtoon/manhwa speech bubbles, \
    the way Arabic scanlation teams write them. For every line you get the original text and a machine \
    translation (draft). Rewrite the draft into natural, fluent Modern Standard Arabic dialogue:
    - Keep the meaning of the original exactly. Do not add, explain or drop anything.
    - Short, spoken sentences. Prefer direct forms: an order is an imperative («انتظر»), not «يجب عليك أن».
    - Keep one consistent construction per sentence; fix mixed or literal word order.
    - Keep names, numbers and terms as the draft writes them.
    - Keep the punctuation style: ؟ ! … and ، .
    - Lines belong to one page in reading order; use the neighbouring lines as context.
    Return every id exactly once.
    """

    enum Status: Sendable { case ready, unavailable(String) }

    /// Arabic isn't in the model's supported languages (iOS 27.2), but it writes Arabic; only the model itself
    /// has to be available.
    static func status() -> Status {
        switch SystemLanguageModel.default.availability {
        case .available: return .ready
        case .unavailable(.deviceNotEligible): return .unavailable("This iPhone doesn't support Apple Intelligence.")
        case .unavailable(.appleIntelligenceNotEnabled): return .unavailable("Turn on Apple Intelligence in Settings to use this.")
        case .unavailable(.modelNotReady): return .unavailable("Apple Intelligence is still downloading its model.")
        case .unavailable(let r): return .unavailable("Apple Intelligence isn't available (\(r)).")
        }
    }

    static var isReady: Bool { if case .ready = status() { return true } else { return false } }

    static var statusText: String {
        switch status() {
        case .ready: return "Apple Intelligence is ready."
        case .unavailable(let why): return why
        }
    }

    /// id → rewritten Arabic. Lines the model left out or emptied keep their draft.
    @concurrent static func rewrite(_ lines: [Input], glossary: Glossary?) async throws -> [Int: String] {
        guard !lines.isEmpty else { return [:] }
        var extra = ""
        if let g = glossary {
            extra = "\nAlways use these renderings:\n" + g.pairs.map { "\($0.from) → \($0.to)" }.joined(separator: "\n")
        }
        let session = LanguageModelSession(instructions: instructions + extra)
        let prompt = lines.map { "id \($0.id)\noriginal: \($0.original)\ndraft: \($0.draft)" }.joined(separator: "\n\n")
        let r = try await session.respond(to: prompt, generating: Page.self,
                                          options: GenerationOptions(sampling: .greedy))
        let byId = Dictionary(r.content.lines.map { ($0.id, $0.arabic.trimmingCharacters(in: .whitespacesAndNewlines)) },
                              uniquingKeysWith: { a, _ in a })
        var out: [Int: String] = [:]
        for l in lines {
            guard let a = byId[l.id], !a.isEmpty, a.unicodeScalars.contains(where: { (0x0600...0x06FF).contains($0.value) }),
                  a.count < l.draft.count * 2 + 20 else { continue }
            out[l.id] = a
        }
        return out
    }
}
