import SwiftUI
import SwiftData
import WebKit

/// Mihon's Data and Advanced settings: what Manako keeps on the phone, with ways to clear it.
struct StorageView: View {
    @Environment(\.modelContext) private var context
    @AppStorage(SettingsKeys.clearCacheOnLaunch) private var clearOnLaunch = false
    @State private var sizes: [Part: Int64] = [:]
    @State private var message: String?
    @State private var confirmReset = false

    enum Part: String, CaseIterable, Identifiable {
        case pages, pageLists, translations, covers, downloads
        var id: String { rawValue }
        var label: String {
            switch self {
            case .pages: "Page cache"
            case .pageLists: "Chapter page lists"
            case .translations: "Translated pages"
            case .covers: "Covers"
            case .downloads: "Downloads"
            }
        }
        var dir: URL {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            switch self {
            case .pages: return DiskCache.pages.dir
            case .pageLists: return DiskCache.pageLists.dir
            case .translations: return caches.appendingPathComponent("translations", isDirectory: true)
            case .covers: return caches.appendingPathComponent("covers", isDirectory: true)
            case .downloads: return DownloadStore.root
            }
        }
    }

    var body: some View {
        Form {
            Section {
                ForEach(Part.allCases) { p in
                    LabeledContent(p.label) {
                        Text(sizes[p].map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "…")
                            .monospacedDigit()
                    }
                }
            } header: { Text("On this iPhone") } footer: {
                Text("Downloads are managed in More › Downloads. Covers of library titles download again when shown.")
            }
            Section {
                Button("Clear page cache") { clear([.pages, .pageLists], "Page cache cleared") }
                Button("Clear translated pages") { clear([.translations], "Translations cleared — pages translate again when opened") }
                Button("Clear covers") { clear([.covers], "Covers cleared") }
                Toggle("Clear page cache when the app starts", isOn: $clearOnLaunch)
            } header: { Text("Cache") }
            Section {
                Button("Clear cookies and website data") { Task { await clearCookies() } }
            } header: { Text("Network") } footer: {
                Text("Signs you out of sites and drops Cloudflare clearance; open the source again to pass the check. Mihon extensions keep their cookies until the app restarts.")
            }
            Section {
                Button("Reset reading mode of every title", role: .destructive) { confirmReset = true }
            } header: { Text("Library") } footer: {
                Text("Titles with their own reading mode go back to the default one.")
            }
        }
        .navigationTitle("Storage and data")
        .task { await measure() }
        .overlay(alignment: .bottom) {
            if let message {
                Text(message).font(.footnote.weight(.semibold)).padding(.horizontal, 14).padding(.vertical, 10)
                    .background(.regularMaterial, in: .capsule).padding(.bottom, 20)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut, value: message)
        .confirmationDialog("Reset reading mode of every title?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset", role: .destructive) { resetReaderSettings() }
        }
    }

    private func measure() async {
        let parts = Part.allCases
        let result = await Task.detached(priority: .utility) {
            Dictionary(uniqueKeysWithValues: parts.map { ($0, Self.size(of: $0.dir)) })
        }.value
        sizes = result
    }

    nonisolated private static func size(of dir: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]) else { return 0 }
        var total: Int64 = 0
        for case let f as URL in e {
            let v = try? f.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey])
            if v?.isRegularFile == true { total += Int64(v?.totalFileAllocatedSize ?? 0) }
        }
        return total
    }

    private func clear(_ parts: [Part], _ done: String) {
        for p in parts { Self.empty(p.dir) }
        show(done)
        Task { await measure() }
    }

    nonisolated static func empty(_ dir: URL) {
        for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: f)
        }
    }

    private func clearCookies() async {
        HTTPCookieStorage.shared.removeCookies(since: .distantPast)
        URLCache.shared.removeAllCachedResponses()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        await WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast)
        for id in await WKWebsiteDataStore.allDataStoreIdentifiers {
            await WKWebsiteDataStore(forIdentifier: id).removeData(ofTypes: types, modifiedSince: .distantPast)
        }
        JSSourceEngine.shared.reset()
        show("Cookies cleared")
    }

    private func resetReaderSettings() {
        let all = (try? context.fetch(FetchDescriptor<Manga>(predicate: #Predicate { $0.readingMode != nil }))) ?? []
        for m in all { m.readingMode = nil }
        try? context.save()
        show("Reset \(all.count) titles")
    }

    private func show(_ text: String) {
        message = text
        Task { try? await Task.sleep(for: .seconds(2)); message = nil }
    }
}
