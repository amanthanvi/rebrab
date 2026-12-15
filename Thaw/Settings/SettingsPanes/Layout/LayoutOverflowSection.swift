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
            Toggle("Use app icons instead of live previews", isOn: $settings.alwaysUseAppIconForMenuBarItems)
                .settingsSearchAnchor("advanced.alwaysUseAppIconForMenuBarItems")
                .annotation(
                    "Show each item's app icon in the Rebrab Bar and Layout instead of a live screenshot.",
                    more: "Turn this on if macOS's overflow arrow shows up in item previews. The real menu bar is unaffected."
                )
        }
    }
}
