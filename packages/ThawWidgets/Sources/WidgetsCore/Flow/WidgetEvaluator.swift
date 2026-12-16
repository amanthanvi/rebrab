//
//  WidgetEvaluator.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Everything one evaluation reads besides the widget.
struct FlowContext: Sendable {
    var now: Date
    /// When the widget started running; the timer counts from it.
    var startedAt: Date
    var readings: SourceReadings
    /// Values the engine fetched for sources that do I/O, by node id: random numbers and file
    /// contents.
    var external: [String: FlowValue] = [:]
}

/// What a stateful node remembers between evaluations.
struct NodeState: Equatable, Sendable {
    /// The type of step this belongs to; a step turned into another kind starts again.
    var kind = ""
    var lastInput: FlowValue?
    var since: Date?
    var output: FlowValue?
    var history: [Double] = []
    var unit: FlowUnit?
}

typealias FlowState = [String: NodeState]

/// One thing a widget's menu bar item draws, left to right.
enum WidgetPart: Equatable, Sendable {
    case symbol(String)
    case emoji(String)
    case image(Data)
    case text(String)
    /// Points from 0 to 1, oldest first.
    case graph([Double])
}

struct MenuLine: Equatable, Sendable {
    var title: String
    var action: WidgetAction?
    var entryID = ""
}

/// What a widget's item shows and offers now.
struct WidgetPresentation: Equatable, Sendable {
    var parts: [WidgetPart] = []
    var menu: [MenuLine] = []
    var primary: MenuLine?

    /// A widget with nothing to draw has no item in the menu bar. A menu alone isn't enough.
    var isVisible: Bool {
        !parts.isEmpty
    }

    /// Each text output at the longer bound (``WidgetText/longLimit``), where a `.text` part holds the
    /// title's shorter cut.
    var spokenParts: [String] = []

    /// The readable parts, for the tooltip and VoiceOver.
    var spokenText: String {
        spokenParts.joined(separator: " ")
    }
}

/// The decision model: a widget, the readings and the clock in; what its item shows out.
/// Pure, so every rule is tested without a menu bar.
enum WidgetEvaluator {
    struct Result: Equatable, Sendable {
        var presentation: WidgetPresentation
        var state: FlowState
    }

    static func evaluate(_ widget: WidgetDefinition, context: FlowContext, state: FlowState = [:]) -> Result {
        var run = Run(widget: widget, context: context, state: state)
        return run.present()
    }

    /// Replaces {value} and {variable name} in a template. Anything else in braces stays as written.
    static func expand(_ template: String, value: FlowValue, variables: [String: FlowValue]) -> String {
        var result = ""
        var rest = Substring(template)
        while let open = rest.firstIndex(of: "{") {
            result += rest[..<open]
            let afterOpen = rest.index(after: open)
            guard let close = rest[afterOpen...].firstIndex(of: "}") else {
                result += rest[open...]
                return result
            }
            let key = String(rest[afterOpen ..< close])
            if key == "value" {
                result += value.displayText
            } else if let variable = variables[key] {
                result += variable.displayText
            } else {
                result += rest[open ... close]
            }
            rest = rest[rest.index(after: close)...]
        }
        return result + rest
    }

    /// How a On/Off node tests its input.
    static func test(_ settings: OnOffSettings, _ input: FlowValue) -> Bool {
        switch settings.test {
        case .isTrue: input.isTruthy
        // Nothing read isn't "off": a Mac without Wi-Fi hardware doesn't have Wi-Fi switched off.
        case .isFalse: input != .none && !input.isTruthy
        case .above: input.asNumber.map { $0 > settings.threshold } ?? false
        case .below: input.asNumber.map { $0 < settings.threshold } ?? false
        case .equalsText:
            input != .none && input.displayText.trimmingCharacters(in: .whitespaces)
                .caseInsensitiveCompare(settings.text.trimmingCharacters(in: .whitespaces)) == .orderedSame
        }
    }

    /// The least time between two points of a graph.
    static let graphInterval: TimeInterval = 0.5

    private struct Run {
        let widget: WidgetDefinition
        let context: FlowContext
        var state: FlowState
        var values: [String: FlowValue] = [:]
        var visiting: Set<String> = []

        init(widget: WidgetDefinition, context: FlowContext, state: FlowState) {
            self.widget = widget
            self.context = context
            self.state = state
        }

