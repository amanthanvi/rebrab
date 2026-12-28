//
//  LayoutOverflowSection.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

struct LayoutOverflowSection: View {
    @Bindable var settings: LayoutSettings

    var body: some View {
        ThawSection("Overflow and previews") {
            Toggle("Automatically hide items that don’t fit", isOn: $settings.enableMenuBarItemOverflow)
                .settingsSearchAnchor("layout.automaticOverflow")
                .disabled(settings.enableNativeAppHiding)
                .annotation(
                    "Move app icons into the Rebrab Bar until there’s room. Your layout stays in order. While this is on, hidden items open in the Bar too.",
                    more: "With Standard hiding and one display, apps with one icon can move aside. Standard also hides Focus, Live Activities and apps outside /Applications. With multiple displays, each bar keeps its own macOS overflow."
                )
            Toggle("Make room when opening overflow items", isOn: $settings.makeRoomForOverflow)
                .settingsSearchAnchor("layout.makeRoomForOverflow")
                .disabled(settings.enableNativeAppHiding)
                .annotation(
                    "Temporarily hide other app icons to open an item clear of the notch.",
                    more: "Requires Standard hiding. If the icon still doesn’t fit, use the macOS overflow menu."
                )
            Toggle("Use app icons instead of live previews", isOn: $settings.alwaysUseAppIconForMenuBarItems)
                .settingsSearchAnchor("advanced.alwaysUseAppIconForMenuBarItems")
                .annotation(
                    "Show each item's app icon in the Rebrab Bar and Layout instead of a live screenshot.",
                    more: "Turn this on if macOS's overflow arrow shows up in item previews. The real menu bar is unaffected."
                )
            Toggle("Show app icons beside live previews in Layout", isOn: $settings.showAppIconsInLayout)
                .settingsSearchAnchor("layout.showAppIconsInLayout")
                .disabled(settings.alwaysUseAppIconForMenuBarItems)
                .annotation("A small app icon beside each captured item helps you tell which app it belongs to.")
            refreshPicker
        }
    }

    private var refreshPicker: some View {
        let selection = Binding(
            get: { PreviewRefreshInterval.selection(for: settings.iconRefreshInterval) },
            set: { settings.iconRefreshInterval = $0 }
        )
        return ThawPicker("Icon refresh interval", selection: selection) {
            ForEach(PreviewRefreshInterval.options(including: selection.wrappedValue), id: \.self) { interval in
                if interval == 0 {
                    Text("Off").tag(interval)
                } else if interval == Defaults.DefaultValue.iconRefreshInterval {
                    Text("Automatic").tag(interval)
                } else {
                    Text("\(interval.formatted()) seconds").tag(interval)
                }
            }
        }
        .settingsSearchAnchor("layout.iconRefreshInterval")
        .annotation(
            "How often to refresh changing icons while you view live previews. Requires Screen Recording.",
            more: "Automatic waits at least 2.5 seconds between checks. When icons stay the same, checks slow to at least 4 seconds. Off stops periodic checks. You can still refresh previews by hand."
        )
    }
}
