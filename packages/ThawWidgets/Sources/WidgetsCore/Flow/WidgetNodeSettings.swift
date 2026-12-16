//
//  WidgetNodeSettings.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

// Each node's settings. Every field has a default and is saved by name, so a later version can add
// a field and still read what this one wrote (see JSONValue.settings).

// MARK: Sources

struct NetworkSettings: Codable, Equatable, Sendable {
    enum Direction: String, Codable, CaseIterable, Sendable { case download, upload, total }
    var direction = Direction.download
}

struct BatterySettings: Codable, Equatable, Sendable {
    enum Field: String, Codable, CaseIterable, Sendable { case level, isCharging }
    var field = Field.level
}

struct WiFiSettings: Codable, Equatable, Sendable {
    enum Field: String, Codable, CaseIterable, Sendable { case isOn, strength }
    var field = Field.isOn
}

struct AudioSettings: Codable, Equatable, Sendable {
    enum Field: String, Codable, CaseIterable, Sendable { case outputName, isBluetooth }
    var field = Field.outputName
}

struct ItemImageSettings: Codable, Equatable, Sendable {
    /// The app whose menu bar item is shown. Saved by the first version of the step; the identifier below
    /// names the item exactly, and is what is read.
    var bundleIdentifier = ""
    /// The item, as Rebrab names it: `bundle:title`.
    var itemIdentifier = ""
}

struct RandomSettings: Codable, Equatable, Sendable {
    var minimum = 0.0
    var maximum = 100.0
    var intervalSeconds = 5.0
    var wholeNumbers = true
}

struct TimerSettings: Codable, Equatable, Sendable {
    enum Mode: String, Codable, CaseIterable, Sendable {
        /// The number of intervals that have passed.
        case ticks
        /// On for one interval, off for the next.
        case alternating
    }

    var intervalSeconds = 1.0
    var mode = Mode.ticks
}

struct FileContentsSettings: Codable, Equatable, Sendable {
    /// The file whose first line is read. A leading ~ is the home folder.
    var path = ""
}

struct ScriptSettings: Codable, Equatable, Sendable {
    private enum CodingKeys: String, CodingKey { case path, intervalSeconds, timeoutSeconds }

    /// The picker approves just this step. Decoding a widget always leaves it paused.
    private(set) var selection: ScriptSelection?
    var hasCurrentSelection: Bool { selection?.isCurrent(for: path) == true }

    mutating func chooseProgram(_ file: URL) {
        selection = nil
        path = file.path
        let action = WidgetAction(kind: WidgetAction.runScript, target: path)
        guard path == path.trimmingCharacters(in: .whitespacesAndNewlines),
              let target = ActionPolicy.scriptURL(for: action) else { return }
        path = target.path
        selection = ScriptSelection(choosing: target)
    }

    /// Recheck the widget file policy as well as the chosen program on every automatic run.
    func read() async -> FlowValue? {
        let action = WidgetAction(kind: WidgetAction.runScript, target: path)
        guard let selection, let url = ActionPolicy.scriptURL(for: action), selection.allows(url.path) else { return FlowValue.none }
        return await BoundedCommand.run([url.path], timeout: clampedTimeout).map { FileContentsReader.line(from: Data($0.utf8)) }
    }

    /// An executable file, run with no arguments. Its first line of output is the value.
    var path = ""
    var intervalSeconds = 10.0
    var timeoutSeconds = 5.0

    /// A script never runs more often than this, whatever the widget says.
    static let minimumInterval = 2.0
    /// The longest a run is given before it is stopped.
    static let maximumTimeout = 10.0

    var clampedTimeout: TimeInterval {
        min(max(timeoutSeconds, 1), Self.maximumTimeout)
    }
}

struct URLRequestSettings: Codable, Equatable, Sendable {
    /// An https address. Its first line of text is the value. Nothing is requested unless the web
    /// request switch for widgets is on.
    var url = ""
    var intervalSeconds = 300.0

    /// A page is never requested more often than this, whatever the widget says.
    static let minimumInterval = 30.0
}

struct NowPlayingSettings: Codable, Equatable, Sendable {
    enum Field: String, Codable, CaseIterable, Sendable { case title, artist, isPlaying }
    var field = Field.title
}

extension NowPlayingSettings.Field {
    /// The name the file and the watch request give it.
    var reportField: NowPlayingReport.Field {
        switch self {
        case .title: .title
        case .artist: .artist
        case .isPlaying: .playing
        }
    }
}

extension WidgetDefinition {
    /// The Now playing fields the widget's reachable steps use.
    var nowPlayingFields: Set<NowPlayingReport.Field> {
        reachableNodes.reduce(into: Set()) { fields, node in
            if case let .nowPlaying(settings) = node.kind { fields.insert(settings.field.reportField) }
        }
    }
}

