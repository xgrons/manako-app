import SwiftUI

/// Mihon's library sheet: Filter (tri-state), Sort (tap again to flip direction) and Display.
struct LibrarySettingsSheet: View {
    enum Tab: String, CaseIterable, Identifiable { case filter = "Filter", sort = "Sort", display = "Display"; var id: String { rawValue } }
    @State private var tab: Tab = .filter

    @AppStorage(SettingsKeys.libFilterDownloaded) private var fDownloaded = 0
    @AppStorage(SettingsKeys.libFilterUnread) private var fUnread = 0
    @AppStorage(SettingsKeys.libFilterStarted) private var fStarted = 0
    @AppStorage(SettingsKeys.libFilterBookmarked) private var fBookmarked = 0
    @AppStorage(SettingsKeys.libFilterCompleted) private var fCompleted = 0
    @AppStorage(SettingsKeys.librarySort) private var sort: LibraryView.LibrarySort = .alphabetical
    @AppStorage(SettingsKeys.librarySortAscending) private var ascending = true
    @AppStorage(SettingsKeys.libraryDisplay) private var display: LibraryView.Display = .compact
    @AppStorage(SettingsKeys.libraryColumns) private var columns = 3
    @AppStorage(SettingsKeys.libBadgeUnread) private var badgeUnread = true
    @AppStorage(SettingsKeys.libBadgeDownloaded) private var badgeDownloaded = false
    @AppStorage(SettingsKeys.libBadgeLanguage) private var badgeLanguage = false
    @AppStorage(SettingsKeys.libShowTabs) private var showTabs = true
    @AppStorage(SettingsKeys.libShowTabCounts) private var showTabCounts = true
    @AppStorage(SettingsKeys.libContinueButton) private var continueButton = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Section", selection: $tab) { ForEach(Tab.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented)
                    .padding(.horizontal).padding(.vertical, 8)
                Form {
                    switch tab {
                    case .filter: filters
                    case .sort: sorts
                    case .display: displayOptions
                    }
                }
            }
            .navigationTitle("Library")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }

    private var filters: some View {
        Section {
            TriStateRow(title: "Downloaded", state: $fDownloaded)
            TriStateRow(title: "Unread", state: $fUnread)
            TriStateRow(title: "Started", state: $fStarted)
            TriStateRow(title: "Bookmarked", state: $fBookmarked)
            TriStateRow(title: "Completed", state: $fCompleted)
        } footer: { Text("Tap to cycle: show only ✓, exclude ✗, off.") }
    }

    private var sorts: some View {
        Section {
            ForEach(LibraryView.LibrarySort.allCases) { s in
                Button {
                    if sort == s { ascending.toggle() } else { sort = s; ascending = s.defaultAscending }
                } label: {
                    HStack {
                        Text(s.label).foregroundStyle(.primary)
                        Spacer()
                        if sort == s {
                            Image(systemName: ascending ? "arrow.up" : "arrow.down").foregroundStyle(.tint)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        } footer: { Text("Tap the selected sort again to reverse it.") }
    }

    @ViewBuilder private var displayOptions: some View {
        Section("Display mode") {
            Picker("Display mode", selection: $display) {
                ForEach(LibraryView.Display.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.inline).labelsHidden()
            if display != .list {
                Stepper("Per row: \(columns)", value: $columns, in: 2...6)
            }
        }
        Section("Badges") {
            Toggle("Unread chapters", isOn: $badgeUnread)
            Toggle("Downloaded", isOn: $badgeDownloaded)
            Toggle("Language", isOn: $badgeLanguage)
        }
        Section("Tabs") {
            Toggle("Show category tabs", isOn: $showTabs)
            Toggle("Show number of items", isOn: $showTabCounts)
        }
        Section("Other") {
            Toggle("Continue reading button", isOn: $continueButton)
        }
    }
}

/// Mihon's three-way filter row: off → only (✓) → exclude (✗).
private struct TriStateRow: View {
    let title: String
    @Binding var state: Int
    var body: some View {
        Button { state = (state + 1) % 3 } label: {
            HStack(spacing: 12) {
                Image(systemName: state == 1 ? "checkmark.square.fill" : state == 2 ? "xmark.square.fill" : "square")
                    .foregroundStyle(state == 1 ? AnyShapeStyle(.tint) : state == 2 ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .font(.title3)
                Text(title).foregroundStyle(.primary)
                Spacer()
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(state == 1 ? "Only" : state == 2 ? "Excluded" : "Off")
    }
}
