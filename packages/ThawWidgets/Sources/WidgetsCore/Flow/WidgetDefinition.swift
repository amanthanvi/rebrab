//
//  WidgetDefinition.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// A no-code widget: a small flow of nodes that ends in what its menu bar item shows.
///
/// Saved as versioned JSON. A later version adds node types and settings fields without a
/// migration: unknown node types and fields are read, kept and written back unchanged, and a
/// widget saved by a newer version of the format is left alone (see WidgetLibrary).
struct WidgetDefinition: Codable, Equatable, Identifiable, Sendable {
    /// The format this version writes. Raise it only for a change older readers can't survive.
    static let currentVersion = 1

    var version = WidgetDefinition.currentVersion
    var id: UUID
    /// What Layout, profiles and the editor call it. Unique among widgets.
    var title: String
    var summary = ""
    /// A disabled widget has no menu bar item and stays in the editor's list.
    var isEnabled = true
    var nodes: [WidgetNode] = []
    /// Fields a later version added to the widget, kept as they were.
    var extras: [String: JSONValue] = [:]

    private static let knownFields: Set<String> = ["version", "id", "title", "summary", "isEnabled", "nodes"]
    private enum CodingKeys: String, CodingKey { case version, id, title, summary, isEnabled, nodes }

    init(id: UUID = UUID(), title: String, summary: String = "", isEnabled: Bool = true, nodes: [WidgetNode] = []) {
        self.id = id
        self.title = title
        self.summary = summary
        self.isEnabled = isEnabled
        self.nodes = nodes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        summary = try container.decodeIfPresent(String.self, forKey: .summary) ?? ""
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        nodes = try container.decodeIfPresent([WidgetNode].self, forKey: .nodes) ?? []
        extras = try decoder.unknownFields(excluding: Self.knownFields)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(summary, forKey: .summary)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encode(nodes, forKey: .nodes)
        try encoder.encodeUnknown(extras, excluding: Self.knownFields)
    }

    /// The status item's fixed name: its autosave name, which is also the identifier Layout,
    /// profiles and triggers know the item by. It never changes when the widget is renamed.
    var itemIdentifier: String {
        Self.itemIdentifierPrefix + id.uuidString
    }

    static let itemIdentifierPrefix = "Rebrab.Widget."

    func node(_ id: String) -> WidgetNode? {
        nodes.first { $0.id == id }
    }

    /// The next free node id.
    func freshNodeID() -> String {
        var number = nodes.count + 1
        while nodes.contains(where: { $0.id == "n\(number)" }) {
            number += 1
        }
        return "n\(number)"
    }
}

/// One step of a widget's flow.
struct WidgetNode: Codable, Equatable, Identifiable, Sendable {
    /// Unique within its widget.
    var id: String
    /// What the editor calls it.
    var name: String
    var kind: NodeKind
    /// The nodes whose values this one reads, in the order its kind expects.
    var inputs: [String] = []
    /// An output is shown only while this logic node is on. Without one it always shows.
    var gate: String?
    /// Fields a later version added, at each level of the saved node, kept as they were.
    var unknown = UnknownFields()

    /// The fields this version doesn't know, at the node, at its kind and in its settings.
    struct UnknownFields: Equatable, Sendable {
        var node: [String: JSONValue] = [:]
        var kind: [String: JSONValue] = [:]
        var settings: [String: JSONValue] = [:]
    }

    private static let knownFields: Set<String> = ["id", "name", "kind", "inputs", "gate"]
    private enum CodingKeys: String, CodingKey { case id, name, kind, inputs, gate }

