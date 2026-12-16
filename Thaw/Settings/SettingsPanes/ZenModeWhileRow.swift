//
//  ZenModeWhileRow.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// The times Thaw turns Zen Mode on by itself, as one row: while the screen
/// is shared or mirrored, and while the camera or microphone is on. Each
/// turns Zen Mode off again when it ends, and the two don't undo each other.
struct ZenModeWhileRow: View {
    @Environment(AppState.self) private var appState
    @Bindable var settings: VisibilitySettings

    var body: some View {
        ToggleButtonRow("Turn on Zen Mode while") {
            Toggle("Sharing the screen", isOn: $settings.autoZenWhileSharingScreen)
                .settingsSearchAnchor("advanced.autoZenWhileSharingScreen")
                .help("While you share your screen or mirror a display. macOS offers no way to see that another app is recording the screen, so recordings are not covered.")
            Toggle("Camera or microphone", isOn: $settings.zenModeWhileRecording)
                .settingsSearchAnchor("lab.zenModeWhileRecording")
                .help("While any app uses the camera or microphone, such as during a call.")
        }
        .annotation(
            "Zen Mode pauses automatic reveals and triggers. Choose Leave Zen Mode from Rebrab’s menu to bring your items back.",
            more: "It turns off again when sharing stops or the camera and microphone go idle. While the camera or microphone is on, turning Zen Mode off by hand puts it back within a second. While Zen Mode is on, hovering, scrolling, clicking and ⌘-dragging in the menu bar show nothing, and links, Control Center and Shortcuts can only hide. A click on empty bar space still closes a section. The hotkeys, Rebrab's icon, Search and the Rebrab Bar still show items."
        )
        if appState.settings.layout.enableNativeAppHiding {
            Toggle("Use Standard hiding during Zen Mode", isOn: $settings.zenClearsPerApp)
                .settingsSearchAnchor("visibility.zenClearsPerApp")
                .annotation(
                    "Temporarily hide shown items without changing their Per-app switches. While Standard hiding is active, macOS also hides icons from apps outside Applications."
                )
        }
        Toggle("Keep the clock and Control Center in Zen Mode", isOn: $settings.zenKeepsControls)
            .settingsSearchAnchor("visibility.zenKeepsControls")
            .disabled(appState.settings.layout.enableNativeAppHiding && !settings.zenClearsPerApp)
        Toggle("Hide Rebrab’s icon in Zen Mode", isOn: $settings.zenHidesControlIcon)
            .settingsSearchAnchor("visibility.zenHidesControlIcon")
            .annotation("Set a Toggle Zen Mode shortcut to leave with the keyboard. If that shortcut is unavailable, the icon stays visible.")
    }
}
