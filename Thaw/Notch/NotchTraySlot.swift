//
//  NotchTraySlot.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import NotchCoreUI

/// One side of the tray's Widgets page (NS-SURF-008): the widget chosen, named
/// `<module>.<key>`, and how it is drawn (NS-SURF-028, 029). Stored as a dictionary; a value of
/// the wrong type keeps that field's default, so a hand edit can't break the page.
struct NotchTraySlot: Equatable {
    /// The widget chosen, or nil for none.
    var widget: String?
    var style = NotchTrayWidgetStyle()

    init(widget: String? = nil, style: NotchTrayWidgetStyle = NotchTrayWidgetStyle()) {
        self.widget = widget
        self.style = style
    }

    init(stored: [String: Any]?) {
        let stored = stored ?? [:]
        let defaults = NotchTrayWidgetStyle()
        widget = (stored[Field.widget] as? String).flatMap { $0.isEmpty ? nil : $0 }
        style = NotchTrayWidgetStyle(
            showsGradient: stored[Field.gradient] as? Bool ?? defaults.showsGradient,
            showsSimpleTitle: stored[Field.simpleTitle] as? Bool ?? defaults.showsSimpleTitle,
            showsControls: stored[Field.controls] as? Bool ?? defaults.showsControls
        )
    }

    var stored: [String: Any] {
        [
            Field.widget: widget ?? "",
            Field.gradient: style.showsGradient,
            Field.simpleTitle: style.showsSimpleTitle,
            Field.controls: style.showsControls,
        ]
    }

    /// A widget's name in a slot.
    static func name(module: ModuleID, key: String) -> String {
        "\(module.rawValue).\(key)"
    }

    private enum Field {
        static let widget = "widget"
        static let gradient = "gradient"
        static let simpleTitle = "simpleTitle"
        static let controls = "controls"
    }
}