    init(id: String, name: String, kind: NodeKind, inputs: [String] = [], gate: String? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.inputs = inputs
        self.gate = gate
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        kind = try container.decode(NodeKind.self, forKey: .kind)
        inputs = try container.decodeIfPresent([String].self, forKey: .inputs) ?? []
        gate = try container.decodeIfPresent(String.self, forKey: .gate)
        unknown.node = try decoder.unknownFields(excluding: Self.knownFields)
        if case let .object(fields)? = try container.decodeIfPresent(JSONValue.self, forKey: .kind) {
            unknown.kind = fields.filter { $0.key != "type" && $0.key != "settings" }
            if kind.isKnown, case let .object(settings)? = fields["settings"] {
                let known = kind.settingsFieldNames
                unknown.settings = settings.filter { !known.contains($0.key) }
            }
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(inputs, forKey: .inputs)
        try container.encodeIfPresent(gate, forKey: .gate)
        try container.encode(kindWithUnknownFields(), forKey: .kind)
        try encoder.encodeUnknown(unknown.node, excluding: Self.knownFields)
    }

    /// The kind as saved, with the fields a later version added to it and to its settings.
    private func kindWithUnknownFields() throws -> JSONValue {
        guard case var .object(fields) = try JSONValue(encoding: kind) else { return try JSONValue(encoding: kind) }
        for (name, value) in unknown.kind where name != "type" && name != "settings" {
            fields[name] = value
        }
        if !unknown.settings.isEmpty {
            var settings: [String: JSONValue] = [:]
            if case let .object(own)? = fields["settings"] { settings = own }
            for (name, value) in unknown.settings where settings[name] == nil {
                settings[name] = value
            }
            fields["settings"] = .object(settings)
        }
        return .object(fields)
    }
}

/// What a node does, with its settings. `unknown` holds a node type from a later version.
enum NodeKind: Equatable, Sendable {
    // Sources
    case cpu
    case memory
    case network(NetworkSettings)
    case battery(BatterySettings)
    case wifi(WiFiSettings)
    case audio(AudioSettings)
    case itemImage(ItemImageSettings)
    case random(RandomSettings)
    case timer(TimerSettings)
    case fileContents(FileContentsSettings)
    case script(ScriptSettings)
    case urlRequest(URLRequestSettings)
    case nowPlaying(NowPlayingSettings)
    // Logic
    case variable(VariableSettings)
    case onOff(OnOffSettings)
    case `switch`(SwitchSettings)
    case delay(DelaySettings)
    case forDuration(DurationSettings)
    // Outputs
    case icon(IconSettings)
    case text(TextSettings)
    case graph(GraphSettings)
    case menu(MenuSettings)
    case unknown(type: String, settings: JSONValue?)

    enum Category: Sendable { case source, logic, output, unknown }

    /// The saved name of the type. These never change (a test pins them).
    var typeName: String {
        if case let .unknown(type, _) = self { return type }
        return knownTypeName ?? "unknown"
    }

    var category: Category {
        if sourceTypeName != nil || readSourceTypeName != nil { return .source }
        if logicTypeName != nil { return .logic }
        if outputTypeName != nil { return .output }
        return .unknown
    }

    private var knownTypeName: String? {
        sourceTypeName ?? readSourceTypeName ?? logicTypeName ?? outputTypeName
    }

    private var sourceTypeName: String? {
        switch self {
        case .cpu: "cpu"
        case .memory: "memory"
        case .network: "network"
        case .battery: "battery"
        case .wifi: "wifi"
        case .audio: "audio"
        case .itemImage: "itemImage"
        case .random: "random"
        case .timer: "timer"
        case .fileContents: "fileContents"
        default: nil
        }
    }

    /// The sources that read something outside the system's counters: a script, the web, Now Playing.
    private var readSourceTypeName: String? {
        switch self {
        case .script: "script"
        case .urlRequest: "urlRequest"
        case .nowPlaying: "nowPlaying"
        default: nil
        }
    }

    private var logicTypeName: String? {
        switch self {
        case .variable: "variable"
        case .onOff: "onOff"
        case .switch: "switch"
        case .delay: "delay"
        case .forDuration: "forDuration"
        default: nil
        }
    }

    private var outputTypeName: String? {
        switch self {
        case .icon: "icon"
        case .text: "text"
        case .graph: "graph"
        case .menu: "menu"
        default: nil
        }
    }

    /// The names of the fields the kind's settings write; empty for a kind with none.
    var settingsFieldNames: Set<String> {
        guard let payload = settingsPayload else { return [] }
        return JSONValue.fieldNames(of: payload)
    }
}

extension NodeKind: Codable {
    private enum CodingKeys: String, CodingKey { case type, settings }

