import SwiftUI

/// Design tokens. Mihon-like structure, iOS-native rendering.
enum Theme {
    /// Manako accent: the icon's orange (#FF6A2C), readable on light and dark.
    static let accent = Color(red: 1.0, green: 0.416, blue: 0.173)
    /// The icon's navy, for branded surfaces.
    static let navy = Color(red: 0.02, green: 0.13, blue: 0.34)
    static let placeholder = Color(.secondarySystemFill)
    static let coverRadius: CGFloat = 8
    static let coverAspect: CGFloat = 2.0 / 3.0
}

/// Mihon "compact grid" cover card: cover with the title over a bottom gradient.
struct CoverCard: View {
    let title: String
    let coverURL: String?
    var referer: String?
    var badge: String? = nil
    var inLibrary = false
    /// Comfortable grid: the title under the cover instead of on it.
    var titleBelow = false

    var body: some View {
        if titleBelow {
            VStack(alignment: .leading, spacing: 4) {
                art(showTitle: false)
                Text(title).font(.caption.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            art(showTitle: true)
        }
    }

    private func art(showTitle: Bool) -> some View {
        Color.clear
            .aspectRatio(Theme.coverAspect, contentMode: .fit)
            .overlay {
                RemoteImage(url: coverURL, referer: referer, maxPixel: 360)
            }
            .overlay(alignment: .bottom) {
                if showTitle {
                    LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if showTitle { Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .padding(6)
                    .shadow(radius: 2) }
            }
            .overlay(alignment: .topLeading) {
                HStack(spacing: 4) {
                    if let badge {
                        Text(badge)
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(Theme.accent, in: .rect(cornerRadius: 4))
                            .foregroundStyle(.white)
                    }
                    if inLibrary {
                        Text("In library")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(.ultraThinMaterial, in: .rect(cornerRadius: 4))
                    }
                }
                .padding(5)
            }
            .clipShape(.rect(cornerRadius: Theme.coverRadius))
            .contentShape(.rect(cornerRadius: Theme.coverRadius))
            .accessibilityElement(children: .combine)
            .accessibilityLabel(title)
    }
}

/// Mihon-style empty state with a kaomoji.
struct EmptyStateView: View {
    let face: String
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 12) {
            Text(face).font(.system(size: 44, weight: .light)).foregroundStyle(.secondary)
            Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(.bordered)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ErrorStateView: View {
    let error: Error
    var source: InstalledSource?
    var retry: () -> Void
    @State private var showSolver = false

    var body: some View {
        VStack(spacing: 12) {
            Text("(・Д・。").font(.system(size: 40, weight: .light)).foregroundStyle(.secondary)
            Text(error.localizedDescription)
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack {
                Button("Retry", action: retry).buttonStyle(.borderedProminent)
                if let source, (error as? SourceError)?.isCloudflare == true {
                    Button("Open in web view") { showSolver = true }.buttonStyle(.bordered)
                }
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showSolver) {
            if let source { CloudflareSolverView(source: source, onDone: retry) }
        }
    }
}

extension Date {
    var relativeShort: String {
        let cal = Calendar.current
        if cal.isDateInToday(self) { return "Today" }
        if cal.isDateInYesterday(self) { return "Yesterday" }
        return AppDate.date(self)
    }
}

/// Date and time format chosen in More › Settings › Appearance (Mihon's "Date format" / "Time format").
enum AppDate {
    static let dateKey = "dateFormat"
    static let timeKey = "timeFormat"

    enum DateStyle: String, CaseIterable, Identifiable {
        case system, iso = "yyyy-MM-dd", dmy = "dd/MM/yyyy", mdy = "MM/dd/yyyy", dMonY = "d MMM yyyy", long
        var id: String { rawValue }
    }
    enum TimeStyle: String, CaseIterable, Identifiable {
        case system, h24 = "HH:mm", h12 = "h:mm a"
        var id: String { rawValue }
    }

    static var dateStyle: DateStyle { DateStyle(rawValue: UserDefaults.standard.string(forKey: dateKey) ?? "") ?? .system }
    static var timeStyle: TimeStyle { TimeStyle(rawValue: UserDefaults.standard.string(forKey: timeKey) ?? "") ?? .system }

    private static var formatters: [String: DateFormatter] = [:]
    private static func formatter(_ pattern: String) -> DateFormatter {
        if let f = formatters[pattern] { return f }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = pattern
        formatters[pattern] = f
        return f
    }

    static func date(_ d: Date, style: DateStyle? = nil) -> String {
        switch style ?? dateStyle {
        case .system: d.formatted(date: .abbreviated, time: .omitted)
        case .long: d.formatted(date: .long, time: .omitted)
        case let s: formatter(s.rawValue).string(from: d)
        }
    }

    static func time(_ d: Date, style: TimeStyle? = nil) -> String {
        switch style ?? timeStyle {
        case .system: d.formatted(date: .omitted, time: .shortened)
        case let s: formatter(s.rawValue).string(from: d)
        }
    }

    static func dateTime(_ d: Date) -> String { "\(date(d)) \(time(d))" }
}
