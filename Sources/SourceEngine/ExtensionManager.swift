import Foundation
import SwiftData

/// One extension listed in a Mihon-format repository.
struct RepoExtension: Identifiable, Hashable, Sendable {
    var name: String
    var pkg: String
    var versionName: String
    var versionCode: Int
    var lib: String
    var jarURL: String?
    var apkURL: String?
    var iconURL: String?
    var contentWarning: String?
    var langs: [String]
    var sourceCount: Int
    /// Mihon source ids this extension provides (to find the extension for a restored title).
    var sourceIDs: [String] = []
    var repoURL: String
    var fingerprint: String
    var id: String { pkg }
    var isNSFW: Bool { (contentWarning ?? "").contains("MIXED") || (contentWarning ?? "").contains("ADULT") || (contentWarning ?? "").contains("NSFW") }
    var displayName: String { name.replacingOccurrences(of: "Tachiyomi: ", with: "") }
}

struct ExtensionRepo: Codable, Hashable, Identifiable, Sendable {
    var url: String          // repo.json URL
    var name: String
    var fingerprint: String  // signingKeyFingerprint
    var id: String { url }
}

/// Repositories, verified installs and per-launch loading of Mihon extensions (plan §3.2).
@MainActor
@Observable
final class ExtensionManager {
    static let shared = ExtensionManager()

    static let keiyoushiRepoURL = "https://raw.githubusercontent.com/keiyoushi/extensions/repo/repo.json"

    private(set) var repos: [ExtensionRepo] = []
    private(set) var available: [RepoExtension] = []
    private(set) var loadingIndex = false
    private(set) var lastError: String?
    private(set) var busy: Set<String> = []   // pkgs being installed
    private(set) var loadedPkgs: Set<String> = []