        mutating func present() -> Result {
            var variables: [String: FlowValue] = [:]
            let reachable = widget.reachableNodeIDs
            for node in widget.nodes where reachable.contains(node.id) {
                if case let .variable(settings) = node.kind, !settings.variableName.isEmpty {
                    variables[settings.variableName] = value(of: node.id)
                }
            }
            var presentation = WidgetPresentation()
            for node in widget.nodes where node.kind.category == .output && isShown(node) {
                draw(node, variables: variables, into: &presentation)
            }
            // Resolve against the actual menu so a gate or an empty template also removes the shortcut.
            if widget.isEnabled, presentation.isVisible, let id = widget.primaryEntryID {
                presentation.primary = presentation.menu.first { $0.entryID == id && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            }
            // A node that was removed or turned into another kind forgets what it remembered.
            state = state.filter { widget.node($0.key)?.kind.typeName == $0.value.kind }
            return Result(presentation: presentation, state: state)
        }

        /// What the step remembered, unless it has become another kind of step since.
        private func remembered(_ node: WidgetNode) -> NodeState {
            let kind = node.kind.typeName
            guard let known = state[node.id], known.kind == kind else { return NodeState(kind: kind) }
            return known
        }

        private mutating func isShown(_ node: WidgetNode) -> Bool {
            guard let gate = node.gate, !gate.isEmpty else { return true }
            return value(of: gate).isTruthy
        }

        private mutating func input(_ index: Int, of node: WidgetNode) -> FlowValue {
            guard node.inputs.indices.contains(index), !node.inputs[index].isEmpty else { return .none }
            return value(of: node.inputs[index])
        }

        // MARK: Outputs

        private mutating func draw(_ node: WidgetNode, variables: [String: FlowValue], into presentation: inout WidgetPresentation) {
            switch node.kind {
            case let .icon(settings):
                if let part = iconPart(settings, node) { presentation.parts.append(part) }
            case let .text(settings):
                let text = WidgetEvaluator.expand(settings.template, value: input(0, of: node), variables: variables)
                if !text.isEmpty {
                    presentation.parts.append(.text(WidgetText.capped(text, to: WidgetText.titleLimit)))
                    presentation.spokenParts.append(WidgetText.capped(text, to: WidgetText.longLimit))
                }
            case let .graph(settings):
                if let points = graphPoints(node, settings) { presentation.parts.append(.graph(points)) }
            case let .menu(settings):
                presentation.menu += menuLines(settings, node, variables: variables)
            default: break
            }
        }

        private mutating func iconPart(_ settings: IconSettings, _ node: WidgetNode) -> WidgetPart? {
            switch settings.content {
            case .symbol:
                return settings.symbolName.isEmpty ? nil : .symbol(settings.symbolName)
            case .emoji:
                return settings.emoji.isEmpty ? nil : .emoji(settings.emoji)
            case .image:
                if case let .image(data) = input(0, of: node) { return .image(data) }
                // No picture reached it (another item's image isn't available yet): say so instead of vanishing.
                return .symbol("questionmark.square.dashed")
            }
        }

        private mutating func menuLines(_ settings: MenuSettings, _ node: WidgetNode, variables: [String: FlowValue]) -> [MenuLine] {
            let fallback = input(0, of: node)
            var lines: [MenuLine] = []
            for entry in settings.entries {
                let entryValue = entry.input.flatMap { $0.isEmpty ? nil : value(of: $0) } ?? fallback
                let title = WidgetEvaluator.expand(entry.title, value: entryValue, variables: variables)
                if !title.isEmpty {
                    lines.append(MenuLine(title: WidgetText.capped(title, to: WidgetText.longLimit), action: entry.action, entryID: entry.id))
                }
            }
            return lines
        }

        private mutating func graphPoints(_ node: WidgetNode, _ settings: GraphSettings) -> [Double]? {
            let reading = input(0, of: node)
            var memory = remembered(node)
            let count = min(max(settings.sampleCount, 2), 120)
            // An evaluation the engine ran for another reason (a save) a moment after the last one
            // doesn't add a point, so the graph's time axis stays even.
            let isDue = memory.since.map { context.now.timeIntervalSince($0) >= WidgetEvaluator.graphInterval } ?? true
            if let number = reading.asNumber, isDue {
                memory.history.append(number)
                memory.unit = reading.unit
                memory.since = context.now
            }
            memory.history = Array(memory.history.suffix(count))
            state[node.id] = memory
            guard !memory.history.isEmpty else { return nil }
            let top = settings.maximum ?? (memory.unit == .fraction ? 1 : memory.history.max() ?? 0)
            guard top > 0 else { return memory.history.map { _ in 0 } }
            return memory.history.map { min(max($0 / top, 0), 1) }
        }

        // MARK: Values

        mutating func value(of id: String) -> FlowValue {
            if let known = values[id] { return known }
            guard let node = widget.node(id), !visiting.contains(id) else { return .none }
            visiting.insert(id)
            let result = compute(node)
            visiting.remove(id)
            values[id] = result
            return result
        }

        private mutating func compute(_ node: WidgetNode) -> FlowValue {
            switch node.kind.category {
            case .source: source(node)
            case .logic: logic(node)
            case .output, .unknown: .none
            }
        }

        private func source(_ node: WidgetNode) -> FlowValue {
            let readings = context.readings
            switch node.kind {
            case .cpu: return readings.cpu.map { .number($0, .fraction) } ?? .none
            case .gpu: return readings.gpu.map { .number($0, .fraction) } ?? .none
            case .memory: return readings.memory.map { .number($0, .fraction) } ?? .none
            case let .network(settings): return settings.value(from: readings)
            case let .battery(settings): return settings.value(from: readings)
            case let .wifi(settings): return settings.value(from: readings)
            case let .audio(settings): return settings.value(from: readings)
            case let .timer(settings): return timer(settings)
            default:
                let result = context.external[node.id] ?? .none
                if case let .weather(settings) = node.kind, case let .weather(reading) = result {
                    return reading.value(for: settings)
                }
                return result
            }
        }

        private mutating func logic(_ node: WidgetNode) -> FlowValue {
            switch node.kind {
            case let .variable(settings): return variable(node, settings)
            case let .onOff(settings): return .flag(WidgetEvaluator.test(settings, input(0, of: node)))
            case let .switch(settings):
                let on = input(0, of: node).isTruthy
                let chosen = input(on ? 1 : 2, of: node)
                return chosen != .none ? chosen : .text(on ? settings.whenOn : settings.whenOff)
            case let .delay(settings): return delayed(node, seconds: settings.seconds)
            case let .forDuration(settings): return limited(node, seconds: settings.seconds)
            default: return .none
            }
        }

        private func timer(_ settings: TimerSettings) -> FlowValue {
            let interval = max(settings.intervalSeconds, 0.1)
            let elapsed = max(0, context.now.timeIntervalSince(context.startedAt))
            let ticks = (elapsed / interval).rounded(.down)
            switch settings.mode {
            case .ticks: return .number(ticks)
            case .alternating: return .flag(Int(ticks) % 2 == 1)
            }
        }

        /// Holds what was wired in last, or the starting value.
        private mutating func variable(_ node: WidgetNode, _ settings: VariableSettings) -> FlowValue {
            var memory = remembered(node)
            let given = input(0, of: node)
            if given != .none { memory.output = given }
            state[node.id] = memory
            return memory.output ?? .text(settings.initialValue)
        }

        /// Passes the input on only once it has held for the delay. The first value passes at once.
        private mutating func delayed(_ node: WidgetNode, seconds: Double) -> FlowValue {
            var memory = remembered(node)
            let given = input(0, of: node)
            if memory.lastInput != given {
                memory.lastInput = given
                memory.since = context.now
            }
            if memory.output == nil || context.now.timeIntervalSince(memory.since ?? context.now) >= seconds {
                memory.output = given
            }
            state[node.id] = memory
            return memory.output ?? .none
        }

        /// On while the input has been on for less than the duration, then off until the input
        /// goes off and on again.
        private mutating func limited(_ node: WidgetNode, seconds: Double) -> FlowValue {
            var memory = remembered(node)
            defer { state[node.id] = memory }
            guard input(0, of: node).isTruthy else {
                memory.since = nil
                return .flag(false)
            }
            let start = memory.since ?? context.now
            memory.since = start
            return .flag(context.now.timeIntervalSince(start) < seconds)
        }
    }
}
