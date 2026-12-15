//
//  NotchTrayWidgetsSection.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import NotchCoreUI
import SwiftUI
import ThawUI

/// Settings › Notch › Tray widgets: a widget for each side of the tray's Widgets page
/// (NS-SURF-008), and how each side draws it (NS-SURF-028, 029).
struct NotchTrayWidgetsSection: View {
    let suite: NotchSuiteController
    @Bindable var settings: NotchSettings

    var body: some View {
        ThawSection("Tray widgets") {
            side("Left", spoken: String(localized: "Left"), slot: $settings.trayLeading, anchor: "notch.trayLeading")
            side("Right", spoken: String(localized: "Right"), slot: $settings.trayTrailing, anchor: "notch.trayTrailing")
            Text("With a widget on either side, the tray opens on a Widgets page first. A widget shows while its module is on.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func side(_ title: LocalizedStringResource, spoken: String, slot: Binding<NotchTraySlot>, anchor: String) -> some View {
        ThawPicker(title, selection: slot.widget) {
            Text("None").tag(String?.none)
            ForEach(suite.trayWidgetChoices, id: \.name) { choice in
                Text(label(choice.module, choice.widget)).tag(String?.some(choice.name))
            }
            // A choice whose module is off stays chosen, and says so.
            if let name = slot.wrappedValue.widget, !suite.trayWidgetChoices.contains(where: { $0.name == name }) {
                Text("\(name) (module off)").tag(String?.some(name))
            }
        }
        .settingsSearchAnchor(anchor)
        if slot.wrappedValue.widget != nil {
            // Named with their side, so VoiceOver tells the left's Gradient from the right's.
            Toggle("Gradient", isOn: slot.style.showsGradient)
                .padding(.leading, ThawSpacing.compact)
                .accessibilityLabel(String(localized: "\(spoken) side: Gradient"))
            Toggle("Title only", isOn: slot.style.showsSimpleTitle)
                .padding(.leading, ThawSpacing.compact)
                .accessibilityLabel(String(localized: "\(spoken) side: Title only"))
            Toggle("Controls", isOn: slot.style.showsControls)
                .padding(.leading, ThawSpacing.compact)
                .accessibilityLabel(String(localized: "\(spoken) side: Controls"))
        }
    }

    private func label(_ module: ModuleID, _ widget: NotchTrayWidget) -> String {
        let moduleName = suite.entry(module).map { String(localized: $0.name) } ?? module.rawValue
        return moduleName == widget.title ? widget.title : "\(moduleName): \(widget.title)"
    }
}
