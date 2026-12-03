import Foundation

nonisolated enum BackupError: LocalizedError {
    case corrupt(String), needsPassword, wrongPassword, unknownFormat
    var errorDescription: String? {
        switch self {
        case .corrupt(let s): "The backup file is damaged (\(s))."
        case .needsPassword: "This backup is encrypted. Enter its password."
        case .wrongPassword: "Wrong password for this backup."
        case .unknownFormat: "Not a Manako or Mihon/Tachiyomi backup."
        }
    }
}

/// Everything a backup carries, independent of file format (plan M6).
nonisolated struct BackupSnapshot: Codable, Sendable {
    struct Chapter: Codable, Sendable {
        var url: String, name: String
        var number: Double? = nil, uploadDate: Date? = nil, scanlator: String? = nil
        var read: Bool, lastPageRead: Int, pageCount: Int
        var lastRead: Date? = nil, dateFetched: Date, memo: String? = nil
        var bookmark: Bool? = nil
    }
    struct Manga: Codable, Sendable {
        var sourceId: String, url: String, title: String
        var coverURL: String? = nil, author: String? = nil, artist: String? = nil, summary: String? = nil, status: String? = nil
        var genres: [String], inLibrary: Bool
        var dateAdded: Date? = nil, lastUpdateCheck: Date? = nil
        var sourceLanguage: String? = nil, memo: String? = nil, readingMode: String? = nil, scanlatorPref: String? = nil, glossary: String? = nil
        var chapters: [Chapter]
        /// Category names this title is in (none = Default).
        var categories: [String]? = nil
        /// .tachibk only, while decoding: the title's category orders before they become names.
        var categoryOrders: [Int]? = nil
        /// Merge sources: keys (sourceId|url) of the titles merged into this one / the title this one belongs to.
        var mergedKeys: [String]? = nil
        var mergedInto: String? = nil
    }
    struct Source: Codable, Sendable { var id: String, name: String }
    struct Category: Codable, Sendable { var name: String; var order: Int }
    var version = 1
    var created = Date()
    var manga: [Manga] = []
    var sources: [Source] = []
    var categories: [Category]? = nil
    var repos: [String] = []
    /// Binary plist of selected UserDefaults (native backups only).
    var settings: Data?
}

