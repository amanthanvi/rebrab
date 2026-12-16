//
//  NodeKind+Editor.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

/// What the editor calls each kind of step, and what it can add.
extension NodeKind {
    static let sourceChoices = sourceChoices(includingNowPlaying: NowPlayingReport.isOffered)

    static func sourceChoices(includingNowPlaying: Bool) -> [NodeKind] {
        var sources: [NodeKind] = [
            .cpu, .gpu, .memory, .network(NetworkSettings()), .battery(BatterySettings()), .wifi(WiFiSettings()),
            .audio(AudioSettings()), .itemImage(ItemImageSettings()), .random(RandomSettings()), .script(ScriptSettings()), .urlRequest(URLRequestSettings()),
        ]
        if includingNowPlaying { sources.append(.nowPlaying(NowPlayingSettings())) }
        return sources + [.timer(TimerSettings()), .fileContents(FileContentsSettings()), .weather(WeatherSettings())]
    }

    static let logicChoices: [NodeKind] = [
        .variable(VariableSettings()), .onOff(OnOffSettings()), .switch(SwitchSettings()),
        .delay(DelaySettings()), .forDuration(DurationSettings()),
    ]

    static let outputChoices: [NodeKind] = [
        .icon(IconSettings()), .text(TextSettings()), .graph(GraphSettings()), .menu(MenuSettings()),
    ]

    var title: String {
        switch self {
        case .cpu: String(localized: "CPU usage")
        case .gpu: String(localized: "GPU usage")
        case .memory: String(localized: "Memory usage")
        case .network: String(localized: "Network speed")
        case .battery: String(localized: "Battery")
        case .wifi: String(localized: "Wi-Fi")
        case .audio: String(localized: "Audio output")
        case .itemImage: String(localized: "Another item’s image")
        case .random: String(localized: "Random number")
        case .timer: String(localized: "Timer")
        case .fileContents: String(localized: "File contents")
        case .script: String(localized: "Script output")
        case .urlRequest: String(localized: "Web page")
        case .nowPlaying: String(localized: "Now playing")
        case .weather: String(localized: "Weather")
        case .variable: String(localized: "Variable")
        case .onOff: String(localized: "On/off")
        case .switch: String(localized: "Switch")
        case .delay: String(localized: "Delay")
        case .forDuration: String(localized: "Only for a duration")
        case .icon: String(localized: "Icon")
        case .text: String(localized: "Text")
        case .graph: String(localized: "Graph")
        case .menu: String(localized: "Drop-down menu")
        case let .unknown(type, _): type
        }
    }

    /// What each input of the step is for, in order.
    var inputLabels: [String] {
        switch self {
        case .variable: [String(localized: "Set from")]
        case .onOff: [String(localized: "Reads from")]
        case .switch: [String(localized: "Condition"), String(localized: "When on"), String(localized: "When off")]
        case .delay, .forDuration: [String(localized: "Reads from")]
        case .icon(let settings): settings.content == .image ? [String(localized: "Image from")] : []
        case .text: [String(localized: "Reads from")]
        case .graph: [String(localized: "Draws")]
        case .menu: [String(localized: "Reads from")]
        default: []
        }
    }

    /// An unknown step keeps what it had; it isn't offered for adding.
    var isKnown: Bool {
        if case .unknown = self { false } else { true }
    }
}

extension WidgetDefinition {
    /// The node a new step is wired to by default: the last one that produces a value.
    private var lastValueNode: WidgetNode? {
        nodes.last { $0.kind.category == .source || $0.kind.category == .logic }
    }

    /// A new step of the kind, named uniquely and wired to the step before it where that makes sense.
    func addingNode(_ kind: NodeKind) -> (widget: WidgetDefinition, nodeID: String) {
        var widget = self
        var name = kind.title
        var number = 2
        while nodes.contains(where: { $0.name == name }) {
            name = "\(kind.title) \(number)"
            number += 1
        }
        var node = WidgetNode(id: freshNodeID(), name: name, kind: kind)
        let slots = kind.inputLabels.count
        if slots > 0, let previous = lastValueNode {
            node.inputs = [previous.id] + Array(repeating: "", count: slots - 1)
        }
        if kind.category == .output, let last = nodes.last, last.kind.isFlagLogic {
            node.gate = last.id
            // The flag only says when to show; it isn't the thing to read out.
            node.inputs = []
        }
        widget.nodes.append(node)
        return (widget, node.id)
    }

    /// The widget without a step, and with every reference to it cleared.
    func removingNode(_ id: String) -> WidgetDefinition {
        var widget = self
        widget.nodes.removeAll { $0.id == id }
        for index in widget.nodes.indices {
            widget.nodes[index].inputs = widget.nodes[index].inputs.map { $0 == id ? "" : $0 }
            if widget.nodes[index].gate == id { widget.nodes[index].gate = nil }
            if case var .menu(settings) = widget.nodes[index].kind {
                for entry in settings.entries.indices where settings.entries[entry].input == id {
                    settings.entries[entry].input = nil
                }
                widget.nodes[index].kind = .menu(settings)
            }
        }
        return widget
    }
}

private extension NodeKind {
    /// A step that answers yes or no, which an output can wait on.
    var isFlagLogic: Bool {
        switch self {
        case .onOff, .forDuration: true
        default: false
        }
    }
}