    /// How to read each type's settings. A type missing from here reads as unknown and is kept.
    private static let readers: [String: @Sendable (JSONValue?) -> NodeKind] = [
        "cpu": { _ in .cpu },
        "memory": { _ in .memory },
        "network": { .network(JSONValue.settings($0, defaults: NetworkSettings())) },
        "battery": { .battery(JSONValue.settings($0, defaults: BatterySettings())) },
        "wifi": { .wifi(JSONValue.settings($0, defaults: WiFiSettings())) },
        "audio": { .audio(JSONValue.settings($0, defaults: AudioSettings())) },
        "itemImage": { .itemImage(JSONValue.settings($0, defaults: ItemImageSettings())) },
        "random": { .random(JSONValue.settings($0, defaults: RandomSettings())) },
        "timer": { .timer(JSONValue.settings($0, defaults: TimerSettings())) },
        "fileContents": { .fileContents(JSONValue.settings($0, defaults: FileContentsSettings())) },
        "script": { .script(JSONValue.settings($0, defaults: ScriptSettings())) },
        "urlRequest": { .urlRequest(JSONValue.settings($0, defaults: URLRequestSettings())) },
        "nowPlaying": { .nowPlaying(JSONValue.settings($0, defaults: NowPlayingSettings())) },
        "variable": { .variable(JSONValue.settings($0, defaults: VariableSettings())) },
        "onOff": { .onOff(JSONValue.settings($0, defaults: OnOffSettings())) },
        "switch": { .switch(JSONValue.settings($0, defaults: SwitchSettings())) },
        "delay": { .delay(JSONValue.settings($0, defaults: DelaySettings())) },
        "forDuration": { .forDuration(JSONValue.settings($0, defaults: DurationSettings())) },
        "icon": { .icon(JSONValue.settings($0, defaults: IconSettings())) },
        "text": { .text(JSONValue.settings($0, defaults: TextSettings())) },
        "graph": { .graph(JSONValue.settings($0, defaults: GraphSettings())) },
        "menu": { .menu(JSONValue.settings($0, defaults: MenuSettings())) },
    ]

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        let json = try container.decodeIfPresent(JSONValue.self, forKey: .settings)
        self = Self.readers[type]?(json) ?? .unknown(type: type, settings: json)
    }

    /// The settings the kind carries, if any.
    fileprivate var settingsPayload: (any Encodable)? {
        if case let .unknown(_, settings) = self { return settings.map { $0 as any Encodable } }
        return Mirror(reflecting: self).children.first?.value as? any Encodable
    }

    private struct AnyEncodable: Encodable {
        let value: any Encodable

        func encode(to encoder: Encoder) throws {
            try value.encode(to: encoder)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(typeName, forKey: .type)
        if let payload = settingsPayload {
            try container.encode(AnyEncodable(value: payload), forKey: .settings)
        }
    }
}

/// Every widget the user made, as saved.
struct WidgetLibrary: Equatable, Sendable {
    /// The format of the file itself.
    static let currentVersion = 1

    var widgets: [WidgetDefinition] = []
    /// Entries this version can't read, from a later format. They are written back as they were,
    /// so opening an older Rebrab never destroys a widget.
    var unreadable: [JSONValue] = []
    /// Set when the saved library is from a later format, or can't be read at all. It is then shown
    /// as far as it can be, and never saved over.
    var readOnlyReason: ReadOnlyReason?

    enum ReadOnlyReason: Equatable, Sendable {
        case newerFormat(Int)
        case unreadable

        var message: String {
            switch self {
            case .newerFormat: String(localized: "These widgets were saved by a newer version of Rebrab. They are shown as far as this version can read them and can’t be changed here, so nothing is lost.")
            case .unreadable: String(localized: "The saved widgets can’t be read. They are left as they are and can’t be changed here, so nothing is lost.")
            }
        }
    }

    var isReadOnly: Bool {
        readOnlyReason != nil
    }

    /// Reads the saved bytes. A file of a later format or one that can't be read gives a read-only
    /// library, so a save can never overwrite what this version doesn't understand.
    static func decode(_ data: Data) -> WidgetLibrary {
        guard let file = try? JSONDecoder().decode(File.self, from: data) else {
            return WidgetLibrary(readOnlyReason: .unreadable)
        }
        var library = WidgetLibrary()
        if file.version > currentVersion {
            library.readOnlyReason = .newerFormat(file.version)
        }
        for entry in file.widgets {
            if isFromNewerFormat(entry) {
                library.unreadable.append(entry)
            } else if let data = try? JSONEncoder().encode(entry), let widget = try? JSONDecoder().decode(WidgetDefinition.self, from: data) {
                library.widgets.append(widget)
            } else {
                library.unreadable.append(entry)
            }
        }
        return library
    }

    /// Whether the entry says it is of a later format. A version that isn't a plain whole number
    /// (a huge or fractional one) counts as later, never as something to convert.
    private static func isFromNewerFormat(_ entry: JSONValue) -> Bool {
        guard case let .object(fields) = entry, case let .number(version)? = fields["version"] else { return false }
        guard version.isFinite, version >= 0, version <= Double(Int32.max), version == version.rounded() else { return true }
        return Int(version) > WidgetDefinition.currentVersion
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let entries = try widgets.map { try JSONValue(encoding: $0) } + unreadable
        return try encoder.encode(File(version: Self.currentVersion, widgets: entries))
    }

    private struct File: Codable {
        var version: Int
        var widgets: [JSONValue]
    }
}
