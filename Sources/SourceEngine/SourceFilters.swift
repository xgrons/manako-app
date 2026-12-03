import Foundation

/// One filter from a Mihon extension's `getFilterList()`, with its current state. Sent back in the same order
/// with search, so the extension applies it (Mihon's filter sheet).
nonisolated struct SourceFilter: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case header, separator, select, text, checkbox, tristate, group, sort, unknown }
    struct SortState: Codable, Hashable, Sendable { var index: Int; var ascending: Bool }

    var type: Kind
    var name: String
    var values: [String]?
    // State by kind: select/tristate → int, text → string, checkbox → bool, group → children, sort → selection.
    var int: Int?
    var text: String?
    var bool: Bool?
    var children: [SourceFilter]?
    var sort: SortState?

    enum CodingKeys: String, CodingKey { case type, name, values, state }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        type = (try? c.decode(Kind.self, forKey: .type)) ?? .unknown
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        values = try? c.decode([String].self, forKey: .values)
        switch type {
        case .select, .tristate: int = try? c.decode(Int.self, forKey: .state)
        case .text: text = try? c.decode(String.self, forKey: .state)
        case .checkbox: bool = try? c.decode(Bool.self, forKey: .state)
        case .group: children = try? c.decode([SourceFilter].self, forKey: .state)
        case .sort: sort = try? c.decode(SortState.self, forKey: .state)
        default: break
        }
    }

    func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(type, forKey: .type)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(values, forKey: .values)
        switch type {
        case .select, .tristate: try c.encodeIfPresent(int, forKey: .state)
        case .text: try c.encodeIfPresent(text, forKey: .state)
        case .checkbox: try c.encodeIfPresent(bool, forKey: .state)
        case .group: try c.encodeIfPresent(children, forKey: .state)
        case .sort: try c.encodeIfPresent(sort, forKey: .state)
        default: break
        }
    }

    /// The states as the bridge expects them (JSON objects with "state").
    static func states(_ filters: [SourceFilter]) -> [[String: Any]] {
        filters.map { f in
            var d: [String: Any] = [:]
            switch f.type {
            case .select, .tristate: if let v = f.int { d["state"] = v }
            case .text: if let v = f.text { d["state"] = v }
            case .checkbox: if let v = f.bool { d["state"] = v }
            case .group: d["state"] = states(f.children ?? [])
            case .sort: if let s = f.sort { d["state"] = ["index": s.index, "ascending": s.ascending] }
            default: break
            }
            return d
        }
    }
}

/// One setting from a Mihon extension's preference screen (`ConfigurableSource`).
nonisolated struct SourcePreference: Codable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case list, multi, `switch`, text, other }
    var index: Int
    var key: String
    var title: String
    var summary: String
    var enabled: Bool
    var visible: Bool
    var type: Kind
    var entries: [String]?
    var entryValues: [String]?
    var text: String?
    var bool: Bool?
    var set: [String]?
    var id: Int { index }

    enum CodingKeys: String, CodingKey { case index, key, title, summary, enabled, visible, type, entries, entryValues, value }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        index = try c.decode(Int.self, forKey: .index)
        key = (try? c.decode(String.self, forKey: .key)) ?? ""
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        summary = (try? c.decode(String.self, forKey: .summary)) ?? ""
        enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? true
        visible = (try? c.decode(Bool.self, forKey: .visible)) ?? true
        type = (try? c.decode(Kind.self, forKey: .type)) ?? .other
        entries = try? c.decode([String].self, forKey: .entries)
        entryValues = try? c.decode([String].self, forKey: .entryValues)
        switch type {
        case .switch: bool = try? c.decode(Bool.self, forKey: .value)
        case .multi: set = try? c.decode([String].self, forKey: .value)
        default: text = try? c.decode(String.self, forKey: .value)
        }
    }

    func encode(to e: Encoder) throws {}
}

nonisolated struct SourcePreferenceList: Decodable, Sendable { var data: [SourcePreference]; var configurable: Bool }
nonisolated struct SourceFilterList: Decodable, Sendable { var data: [SourceFilter] }
