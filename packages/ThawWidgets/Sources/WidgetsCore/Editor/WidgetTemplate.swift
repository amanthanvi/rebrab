//
//  WidgetTemplate.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

/// Templates open as editable drafts. They never register a status item or run
/// an action, and a weather draft has no place until the user supplies one.
enum WidgetTemplate: Hashable {
    case weather, gpu, nowPlaying, controls

    static func available(offersNowPlaying: Bool = NowPlayingReport.isOffered) -> [Self] {
        offersNowPlaying ? [.weather, .gpu, .nowPlaying, .controls] : [.weather, .gpu, .controls]
    }

    var title: String {
        switch self {
        case .weather: String(localized: "Weather")
        case .gpu: String(localized: "GPU usage")
        case .nowPlaying: String(localized: "Now playing")
        case .controls: String(localized: "System controls")
        }
    }

    func draft(among widgets: [WidgetDefinition]) -> WidgetDefinition {
        var draft = WidgetDefinition(title: WidgetValidator.uniqueTitle(title, among: widgets))
        for step in steps {
            draft = draft.addingNode(step).widget
        }
        return draft
    }

    private var steps: [NodeKind] {
        switch self {
        case .weather:
            return [.weather(WeatherSettings()), .text(TextSettings())]
        case .gpu:
            return [.gpu, .graph(GraphSettings()), .text(TextSettings())]
        case .nowPlaying:
            return [.nowPlaying(NowPlayingSettings()), .text(TextSettings())]
        case .controls:
            let entries = [
                MenuEntry(title: String(localized: "Toggle Light and Dark"), action: WidgetAction(kind: WidgetAction.appearance, target: "toggle")),
                MenuEntry(title: String(localized: "Toggle mute"), action: WidgetAction(kind: WidgetAction.mute, target: "toggle")),
                MenuEntry(title: String(localized: "Open the Trash"), action: WidgetAction(kind: WidgetAction.openTrash, target: "")),
            ]
            return [.icon(IconSettings(symbolName: "switch.2")), .menu(MenuSettings(entries: entries))]
        }
    }
}
