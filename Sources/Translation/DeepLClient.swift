import Foundation
import Security

/// The official DeepL API (https://developers.deepl.com). Free keys end in ":fx" and use api-free.deepl.com
/// (500,000 characters a month); others use api.deepl.com. The key lives in the Keychain, never in settings or code.
nonisolated enum DeepLClient {
    enum Failure: LocalizedError {
        case noKey, badKey, quotaExceeded, tooManyRequests, server(Int), unsupported(String)
        var errorDescription: String? {
            switch self {
            case .noKey: "No DeepL key. Add one in Settings → Translation."
            case .badKey: "DeepL rejected the key."
            case .quotaExceeded: "This month's DeepL characters are used up."
            case .tooManyRequests: "DeepL is busy; try again in a moment."
            case .server(let c): "DeepL error \(c)."
            case .unsupported(let l): "DeepL doesn't translate \(l)."
            }
        }
    }

    // MARK: Key (Keychain)

    private static let account = "deepl-api-key"
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.manako.translation", kSecAttrAccount as String: account]
    }

    static var key: String? {
        get {
            var q = query; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
            var out: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
            let k = String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return k.isEmpty ? nil : k
        }
        set {
            SecItemDelete(query as CFDictionary)
            guard let v = newValue?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return }
            var q = query
            q[kSecValueData as String] = Data(v.utf8)
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(q as CFDictionary, nil)
        }
    }

    private static func base(_ key: String) -> URL {
        URL(string: key.hasSuffix(":fx") ? "https://api-free.deepl.com" : "https://api.deepl.com")!
    }

    // MARK: Languages

    static func sourceCode(_ lang: String) -> String? {
        let l = lang.lowercased()
        if l.hasPrefix("ko") { return "KO" }
        if l.hasPrefix("ja") { return "JA" }
        if l.hasPrefix("zh") { return "ZH" }
        if l.hasPrefix("en") { return "EN" }
        return nil
    }

    static func targetCode(_ lang: String) -> String? {
        let l = lang.lowercased()
        if l.hasPrefix("ar") { return "AR" }
        if l.hasPrefix("en") { return "EN-US" }
        return nil
    }

    // MARK: Calls

    private struct Response: Decodable { struct T: Decodable { var text: String }; var translations: [T] }
    struct Usage: Decodable { var character_count: Int; var character_limit: Int }

    private static func check(_ resp: URLResponse) throws {
        guard let http = resp as? HTTPURLResponse else { throw Failure.server(0) }
        switch http.statusCode {
        case 200..<300: return
        case 401, 403: throw Failure.badKey
        case 456: throw Failure.quotaExceeded
        case 429: throw Failure.tooManyRequests
        default: throw Failure.server(http.statusCode)
        }
    }

    /// Translates `texts` in one request, in order. `context` (the page's other text) helps DeepL pick the right
    /// meaning and isn't itself translated.
    static func translate(_ texts: [String], source: String, target: String, context: String? = nil) async throws -> [String] {
        // The API takes at most 50 texts per request.
        guard texts.count <= 50 else {
            var out: [String] = []
            for start in stride(from: 0, to: texts.count, by: 50) {
                out += try await translate(Array(texts[start..<min(start + 50, texts.count)]), source: source, target: target, context: context)
            }
            return out
        }
        guard let key else { throw Failure.noKey }
        guard let tgt = targetCode(target) else { throw Failure.unsupported(target) }
        var body: [String: Any] = ["text": texts, "target_lang": tgt]
        if let src = sourceCode(source) { body["source_lang"] = src }
        if let context, !context.isEmpty { body["context"] = String(context.prefix(2000)) }
        var req = URLRequest(url: base(key).appendingPathComponent("v2/translate"))
        req.httpMethod = "POST"
        req.setValue("DeepL-Auth-Key \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        req.timeoutInterval = 20
        let (data, resp) = try await URLSession.shared.data(for: req)
        try check(resp)
        let r = try JSONDecoder().decode(Response.self, from: data)
        guard r.translations.count == texts.count else { throw Failure.server(200) }
        return r.translations.map(\.text)
    }

    /// Characters used and allowed this billing period.
    static func usage() async throws -> Usage {
        guard let key else { throw Failure.noKey }
        var req = URLRequest(url: base(key).appendingPathComponent("v2/usage"))
        req.setValue("DeepL-Auth-Key \(key)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 15
        let (data, resp) = try await URLSession.shared.data(for: req)
        try check(resp)
        return try JSONDecoder().decode(Usage.self, from: data)
    }
}

/// Which service translates pages.
nonisolated enum TranslationService: String, CaseIterable, Identifiable, Sendable {
    case apple, deepl
    var id: String { rawValue }
    var label: String { self == .apple ? "Apple (on device)" : "DeepL (online)" }
    static var current: TranslationService {
        TranslationService(rawValue: UserDefaults.standard.string(forKey: "translationService") ?? "") ?? .apple
    }
    /// DeepL is used only when it's chosen and a key is saved.
    static var usesDeepL: Bool { current == .deepl && DeepLClient.key != nil }
}
