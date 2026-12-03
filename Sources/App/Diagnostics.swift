import Foundation
import MetricKit

/// MetricKit (plan M6): iOS delivers daily performance metrics and crash/hang diagnostics; they're kept as JSON in
/// Documents/Diagnostics (visible in Files) so problems on the phone can be looked at later.
final class Diagnostics: NSObject, MXMetricManagerSubscriber {
    static let shared = Diagnostics()

    nonisolated static var dir: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Diagnostics", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    func start() { MXMetricManager.shared.add(self) }

    nonisolated func didReceive(_ payloads: [MXMetricPayload]) {
        for p in payloads { Self.save(p.jsonRepresentation(), prefix: "metrics") }
    }

    nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for p in payloads { Self.save(p.jsonRepresentation(), prefix: "diagnostics") }
    }

    nonisolated private static func save(_ data: Data, prefix: String) {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        try? data.write(to: dir.appendingPathComponent("\(prefix)_\(f.string(from: .now)).json"), options: .atomic)
    }
}
