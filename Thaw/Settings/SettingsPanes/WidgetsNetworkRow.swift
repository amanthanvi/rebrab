//
//  WidgetsNetworkRow.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// The one switch that lets a widget go online: a Web page source asks the https address it was given.
/// Off until turned on. It is the same setting in Privacy › Network access and in Widgets, and the
/// Widgets module reads it again for every request.
struct WidgetsNetworkRow: View {
    @Bindable var settings: WidgetsSettings

    var body: some View {
        Toggle(isOn: $settings.widgetsNetworkAccess) {
            Text("Let widgets make web requests")
                .settingsSearchAnchor("privacy.widgetsNetworkAccess")
        }
        .annotation(
            "A widget with a Web page source asks the https address you gave it, and nothing else. With this off, no widget goes online.",
            more: "Each request is a plain GET that sends nothing about you, keeps no cookies or cache, and is refused for this Mac itself (localhost and link-local addresses). A redirect is followed only on the same host over https. An address on your own network can make macOS ask to allow Local Network access. Listed in docs/NETWORK.md."
        )
    }
}
