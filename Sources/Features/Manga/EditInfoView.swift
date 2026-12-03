import SwiftUI
import SwiftData
import PhotosUI

/// Edit a title's info (forks) and pick its cover from Photos (Mihon). Edited text survives library updates;
/// "Reset" goes back to the source's.
struct EditInfoView: View {
    let manga: Manga
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var author = ""
    @State private var artist = ""
    @State private var status = ""
    @State private var summary = ""
    @State private var photo: PhotosPickerItem?
    @State private var working = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Cover") {
                    HStack(spacing: 14) {
                        RemoteImage(url: manga.shownCover, maxPixel: 200)
                            .frame(width: 70, height: 100).clipShape(.rect(cornerRadius: 8))
                        VStack(alignment: .leading, spacing: 10) {
                            PhotosPicker("Choose from Photos", selection: $photo, matching: .images)
                            if manga.customCover != nil {
                                Button("Use the source's cover", role: .destructive) { resetCover() }
                            }
                        }
                    }
                }
                Section("Info") {
                    TextField("Title", text: $title)
                    TextField("Author", text: $author)
                    TextField("Artist", text: $artist)
                    Picker("Status", selection: $status) {
                        Text("Unknown").tag("")
                        ForEach(["Ongoing", "Completed", "Hiatus", "Cancelled"], id: \.self) { Text($0).tag($0) }
                    }
                }
                Section("Description") {
                    TextEditor(text: $summary).frame(minHeight: 140)
                }
                if manga.infoEdited {
                    Section {
                        Button("Reset to the source's info", role: .destructive) { Task { await reset() } }
                    }
                }
            }
            .disabled(working)
            .navigationTitle("Edit info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled(title.trimmingCharacters(in: .whitespaces).isEmpty) }
            }
            .onAppear {
                title = manga.title; author = manga.author ?? ""; artist = manga.artist ?? ""
                summary = manga.summary ?? ""
                let s = (manga.status ?? "").capitalized
                status = ["Ongoing", "Completed", "Hiatus", "Cancelled"].contains(s) ? s : ""
            }
            .onChange(of: photo) { _, item in Task { await useCover(item) } }
        }
    }

    private func save() {
        func clean(_ s: String) -> String? { let t = s.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? nil : t }
        let changed = title != manga.title || clean(author) != manga.author || clean(artist) != manga.artist
            || clean(summary) != manga.summary || (clean(status)?.lowercased() != manga.status?.lowercased())
        if changed {
            manga.title = clean(title) ?? manga.title
            manga.author = clean(author); manga.artist = clean(artist); manga.summary = clean(summary)
            manga.status = clean(status)
            manga.infoEdited = true
        }
        try? context.save()
        dismiss()
    }

    private func useCover(_ item: PhotosPickerItem?) async {
        guard let item, let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data),
              let jpg = img.jpegData(compressionQuality: 0.9) else { return }
        let name = "\(DownloadStore.hash(manga.key))-\(Int(Date().timeIntervalSince1970)).jpg"
        guard (try? jpg.write(to: Manga.customCoverDir.appendingPathComponent(name), options: .atomic)) != nil else { return }
        if let old = manga.customCover { try? FileManager.default.removeItem(at: Manga.customCoverDir.appendingPathComponent(old)) }
        manga.customCover = name
        try? context.save()
    }

    private func resetCover() {
        if let old = manga.customCover { try? FileManager.default.removeItem(at: Manga.customCoverDir.appendingPathComponent(old)) }
        manga.customCover = nil
        try? context.save()
    }

    private func reset() async {
        working = true
        defer { working = false }
        manga.infoEdited = false
        _ = try? await MangaRepository.refresh(manga, context: context)
        title = manga.title; author = manga.author ?? ""; artist = manga.artist ?? ""; summary = manga.summary ?? ""
        status = (manga.status ?? "").capitalized
    }
}
