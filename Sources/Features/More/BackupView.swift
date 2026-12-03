import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// More → Backup & restore (plan M6): Manako backups (optionally encrypted), Mihon `.tachibk` export, restore from
/// Manako / Mihon / Tachiyomi / Tachimanga (`.tmb`) files, daily automatic backups.
struct BackupView: View {
    @Environment(\.modelContext) private var context
    @AppStorage("autoBackup") private var autoBackup = true
    @State private var password = Keychain.backupPassword ?? ""
    @State private var encrypt = Keychain.backupPassword != nil
    @State private var exportDoc: BackupDocument?
    @State private var exportName = ""
    @State private var importing = false
    @State private var busy: String?
    @State private var pending: Data?            // encrypted file waiting for its password
    @State private var askPassword = false
    @State private var restorePassword = ""
    @State private var result: BackupService.RestoreResult?
    @State private var message: String?
    @State private var files: [URL] = []
    @State private var installing: Set<String> = []

    var body: some View {
        List {
            Section {
                Button { create(tachibk: false) } label: {
                    Label { VStack(alignment: .leading) { Text("Create backup"); Text("Library, reading progress and settings").font(.caption).foregroundStyle(.secondary) } }
                    icon: { Image(systemName: "plus.circle") }
                }
                Button { create(tachibk: true) } label: {
                    Label { VStack(alignment: .leading) { Text("Create Mihon backup (.tachibk)"); Text("Opens in Mihon, Tachiyomi forks and Tachimanga").font(.caption).foregroundStyle(.secondary) } }
                    icon: { Image(systemName: "arrow.up.doc") }
                }
                Button { importing = true } label: {
                    Label { VStack(alignment: .leading) { Text("Restore backup"); Text("Manako, Mihon/Tachiyomi (.tachibk) or Tachimanga (.tmb)").font(.caption).foregroundStyle(.secondary) } }
                    icon: { Image(systemName: "clock.arrow.circlepath") }
                }
            }
            .disabled(busy != nil)

            if let busy { Section { HStack { ProgressView(); Text(busy).foregroundStyle(.secondary) } } }

            if let r = result { resultSection(r) }

            Section {
                Toggle("Encrypt Manako backups", isOn: $encrypt)
                if encrypt {
                    SecureField("Password", text: $password).textContentType(.newPassword)
                    Button("Save password") { Keychain.backupPassword = password; message = "Password saved on this iPhone." }
                        .disabled(password.count < 4)
                }
            } footer: {
                Text("Encrypted with AES-256. Without the password the backup can't be restored, so keep it somewhere safe. Mihon backups are never encrypted (Mihon can't read encrypted files).")
            }
            .onChange(of: encrypt) { _, on in if !on { Keychain.backupPassword = nil; password = "" } }

            Section {
                Toggle("Daily automatic backup", isOn: $autoBackup)
                ForEach(files, id: \.self) { url in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(url.deletingPathExtension().lastPathComponent).font(.subheadline).lineLimit(1)
                            Text(ByteCountFormatter.string(fromByteCount: Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0), countStyle: .file))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }.buttonStyle(.borderless)
                    }
                    .contextMenu { Button("Restore") { restore(url) } }
                    .swipeActions { Button("Delete", role: .destructive) { try? FileManager.default.removeItem(at: url); reload() } }
                }
            } header: { Text("Backups on this iPhone") } footer: {
                Text("Kept in Files → On My iPhone → Manako → Backups (newest 7 automatic ones). Long-press one to restore it.")
            }
        }
        .navigationTitle("Backup & restore")
        .onAppear(perform: reload)
        .fileExporter(isPresented: Binding(get: { exportDoc != nil }, set: { if !$0 { exportDoc = nil } }),
                      document: exportDoc, contentType: .data, defaultFilename: exportName) { r in
            if case .failure(let e) = r { message = e.localizedDescription }
            exportDoc = nil
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .zip, .item]) { r in
            if case .success(let url) = r { restore(url) }
        }
        .alert("Backup password", isPresented: $askPassword) {
            SecureField("Password", text: $restorePassword)
            Button("Restore") { if let d = pending { run(d, password: restorePassword) } }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: { Text("This backup is encrypted.") }
        .alert("Backup", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") { message = nil }
        } message: { Text(message ?? "") }
    }

    @ViewBuilder private func resultSection(_ r: BackupService.RestoreResult) -> some View {
        Section("Restored") {
            LabeledContent("New titles", value: "\(r.added)")
            LabeledContent("Updated titles", value: "\(r.merged)")
            LabeledContent("Chapters added", value: "\(r.chapters)")
            if !r.missingSources.isEmpty {
                let exts = BackupService.extensionsFor(r.missingSources)
                Text("These sources aren't installed, so their titles can't load yet: \(r.missingSources.map(\.name).joined(separator: ", ")).")
                    .font(.footnote).foregroundStyle(.secondary)
                ForEach(exts) { ext in
                    Button {
                        installing.insert(ext.pkg)
                        Task {
                            do { try await ExtensionManager.shared.install(ext, context: context) } catch { message = error.localizedDescription }
                            installing.remove(ext.pkg)
                            if let res = result { result = BackupService.recheck(res, context: context) }
                        }
                    } label: {
                        HStack { Text("Install \(ext.displayName)"); Spacer(); if installing.contains(ext.pkg) { ProgressView() } }
                    }
                    .disabled(installing.contains(ext.pkg))
                }
                if exts.isEmpty {
                    Text("None of your extension repos provide them. Add the repo in Browse → Extensions, then restore again.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func reload() {
        files = ((try? FileManager.default.contentsOfDirectory(at: BackupService.backupDir, includingPropertiesForKeys: [.fileSizeKey])) ?? [])
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    private func create(tachibk: Bool) {
        busy = "Creating backup…"
        defer { busy = nil }
        do {
            let s = try BackupService.capture(context)
            let data = tachibk ? try Gzip.compress(Tachibk.encode(s))
                               : try BackupService.encodeNative(s, password: encrypt ? Keychain.backupPassword : nil)
            let name = BackupService.fileName(tachibk: tachibk)
            try data.write(to: BackupService.backupDir.appendingPathComponent(name), options: .atomic)
            reload()
            exportName = name
            exportDoc = BackupDocument(data: data)
        } catch { message = error.localizedDescription }
    }

    private func restore(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do { run(try Data(contentsOf: url), password: Keychain.backupPassword) } catch { message = error.localizedDescription }
    }

    private func run(_ data: Data, password: String?) {
        busy = "Restoring…"
        Task {
            // Let the spinner draw before the (main-actor) merge starts.
            try? await Task.sleep(for: .milliseconds(50))
            defer { busy = nil }
            do {
                let snapshot = try await Task.detached { try BackupService.decodeOffMain(data, password: password) }.value
                if ExtensionManager.shared.available.isEmpty { await ExtensionManager.shared.refreshIndex() }
                result = try BackupService.restore(snapshot, into: context)
                pending = nil; restorePassword = ""
            } catch BackupError.needsPassword {
                pending = data; askPassword = true
            } catch BackupError.wrongPassword {
                pending = data; restorePassword = ""; message = BackupError.wrongPassword.localizedDescription
            } catch { message = error.localizedDescription }
        }
    }
}

struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