// MARK: Logic

struct VariableSettings: Codable, Equatable, Sendable {
    /// What templates write between braces to read the variable.
    var variableName = ""
    /// What it holds until something wired to it gives it a value.
    var initialValue = ""
}

struct OnOffSettings: Codable, Equatable, Sendable {
    enum Test: String, Codable, CaseIterable, Sendable { case isTrue, isFalse, above, below, equalsText }
    var test = Test.isTrue
    var threshold = 0.5
    var text = ""
}

struct SwitchSettings: Codable, Equatable, Sendable {
    /// Used when nothing is wired to the "on" input.
    var whenOn = ""
    var whenOff = ""
}

struct DelaySettings: Codable, Equatable, Sendable {
    var seconds = 5.0
}

struct DurationSettings: Codable, Equatable, Sendable {
    var seconds = 5.0
}

// MARK: Outputs

struct IconSettings: Codable, Equatable, Sendable {
    enum Content: String, Codable, CaseIterable, Sendable { case symbol, emoji, image }
    var content = Content.symbol
    var symbolName = "circle.fill"
    var emoji = ""
}

struct TextSettings: Codable, Equatable, Sendable {
    /// {value} is the wired input; {name} is the variable of that name.
    var template = "{value}"
}

struct GraphSettings: Codable, Equatable, Sendable {
    var sampleCount = 30
    /// The value drawn at full height. Without one, a percentage graph uses 100% and anything else
    /// scales to the largest recent value.
    var maximum: Double?
}

struct MenuSettings: Codable, Equatable, Sendable {
    var entries: [MenuEntry] = []
}

struct MenuEntry: Codable, Equatable, Identifiable, Sendable {
    var id = UUID().uuidString
    /// A template, as for text. {value} is this entry's input.
    var title = ""
    var input: String?
    var action: WidgetAction?

    var primaryAction: WidgetAction? {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let action, WidgetAction.runnableKinds.contains(action.kind),
              action.kind != WidgetAction.runScript || action.programSelection != nil else { return nil }
        return action
    }

    /// Fields a later version added, kept as they were.
    var extras: [String: JSONValue] = [:]

    private static let knownFields: Set<String> = ["id", "title", "input", "action"]
    private enum CodingKeys: String, CodingKey { case id, title, input, action }

    init(id: String = UUID().uuidString, title: String = "", input: String? = nil, action: WidgetAction? = nil) {
        self.id = id
        self.title = title
        self.input = input
        self.action = action
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        input = try container.decodeIfPresent(String.self, forKey: .input)
        action = try container.decodeIfPresent(WidgetAction.self, forKey: .action)
        extras = try decoder.unknownFields(excluding: Self.knownFields)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encodeIfPresent(input, forKey: .input)
        try container.encodeIfPresent(action, forKey: .action)
        try encoder.encodeUnknown(extras, excluding: Self.knownFields)
    }
}

/// What choosing a menu entry does. The kind is a string so a later version can add kinds
/// (S6: scripts, shortcuts) that this one skips instead of failing to read.
struct WidgetAction: Codable, Equatable, Sendable {
    var kind: String
    var target: String {
        didSet {
            if !target.utf8.elementsEqual(oldValue.utf8) { programSelection = nil }
        }
    }

    /// A path, including one restored from a backup, grants no one-click approval.
    private(set) var programSelection: ScriptSelection?

    mutating func chooseProgram(_ url: URL) {
        guard kind == Self.runScript else { return }
        var settings = ScriptSettings()
        settings.chooseProgram(url)
        target = settings.path
        programSelection = settings.selection
    }

    /// Fields a later version added, kept as they were.
    var extras: [String: JSONValue] = [:]

    static let openURL = "openURL"
    static let openFile = "openFile"
    private static let knownFields: Set<String> = ["kind", "target"]
    private enum CodingKeys: String, CodingKey { case kind, target }

    init(kind: String, target: String) {
        self.kind = kind
        self.target = target
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(String.self, forKey: .kind)
        target = try container.decodeIfPresent(String.self, forKey: .target) ?? ""
        extras = try decoder.unknownFields(excluding: Self.knownFields)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encode(target, forKey: .target)
        try encoder.encodeUnknown(extras, excluding: Self.knownFields)
    }

    static func openURL(_ target: String) -> WidgetAction {
        WidgetAction(kind: openURL, target: target)
    }

    static func openFile(_ target: String) -> WidgetAction {
        WidgetAction(kind: openFile, target: target)
    }
}
