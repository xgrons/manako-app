import SwiftUI
import SwiftData

struct UpcomingRoute: Hashable {}

/// Mihon's Upcoming: when library titles are expected to get their next chapter, from smart update's release
/// interval (`Manga.nextUpdate`). A month calendar marks the days (tap one to see only it); below, the titles as a
/// list or a cover grid. Titles without enough chapter dates to tell aren't listed.
struct UpcomingView: View {
    @Query(filter: #Predicate<Manga> { $0.inLibrary && $0.mergedInto == nil && $0.nextUpdate != nil }) private var titles: [Manga]
    @Environment(\.modelContext) private var context
    @AppStorage("upcomingDisplay") private var display = "list"
    @AppStorage("upcomingColumns") private var columns = 3
    @AppStorage("upcomingCalendar") private var showCalendar = true
    @State private var month = Calendar.current.dateInterval(of: .month, for: .now)!.start
    @State private var selected: Date?

    private let cal = Calendar.current

    /// Expected titles by day (overdue ones count as today), up to a year ahead.
    private var byDay: [Date: [Manga]] {
        let today = cal.startOfDay(for: .now)
        let horizon = cal.date(byAdding: .year, value: 1, to: today)!
        var g: [Date: [Manga]] = [:]
        for m in titles where m.fetchInterval > 0 {
            guard let next = m.nextUpdate else { continue }
            let day = max(cal.startOfDay(for: next), today)
            if day <= horizon { g[day, default: []].append(m) }
        }
        return g.mapValues { $0.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending } }
    }

