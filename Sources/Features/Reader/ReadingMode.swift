import Foundation

/// How a chapter is laid out (Mihon's reading modes, trimmed to the ones that matter here).
enum ReadingMode: String, CaseIterable, Identifiable, Codable {
    /// Continuous vertical scroll: manhwa / manhua / webtoon strips.
    case webtoon
    /// One page at a time, swipe/tap right-to-left: Japanese manga.
    case pagedRTL
    /// One page at a time, left-to-right: western comics, some manhua.
    case pagedLTR

    var id: String { rawValue }
    var label: String {
        switch self {
        case .webtoon: "Webtoon (vertical)"
        case .pagedRTL: "Paged · right to left"
        case .pagedLTR: "Paged · left to right"
        }
    }
    var icon: String {
        switch self {
        case .webtoon: "arrow.down.to.line.compact"
        case .pagedRTL: "arrow.left.to.line.compact"
        case .pagedLTR: "arrow.right.to.line.compact"
        }
    }
    var isPaged: Bool { self != .webtoon }

    /// Per-series override → app default → auto.
    /// Auto: long-strip / webtoon genres or ko/zh sources read vertically; Japanese sources read paged RTL.
    static func resolve(manga: Manga?, source: InstalledSource?, defaultSetting: String) -> ReadingMode {
        if let s = manga?.readingMode, let m = ReadingMode(rawValue: s) { return m }
        if let m = ReadingMode(rawValue: defaultSetting) { return m }
        let genres = (manga?.genres ?? []).map { $0.lowercased() }
        if genres.contains(where: { $0.contains("long strip") || $0.contains("webtoon") || $0.contains("manhwa") || $0.contains("manhua") }) {
            return .webtoon
        }
        if genres.contains(where: { $0 == "manga" }) || source?.lang == "ja" { return .pagedRTL }
        return .webtoon
    }
}
