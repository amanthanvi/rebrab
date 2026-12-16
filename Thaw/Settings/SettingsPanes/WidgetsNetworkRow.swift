//
//  WidgetsNetworkRow.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// The switch for Web page and Weather sources.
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
            "Web page requests the HTTPS address you enter. Weather sends your chosen coordinates, rounded to two decimal places, to Open-Meteo. Turn this off to stop both sources.",
            more: "Servers see your IP address. Rebrab stores no cookies or web cache, rejects localhost and link-local addresses and follows redirects only on the same HTTPS host and port. Local addresses can prompt for Local Network access. This switch does not affect programs you run."
        )
    }
}
