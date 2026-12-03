import SwiftUI

/// One translated bubble from the benchmark run, for the owner to rate (plan §2.8 human score).
nonisolated struct BenchSample: Codable, Identifiable, Sendable {
    var id: String
    var lang: String
    var source: String
    var translation: String
    var rating: Int?
    /// DeepL's translation of the same text, for comparison, and its rating.
    var deepl: String? = nil
    var ratingDeepL: Int? = nil
}

/// Benchmark samples on disk: Documents/bench/samples.json plus `<id>-o.png` (original) and `<id>-t.png` (translated).
nonisolated enum BenchStore {
    static var directory: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("bench") }
    static func load() -> [BenchSample] {
        (try? JSONDecoder().decode([BenchSample].self, from: Data(contentsOf: directory.appendingPathComponent("samples.json")))) ?? []
    }
    static func save(_ s: [BenchSample]) {
        if let d = try? JSONEncoder().encode(s) { try? d.write(to: directory.appendingPathComponent("samples.json"), options: .atomic) }
    }
    static func image(_ id: String, translated: Bool) -> UIImage? {
        UIImage(contentsOfFile: directory.appendingPathComponent("\(id)-\(translated ? "t" : "o").png").path)
    }
}

/// Rate each sampled bubble 1–5: original on top, translation below. Ratings are saved as you go.
struct RateTranslationsView: View {
    @State private var samples: [BenchSample] = BenchStore.load()
    @State private var index = 0
    @State private var fetching = false
    @State private var fetchError: String?

    private var rated: Int { samples.filter { $0.rating != nil }.count }

    var body: some View {
        Group {
            if samples.isEmpty {
                EmptyStateView(face: "(・_・)", message: "No benchmark samples yet.")
            } else {
                let s = samples[index]
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("\(index + 1) of \(samples.count) · \(s.lang.uppercased()) · \(rated) rated")
                            .font(.footnote).foregroundStyle(.secondary)
                        if let o = BenchStore.image(s.id, translated: false) {
                            Image(uiImage: o).resizable().scaledToFit().clipShape(.rect(cornerRadius: 8))
                        }
                        Text(s.source).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        if let t = BenchStore.image(s.id, translated: true) {
                            Image(uiImage: t).resizable().scaledToFit().clipShape(.rect(cornerRadius: 8))
                        }
                        Text("How good is the Arabic? 1 = wrong or unreadable, 5 = as good as a scanlation team.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Text("Apple").font(.headline)
                        arabic(s.translation)
                        ratingRow(s.rating) { rate($0, deepl: false) }
                        if let d = s.deepl {
                            Divider()
                            Text("DeepL").font(.headline)
                            arabic(d)
                            ratingRow(s.ratingDeepL) { rate($0, deepl: true) }
                        } else if DeepLClient.key != nil {
                            Button {
                                Task { await fetchDeepL() }
                            } label: {
                                if fetching { ProgressView() } else { Label("Translate all samples with DeepL", systemImage: "globe") }
                            }
                            .disabled(fetching)
                            if let fetchError { Text(fetchError).font(.footnote).foregroundStyle(.red) }
                        }
                        HStack {
                            Button("Previous") { index = max(0, index - 1) }.disabled(index == 0)
                            Spacer()
                            Button("Skip") { index = min(samples.count - 1, index + 1) }.disabled(index == samples.count - 1)
                        }
                    }
                    .padding()
                }
            }
        }
        .navigationTitle("Rate translations")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func arabic(_ t: String) -> some View {
        Text(t).font(.title3).multilineTextAlignment(.trailing)
            .frame(maxWidth: .infinity, alignment: .trailing).environment(\.layoutDirection, .rightToLeft)
    }

    private func ratingRow(_ current: Int?, _ action: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 10) {
            ForEach(1...5, id: \.self) { n in
                Button("\(n)") { action(n) }
                    .font(.title2.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(current == n ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary), in: .rect(cornerRadius: 10))
                    .foregroundStyle(current == n ? .white : .primary)
                    .buttonStyle(.plain)
            }
        }
    }

    /// Next bubble once every translation shown for this one has a rating.
    private func rate(_ n: Int, deepl: Bool) {
        if deepl { samples[index].ratingDeepL = n } else { samples[index].rating = n }
        BenchStore.save(samples)
        let s = samples[index]
        let done = s.rating != nil && (s.deepl == nil || s.ratingDeepL != nil)
        if done, index < samples.count - 1 { index += 1 }
    }

    /// DeepL's version of every sample (grouped by language, one request each).
    private func fetchDeepL() async {
        fetching = true; defer { fetching = false }
        fetchError = nil
        for lang in Set(samples.map(\.lang)) {
            let idx = samples.indices.filter { samples[$0].lang == lang && samples[$0].deepl == nil }
            guard !idx.isEmpty else { continue }
            do {
                let out = try await DeepLClient.translate(idx.map { samples[$0].source }, source: lang, target: "ar")
                for (i, t) in zip(idx, out) { samples[i].deepl = t }
            } catch { fetchError = error.localizedDescription }
        }
        BenchStore.save(samples)
    }
}
