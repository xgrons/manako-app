import Foundation

/// Async Swift face of the embedded JVM (`ManakoJVM` → `ManakoBridge`).
/// Every call is JSON in / JSON out and runs serially on the JVM's own thread.
@MainActor
@Observable
final class MihonHost {
    static let shared = MihonHost()

    enum HostError: LocalizedError {
        case unavailable(String)
        case bridge(String, cloudflare: Bool)
        var errorDescription: String? {
            switch self {
            case .unavailable(let m): m
            case .bridge(let m, _): m
            }
        }
    }

    private(set) var isRunning = false
    private(set) var bootError: String?
    @ObservationIgnored private var booting: Task<Void, Error>?
    /// JVM boot time, for the Extensions screen.
    private(set) var bootMillis: Int?

    var isAvailable: Bool { ManakoJVM.isAvailable }

    func start() async throws {
        if isRunning { return }
        if let booting { return try await booting.value }
        let t0 = Date()
        let task = Task<Void, Error> {
            let err: String? = await withCheckedContinuation { c in
                ManakoJVM.shared().start { c.resume(returning: $0) }
            }
            if let err { throw HostError.unavailable(err) }
        }
        booting = task
        defer { booting = nil }
        do {
            try await task.value
            isRunning = true
            bootMillis = Int(Date().timeIntervalSince(t0) * 1000)
        } catch {
            bootError = error.localizedDescription
            throw error
        }
    }

    /// Calls `ManakoBridge.call(op, args)`; throws on `{"ok":false}`.
    func call(_ op: String, _ args: [String: Any]) async throws -> [String: Any] {
        try await start()
        let json = String(data: try JSONSerialization.data(withJSONObject: args), encoding: .utf8)!
        let raw: String? = await withCheckedContinuation { c in
            ManakoJVM.shared().call(op, json: json) { c.resume(returning: $0) }
        }
        guard let raw, let data = raw.data(using: .utf8),
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw HostError.bridge("No response from the extension runtime", cloudflare: false) }
        if (obj["ok"] as? Bool) != true {
            throw HostError.bridge(obj["error"] as? String ?? "Extension error", cloudflare: (obj["cloudflare"] as? Bool) ?? false)
        }
        return obj
    }

    /// `call`, decoded straight into `T` on a background thread (the main thread only sends the request).
    func callDecoded<T: Decodable & Sendable>(_ op: String, _ args: [String: Any], as: T.Type) async throws -> T {
        try await start()
        let json = String(data: try JSONSerialization.data(withJSONObject: args), encoding: .utf8)!
        let raw: String? = await withCheckedContinuation { c in
            ManakoJVM.shared().call(op, json: json) { c.resume(returning: $0) }
        }
        guard let raw else { throw HostError.bridge("No response from the extension runtime", cloudflare: false) }
        return try await Self.decode(raw, as: T.self)
    }

    private nonisolated struct Envelope: Decodable { var ok: Bool; var error: String?; var cloudflare: Bool? }

    @concurrent private nonisolated static func decode<T: Decodable & Sendable>(_ raw: String, as: T.Type) async throws -> T {
        let data = Data(raw.utf8)
        guard let env = try? JSONDecoder().decode(Envelope.self, from: data) else {
            throw HostError.bridge("No response from the extension runtime", cloudflare: false)
        }
        guard env.ok else { throw HostError.bridge(env.error ?? "Extension error", cloudflare: env.cloudflare ?? false) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// Same as `call` but returns the raw JSON bytes for Decodable models.
    func callData(_ op: String, _ args: [String: Any]) async throws -> Data {
        try JSONSerialization.data(withJSONObject: try await call(op, args))
    }

    func bytes(_ op: String, _ args: [String: Any]) async throws -> Data {
        try await start()
        let json = String(data: try JSONSerialization.data(withJSONObject: args), encoding: .utf8)!
        let d: Data? = await withCheckedContinuation { c in
            ManakoJVM.shared().callBytes(op, json: json) { c.resume(returning: $0) }
        }
        guard let d else { throw HostError.bridge("Image download failed", cloudflare: false) }
        return d
    }
}