    var body: some View {
        let groups = byDay
        let days = groups.keys.sorted().filter { d in selected.map { cal.isDate($0, inSameDayAs: d) } ?? true }
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if showCalendar {
                    MonthCalendar(month: $month, selected: $selected, counts: groups.mapValues(\.count))
                        .padding(.horizontal)
                }
                if groups.isEmpty {
                    EmptyStateView(face: "(￣ー￣)", message: "Nothing expected yet.\nUpcoming fills in as library updates learn how often each title gets chapters.")
                        .frame(minHeight: 260)
                } else if days.isEmpty {
                    Text("Nothing expected on \(selected.map { AppDate.date($0) } ?? "this day").")
                        .font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
                } else {
                    ForEach(days, id: \.self) { day in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(header(day)).font(.headline)
                                Text("\(groups[day]!.count)").font(.subheadline).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal)
                            if display == "grid" { grid(groups[day]!) } else { list(groups[day]!) }
                        }
                    }
                }
            }
            .padding(.vertical)
        }
        .navigationTitle("Upcoming")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Display", selection: $display) {
                        Label("List", systemImage: "list.bullet").tag("list")
                        Label("Grid", systemImage: "square.grid.3x2").tag("grid")
                    }
                    if display == "grid" {
                        Picker("Columns", selection: $columns) {
                            ForEach(2...5, id: \.self) { Text("\($0) per row").tag($0) }
                        }
                    }
                    Toggle("Show calendar", isOn: $showCalendar)
                    if selected != nil {
                        Button("Show all days", systemImage: "calendar") { selected = nil }
                    }
                } label: { Image(systemName: "line.3.horizontal.decrease.circle") }
                .accessibilityLabel("Display options")
            }
        }
    }

    private func route(_ m: Manga) -> MangaRoute { MangaRoute(sourceId: m.sourceId, url: m.url, title: m.title, cover: m.coverURL, memo: m.memo) }
    private func referer(_ m: Manga) -> String? { MangaRepository.source(id: m.sourceId, context: context)?.baseURL }

    private func list(_ items: [Manga]) -> some View {
        VStack(spacing: 0) {
            ForEach(items, id: \.key) { m in
                NavigationLink(value: route(m)) {
                    HStack(spacing: 12) {
                        RemoteImage(url: m.shownCover, referer: referer(m), maxPixel: 120)
                            .frame(width: 40, height: 56).clipShape(.rect(cornerRadius: 6))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(subtitle(m)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal).padding(.vertical, 6)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func grid(_ items: [Manga]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
            ForEach(items, id: \.key) { m in
                NavigationLink(value: route(m)) {
                    CoverCard(title: m.title, coverURL: m.shownCover, referer: referer(m),
                              badge: m.fetchInterval == 1 ? "Daily" : "\(m.fetchInterval)d")
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
    }

    /// "Every 7 days · latest Ch 120".
    private func subtitle(_ m: Manga) -> String {
        var s = "Every \(m.fetchInterval == 1 ? "day" : "\(m.fetchInterval) days")"
        if let n = m.chapters.compactMap(\.number).max() { s += " · latest Ch \(n.rounded() == n ? String(Int(n)) : String(n))" }
        return s
    }

    private func header(_ day: Date) -> String {
        if cal.isDateInToday(day) { return "Today" }
        if cal.isDateInTomorrow(day) { return "Tomorrow" }
        return "\(day.formatted(.dateTime.weekday(.wide))), \(AppDate.date(day))"
    }
}

/// A month of days, Monday or Sunday first per the region; days with expected releases show how many.
private struct MonthCalendar: View {
    @Binding var month: Date
    @Binding var selected: Date?
    let counts: [Date: Int]
    private let cal = Calendar.current

    private var days: [Date?] {
        let first = cal.dateInterval(of: .month, for: month)!.start
        let n = cal.range(of: .day, in: .month, for: first)!.count
        let lead = (cal.component(.weekday, from: first) - cal.firstWeekday + 7) % 7
        return Array(repeating: nil, count: lead) + (0..<n).map { cal.date(byAdding: .day, value: $0, to: first) }
    }

    private var weekdaySymbols: [String] {
        let s = cal.veryShortStandaloneWeekdaySymbols
        return Array(s[(cal.firstWeekday - 1)...] + s[..<(cal.firstWeekday - 1)])
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Button { shift(-1) } label: { Image(systemName: "chevron.backward") }
                    .disabled(cal.isDate(month, equalTo: .now, toGranularity: .month))
                Spacer()
                Text(month.formatted(.dateTime.month(.wide).year())).font(.headline)
                Spacer()
                Button { shift(1) } label: { Image(systemName: "chevron.forward") }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 6) {
                ForEach(Array(weekdaySymbols.enumerated()), id: \.offset) { _, s in
                    Text(s).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                }
                ForEach(Array(days.enumerated()), id: \.offset) { _, day in
                    if let day { cell(day) } else { Color.clear.frame(height: 40) }
                }
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 16))
    }

    private func cell(_ day: Date) -> some View {
        let count = counts[cal.startOfDay(for: day)] ?? 0
        let isSelected = selected.map { cal.isDate($0, inSameDayAs: day) } ?? false
        let today = cal.isDateInToday(day)
        let past = day < cal.startOfDay(for: .now)
        return Button {
            selected = isSelected ? nil : cal.startOfDay(for: day)
        } label: {
            VStack(spacing: 2) {
                Text("\(cal.component(.day, from: day))")
                    .font(.subheadline.weight(today ? .bold : .regular))
                    .foregroundStyle(isSelected ? AnyShapeStyle(.white) : today ? AnyShapeStyle(.tint) : past ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                if count > 0 {
                    Text("\(count)").font(.system(size: 10, weight: .bold)).monospacedDigit()
                        .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.tint))
                } else {
                    Text(" ").font(.system(size: 10))
                }
            }
            .frame(maxWidth: .infinity, minHeight: 40)
            .background {
                if isSelected { RoundedRectangle(cornerRadius: 10).fill(.tint) }
                else if count > 0 { RoundedRectangle(cornerRadius: 10).fill(.tint.opacity(0.12)) }
            }
        }
        .buttonStyle(.plain)
        .disabled(past)
        .accessibilityLabel("\(AppDate.date(day)), \(count) expected")
    }

    private func shift(_ by: Int) {
        if let m = cal.date(byAdding: .month, value: by, to: month) { month = m; selected = nil }
    }
}
