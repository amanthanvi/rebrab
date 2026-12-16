//
//  WidgetReach.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// What a widget really needs from the system: only the steps an output can reach are read, and the
/// widget is refreshed no more often than the fastest of them changes.
extension WidgetDefinition {
    /// The steps an output reads, directly or through other steps: its inputs, its gate, its menu
    /// entries' inputs, and the variables its templates name.
    var reachableNodeIDs: Set<String> {
        var reached = Set<String>()
        var pending = nodes.filter { $0.kind.category == .output }.flatMap { references(of: $0) }
        let templates = nodes.filter { $0.kind.category == .output }.flatMap(\.templates)
        for node in nodes {
            if case let .variable(settings) = node.kind, !settings.variableName.isEmpty,
               templates.contains(where: { $0.contains("{\(settings.variableName)}") })
            {
                pending.append(node.id)
            }
        }
        while let id = pending.popLast() {
            guard !id.isEmpty, reached.insert(id).inserted, let node = self.node(id) else { continue }
            pending += references(of: node)
        }
        return reached
    }

    /// The readings and the refresh cadence only the reachable steps ask for.
    var reachableNodes: [WidgetNode] {
        let reached = reachableNodeIDs
        return nodes.filter { reached.contains($0.id) }
    }

    /// The readings the widget needs.
    var sourceNeeds: SourceNeeds {
        reachableNodes.reduce(into: SourceNeeds()) { $0.formUnion($1.kind.sourceNeed) }
    }

    /// How often the widget must be evaluated: the fastest of its steps. Nil for a widget that
    /// never changes, which needs no timer.
    var refreshInterval: TimeInterval? {
        reachableNodes.compactMap(\.kind.refreshInterval).min()
    }

    /// Every step this one reads: its inputs, its gate and its menu entries' inputs.
    func references(of node: WidgetNode) -> [String] {
        var ids = node.inputs.filter { !$0.isEmpty }
        if let gate = node.gate, !gate.isEmpty { ids.append(gate) }
        if case let .menu(settings) = node.kind {
            ids += settings.entries.compactMap { $0.input.flatMap { $0.isEmpty ? nil : $0 } }
        }
        return ids
    }
}

private extension WidgetNode {
    /// The templates an output writes its text from.
    var templates: [String] {
        switch kind {
        case let .text(settings): [settings.template]
        case let .menu(settings): settings.entries.map(\.title)
        default: []
        }
    }
}

extension NodeKind {
    /// The system reading a step needs, if any.
    var sourceNeed: SourceNeeds {
        switch self {
        case .cpu: .cpu
        case .gpu: .gpu
        case .memory: .memory
        case .network: .network
        case .battery: .battery
        case .wifi: .wifi
        case .audio: .audio
        default: []
        }
    }

    /// How often the step's value can change, in seconds, or nil for one that only follows its inputs. A script or
    /// a page has none: ExternalSources reports when each is next due, and the engine wakes for that, so neither
    /// waits for a beat and neither adds one.
    var refreshInterval: TimeInterval? {
        switch self {
        case .cpu, .gpu, .memory, .network, .fileContents, .delay, .forDuration: 1
        case .battery, .wifi, .audio, .itemImage: 2
        case let .random(settings): max(settings.intervalSeconds, 0.5)
        case let .timer(settings): max(settings.intervalSeconds, 0.5)
        default: nil
        }
    }
}
