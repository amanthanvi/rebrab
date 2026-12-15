//
//  NotchSuiteController+Widgets.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import NotchCoreUI
import SwiftUI

extension NotchSuiteController {
    /// The Widgets page's ID. No module has it.
    static let widgetsPageID: ModuleID = "widgets"

    /// The running modules' tray widgets, in the user's module order, each with its slot name.
    var trayWidgetChoices: [(name: String, module: ModuleID, widget: NotchTrayWidget)] {
        orderedModules.flatMap { id in
            (running[id]?.trayWidgets ?? []).map { (name: NotchTraySlot.name(module: id, key: $0.key), module: id, widget: $0) }
        }
    }

    /// The widget a slot names, while its module runs.
    func trayWidget(for slot: NotchTraySlot) -> (module: ModuleID, widget: NotchTrayWidget)? {
        guard let name = slot.widget else { return nil }
        return trayWidgetChoices.first { $0.name == name }.map { ($0.module, $0.widget) }
    }

    /// The tray's first page while a side has a running module's widget (NS-SURF-008): the two
    /// widgets side by side, each drawn as its side asks.
    var widgetsPage: NotchTrayPage? {
        guard !widgetSides.isEmpty else { return nil }
        return NotchTrayPage(id: Self.widgetsPageID, title: String(localized: "Widgets"), systemImage: "square.grid.2x2") { [weak self] in
            AnyView(NotchWidgetsPageView(suite: self))
        }
    }

    /// The sides with a running module's widget, left first, each with its side's style. Read
    /// as the page draws, so an open tray follows a change in Settings.
    var widgetSides: [(style: NotchTrayWidgetStyle, widget: NotchTrayWidget)] {
        [settings.trayLeading, settings.trayTrailing].compactMap { slot in
            trayWidget(for: slot).map { (style: slot.style, widget: $0.widget) }
        }
    }

    /// The modules a drawn page stands for: the Widgets page stands for its widgets' modules,
    /// so a crash drawing a widget strikes the module that drew it.
    func modulesDrawn(by ids: [ModuleID]) -> [ModuleID] {
        ids.flatMap { id in
            id == Self.widgetsPageID ? [settings.trayLeading, settings.trayTrailing].compactMap { trayWidget(for: $0)?.module } : [id]
        }
    }
}

/// The Widgets page's content. It reads the sides as it draws, so the settings it observes
/// redraw an open tray: a side's widget or toggles changed in Settings show at once.
struct NotchWidgetsPageView: View {
    weak var suite: NotchSuiteController?

    var body: some View {
        let sides = suite?.widgetSides ?? []
        HStack(spacing: 12) {
            ForEach(sides.indices, id: \.self) { index in
                sides[index].widget.content(sides[index].style)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