    let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("extensions", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    init() {
        if let d = UserDefaults.standard.data(forKey: SettingsKeys.extensionRepos),
           let r = try? JSONDecoder().decode([ExtensionRepo].self, from: d) { repos = r }
    }

    private func saveRepos() {
        UserDefaults.standard.set(try? JSONEncoder().encode(repos), forKey: SettingsKeys.extensionRepos)
    }

    // MARK: Repositories

    /// Add a repo by its `repo.json` URL (or an `index.pb` / `index.json` URL next to it).
    func addRepo(_ input: String) async throws {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasSuffix("index.pb") || s.hasSuffix("index.json") || s.hasSuffix("index.min.json") {
            s = s.replacingOccurrences(of: #"index(\.min)?\.(pb|json)$"#, with: "repo.json", options: .regularExpression)
        }
        // github.com/<o>/<r>/raw/<branch>/x → raw.githubusercontent.com/<o>/<r>/<branch>/x
        s = s.replacingOccurrences(of: #"^https://github\.com/([^/]+)/([^/]+)/raw/"#, with: "https://raw.githubusercontent.com/$1/$2/",
                                   options: .regularExpression)
        guard let url = URL(string: s) else { throw URLError(.badURL) }
        let (data, _) = try await URLSession.shared.data(from: url)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let meta = obj["meta"] as? [String: Any],
              let fp = meta["signingKeyFingerprint"] as? String
        else { throw MihonHost.HostError.bridge("Not a Mihon repository (repo.json without signingKeyFingerprint)", cloudflare: false) }
        let repo = ExtensionRepo(url: s, name: meta["name"] as? String ?? url.host() ?? "Repo", fingerprint: fp.lowercased())
        repos.removeAll { $0.url == repo.url }
        repos.append(repo)
        saveRepos()
        await refreshIndex()
    }

    func removeRepo(_ repo: ExtensionRepo) {
        repos.removeAll { $0.url == repo.url }
        saveRepos()
        available.removeAll { $0.repoURL == repo.url }
    }

    /// Fetch every repo's extension list. Uses the JSON index that sits next to repo.json
    /// (keiyoushi publishes `index.json` alongside the protobuf `index.pb`).
    func refreshIndex() async {
        loadingIndex = true; lastError = nil
        defer { loadingIndex = false }
        var all: [RepoExtension] = []
        for repo in repos {
            do { all += try await fetchIndex(repo) }
            catch { lastError = "\(repo.name): \(error.localizedDescription)" }
        }
        available = all.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    private func fetchIndex(_ repo: ExtensionRepo) async throws -> [RepoExtension] {
        guard let base = URL(string: repo.url)?.deletingLastPathComponent() else { return [] }
        let (data, _) = try await URLSession.shared.data(from: base.appendingPathComponent("index.json"))
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = (obj["extensionList"] as? [String: Any])?["extensions"] as? [[String: Any]]
        else { throw URLError(.cannotParseResponse) }
        return list.compactMap { e in
            guard let pkg = e["packageName"] as? String, let name = e["name"] as? String else { return nil }
            let res = e["resources"] as? [String: Any] ?? [:]
            let srcs = e["sources"] as? [[String: Any]] ?? []
            return RepoExtension(
                name: name, pkg: pkg,
                versionName: e["versionName"] as? String ?? "",
                versionCode: Int(e["versionCode"] as? String ?? "") ?? (e["versionCode"] as? Int ?? 0),
                lib: e["extensionLib"] as? String ?? "",
                jarURL: res["jarUrl"] as? String, apkURL: res["apkUrl"] as? String, iconURL: res["iconUrl"] as? String,
                contentWarning: e["contentWarning"] as? String,
                langs: Array(Set(srcs.compactMap { $0["language"] as? String })).sorted(),
                sourceCount: srcs.count,
                sourceIDs: srcs.compactMap { ($0["id"] as? String) ?? ($0["id"] as? NSNumber).map { $0.stringValue } },
                repoURL: repo.url, fingerprint: repo.fingerprint)
        }
    }

    // MARK: Install / uninstall

    func install(_ ext: RepoExtension, context: ModelContext) async throws {
        guard ManakoJVM.isAvailable else { throw MihonHost.HostError.unavailable("Mihon extensions run only on a real device.") }
        guard let jarS = ext.jarURL, let jarURL = URL(string: jarS) else {
            throw MihonHost.HostError.bridge("This repository doesn't publish a .jar for \(ext.displayName) (APK-only repos need dex2jar, not supported yet).", cloudflare: false)
        }
        busy.insert(ext.pkg); defer { busy.remove(ext.pkg) }

        let (tmp, resp) = try await URLSession.shared.download(from: jarURL)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 { throw URLError(.badServerResponse) }
        let staging = directory.appendingPathComponent("\(ext.pkg).jar.new")
        try? FileManager.default.removeItem(at: staging)
        try FileManager.default.moveItem(at: tmp, to: staging)

        // Verify inside the JVM: JarFile signature check + signer cert SHA-256 == repo fingerprint.
        let info = try await MihonHost.shared.call("inspect", ["jar": staging.path])
        let signer = (info["signer"] as? String ?? "").lowercased()
        guard signer == ext.fingerprint else {
            try? FileManager.default.removeItem(at: staging)
            throw MihonHost.HostError.bridge("Signature mismatch: \(ext.displayName) isn't signed by \(ext.repoURL)'s key.", cloudflare: false)
        }
        guard (info["pkg"] as? String) == ext.pkg, let factory = info["factory"] as? String, !factory.isEmpty else {
            try? FileManager.default.removeItem(at: staging)
            throw MihonHost.HostError.bridge("Unexpected package or missing extension class.", cloudflare: false)
        }

        let final = directory.appendingPathComponent("\(ext.pkg).jar")
        try? FileManager.default.removeItem(at: final)
        try FileManager.default.moveItem(at: staging, to: final)

        let loaded = try await MihonHost.shared.call("load", ["jar": final.path, "factory": factory])
        let sources = loaded["sources"] as? [[String: Any]] ?? []

        // Persist extension + its sources.
        let pkg = ext.pkg
        if let old = try context.fetch(FetchDescriptor<InstalledExtension>(predicate: #Predicate { $0.pkg == pkg })).first {
            context.delete(old)
        }
        context.insert(InstalledExtension(pkg: ext.pkg, name: ext.displayName, versionName: ext.versionName,
                                          versionCode: ext.versionCode, lib: ext.lib, factoryClass: factory,
                                          jarFileName: final.lastPathComponent, iconURL: ext.iconURL,
                                          nsfw: (info["nsfw"] as? Bool) ?? ext.isNSFW, repoURL: ext.repoURL, signerSHA256: signer))
        try syncSources(sources, ext: ext, iconURL: ext.iconURL, nsfw: ext.isNSFW, context: context)
        try context.save()
        loadedPkgs.insert(ext.pkg)
    }

    func uninstall(_ ext: InstalledExtension, context: ModelContext) throws {
        let pkg = ext.pkg
        for s in try context.fetch(FetchDescriptor<InstalledSource>(predicate: #Predicate { $0.extensionPkg == pkg })) {
            context.delete(s)
        }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(ext.jarFileName))
        context.delete(ext)
        try context.save()
        loadedPkgs.remove(pkg)
    }

    private func syncSources(_ sources: [[String: Any]], ext: RepoExtension, iconURL: String?, nsfw: Bool, context: ModelContext) throws {
        let pkg = ext.pkg
        let existing = try context.fetch(FetchDescriptor<InstalledSource>(predicate: #Predicate { $0.extensionPkg == pkg }))
        let keep = Set(sources.compactMap { $0["id"] as? String })
        for s in existing where !keep.contains(s.id) { context.delete(s) }
        let byID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for s in sources {
            guard let id = s["id"] as? String else { continue }
            let m = SourceManifest(id: id, name: s["name"] as? String ?? ext.displayName, lang: s["lang"] as? String ?? "all",
                                   version: ext.versionName, baseUrl: s["baseUrl"] as? String ?? "", icon: iconURL, nsfw: nsfw, script: "")
            if let src = byID[id] { src.update(from: m) } else {
                let src = InstalledSource(manifest: m, scriptFileName: "")
                src.kind = "mihon"; src.extensionPkg = pkg
                context.insert(src)
            }
        }
    }

    // MARK: Launch

    /// Boot the JVM and register every installed extension's sources. Called at app launch.
    func loadInstalled(context: ModelContext) async {
        guard ManakoJVM.isAvailable,
              let exts = try? context.fetch(FetchDescriptor<InstalledExtension>()), !exts.isEmpty else { return }
        for e in exts where !loadedPkgs.contains(e.pkg) {
            let jar = directory.appendingPathComponent(e.jarFileName)
            do {
                _ = try await MihonHost.shared.call("load", ["jar": jar.path, "factory": e.factoryClass])
                loadedPkgs.insert(e.pkg)
            } catch {
                lastError = "\(e.name): \(error.localizedDescription)"
            }
        }
    }

    /// Make sure the extension behind a source is loaded in this JVM session.
    func ensureLoaded(_ src: InstalledSource, context: ModelContext) async throws {
        guard let pkg = src.extensionPkg, !loadedPkgs.contains(pkg) else { return }
        guard let e = try context.fetch(FetchDescriptor<InstalledExtension>(predicate: #Predicate { $0.pkg == pkg })).first else {
            throw SourceError.notInstalled(pkg)
        }
        _ = try await MihonHost.shared.call("load", ["jar": directory.appendingPathComponent(e.jarFileName).path, "factory": e.factoryClass])
        loadedPkgs.insert(pkg)
    }
}
