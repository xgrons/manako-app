import SwiftUI

/// Library update status, Mihon style: while updating, a slim progress line with "Checking for new chapters
/// (12/79)" and the title being checked (Mihon shows this in its progress notification). When it ends, a short
/// result message ("5 new chapters", or "3 failed", tap for details) that fades after a few seconds.
/// Shown as an overlay, not a safe-area inset: an inset made the navigation bar, search bar and scroll view
/// lay out again on every progress tick.
struct LibraryRefreshPanel: View {
    private var r: LibraryRefresh { LibraryRefresh.shared }
    @State private var showFailures = false
    @State private var showResult = false

    var body: some View {
        Group {
            if r.running {
                progress.transition(.move(edge: .top).combined(with: .opacity))
            } else if showResult {
                result.transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: r.running)
        .animation(.snappy, value: showResult)
        .onChange(of: r.running) { _, running in
            guard !running, r.finishedAt != nil else { return }
            showResult = true
            Task {
                try? await Task.sleep(for: .seconds(r.failures.isEmpty ? 3 : 6))
                showResult = false
            }
        }
        .sheet(isPresented: $showFailures) { RefreshFailuresSheet() }
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Checking for new chapters (\(r.done)/\(r.total))")
                        .font(.footnote.weight(.semibold).monospacedDigit())
                    if let t = r.current.last?.title {
                        Text(t).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Button { r.cancel() } label: { Image(systemName: "xmark").font(.footnote.weight(.semibold)) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Cancel update")
            }
            ProgressView(value: r.fraction).progressViewStyle(.linear)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(height: 58)
        .background(.regularMaterial, in: .rect(cornerRadius: 14))
        .padding(.horizontal, 12).padding(.top, 4)
    }

    private var result: some View {
        Button { if !r.failures.isEmpty { showFailures = true } } label: {
            HStack(spacing: 8) {
                Image(systemName: r.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(r.failures.isEmpty ? Color.green : Color.orange)
                Text(LibraryRefresh.summary(r)).font(.footnote.weight(.medium))
                Spacer(minLength: 0)
                if !r.failures.isEmpty { Text("Details").font(.footnote).foregroundStyle(.tint) }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(.regularMaterial, in: .rect(cornerRadius: 14))
            .padding(.horizontal, 12).padding(.top, 4)
        }
        .buttonStyle(.plain)
    }
}

/// Top of the Updates tab, like Mihon: "Library last updated: 5 min ago", plus failed titles from the last run.
struct LibraryLastUpdatedHeader: View {
    private var r: LibraryRefresh { LibraryRefresh.shared }
    @State private var showFailures = false

    var body: some View {
        if let last = LibraryRefresh.lastUpdated {
            VStack(alignment: .leading, spacing: 4) {
                Text("Library last updated: \(last, format: .relative(presentation: .named))")
                    .font(.footnote).foregroundStyle(.secondary)
                if !r.running, !r.failures.isEmpty {
                    Button("\(r.failures.count) couldn't be updated") { showFailures = true }
                        .font(.footnote)
                }
            }
            .sheet(isPresented: $showFailures) { RefreshFailuresSheet() }
        }
    }
}

extension LibraryRefresh {
    private static let lastKey = "libraryLastUpdated"
    static var lastUpdated: Date? {
        get { UserDefaults.standard.object(forKey: lastKey) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: lastKey) }
    }

    static func summary(_ r: LibraryRefresh) -> String {
        var parts: [String] = []
        if r.cancelled { parts.append("Update cancelled") }
        parts.append(r.newChapters == 0 ? "No new chapters"
                     : "\(r.newChapters) new chapter\(r.newChapters == 1 ? "" : "s") in \(r.updated.count) title\(r.updated.count == 1 ? "" : "s")")
        if !r.failures.isEmpty { parts.append("\(r.failures.count) failed") }
        if r.notDue > 0 { parts.append("\(r.notDue) not due") }
        return parts.joined(separator: " · ")
    }
}

/// Titles that failed in the last update and why (Mihon writes this to an error log you can open).
struct RefreshFailuresSheet: View {
    @Environment(\.dismiss) private var dismiss
    private var r: LibraryRefresh { LibraryRefresh.shared }

    var body: some View {
        NavigationStack {
            List(Array(r.failures.enumerated()), id: \.offset) { _, f in
                VStack(alignment: .leading, spacing: 3) {
                    Text(f.title).font(.subheadline.weight(.semibold))
                    Text(f.error).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Update errors")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}
