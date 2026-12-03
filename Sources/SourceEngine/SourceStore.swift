import Foundation
import SwiftData

/// Installs, updates and removes JS sources. Scripts live in
/// `Application Support/sources/<id>.js`; metadata in SwiftData (`InstalledSource`).
@MainActor
final class SourceStore {
    static let shared = SourceStore()

    let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("sources", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// 10 MB cap per script, as in HikariManga's SourceManager.
    private let maxScriptBytes = 10 * 1024 * 1024

    /// Installs/updates sources bundled with the app (for development and as defaults).
    func bootstrap(context: ModelContext) {
        guard let bundleDir = Bundle.main.url(forResource: "BundledSources", withExtension: nil),
              let files = try? FileManager.default.contentsOfDirectory(at: bundleDir, includingPropertiesForKeys: nil)
        else { return }
        for manifestURL in files where manifestURL.pathExtension == "json" {
            do {
                let manifest = try JSONDecoder().decode(SourceManifest.self, from: Data(contentsOf: manifestURL))
                let script = try String(contentsOf: bundleDir.appendingPathComponent(manifest.script), encoding: .utf8)
                let existing = try? fetch(id: manifest.id, context: context)
                if let existing, existing.version == manifest.version, FileManager.default.fileExists(atPath: scriptURL(existing).path) { continue }
                try install(manifest: manifest, script: script, context: context)
            } catch {
                print("Bundled source \(manifestURL.lastPathComponent) failed: \(error)")
            }
        }
    }

    /// Install from a manifest URL. `script` in the manifest may be relative to it.
    func install(fromManifestURL url: URL, context: ModelContext) async throws -> InstalledSource {
        let (mData, _) = try await URLSession.shared.data(from: url)
        let manifest = try JSONDecoder().decode(SourceManifest.self, from: mData)
        guard let scriptURL = URL(string: manifest.script, relativeTo: url)?.absoluteURL else {
            throw SourceError.scraper("Bad script path in manifest")
        }
        let (sData, _) = try await URLSession.shared.data(from: scriptURL)
        guard let script = String(data: sData, encoding: .utf8) else { throw SourceError.scraper("Script isn't UTF-8") }
        return try install(manifest: manifest, script: script, context: context)
    }

    @discardableResult
    func install(manifest: SourceManifest, script: String, context: ModelContext) throws -> InstalledSource {
        guard script.utf8.count <= maxScriptBytes else { throw SourceError.scraper("Script exceeds 10 MB") }
        guard manifest.id.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil else {
            throw SourceError.scraper("Invalid source id")
        }
        let fileName = "\(manifest.id).js"
        // Atomic write, like HikariManga.
        try Data(script.utf8).write(to: directory.appendingPathComponent(fileName), options: .atomic)

        let src: InstalledSource
        if let existing = try fetch(id: manifest.id, context: context) {
            existing.update(from: manifest)
            existing.scriptFileName = fileName
            src = existing
        } else {
            src = InstalledSource(manifest: manifest, scriptFileName: fileName)
            context.insert(src)
        }
        try context.save()
        JSSourceEngine.shared.reset(sourceId: manifest.id)
        return src
    }

    func uninstall(_ src: InstalledSource, context: ModelContext) throws {
        JSSourceEngine.shared.reset(sourceId: src.id)
        try? FileManager.default.removeItem(at: scriptURL(src))
        context.delete(src)
        try context.save()
    }

    func script(for src: InstalledSource) throws -> String {
        do { return try String(contentsOf: scriptURL(src), encoding: .utf8) }
        catch { throw SourceError.notInstalled(src.id) }
    }

    func scriptURL(_ src: InstalledSource) -> URL { directory.appendingPathComponent(src.scriptFileName) }

    /// Main-context lookups are cached: every library cover asked for its source on every redraw.
    private var mainCache: [String: InstalledSource] = [:]

    func fetch(id: String, context: ModelContext) throws -> InstalledSource? {
        let isMain = context === ManakoApp.sharedContainer.mainContext
        if isMain, let s = mainCache[id], !s.isDeleted, s.modelContext != nil { return s }
        let s = try context.fetch(FetchDescriptor<InstalledSource>(predicate: #Predicate { $0.id == id })).first
        if isMain { mainCache[id] = s }
        return s
    }
}
