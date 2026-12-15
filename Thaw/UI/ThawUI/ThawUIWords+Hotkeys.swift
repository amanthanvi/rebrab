//
//  ThawUIWords+Hotkeys.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

// MARK: - Hotkeys

extension HotkeyRecorderStrings {
    static let thaw = HotkeyRecorderStrings(
        typeShortcut: "Type Shortcut",
        recordShortcut: "Record Shortcut",
        cancel: "Cancel",
        clear: "Clear",
        record: "Record",
        spaceKey: "Space",
        reservedTitle: "macOS already uses this shortcut",
        reservedMessage: "Record a different one, or turn this one off in System Settings \(Constants.menuArrow) Keyboard \(Constants.menuArrow) Keyboard Shortcuts.",
        chooseAnother: "Choose Another"
    )
}

extension HotkeyRecorder {
    /// The hotkey stands down while a recording runs, so the combination being replaced can't fire. A combination
    /// another shortcut already holds is refused, and the label says which one holds it (HK-017), or that the shortcut
    /// isn't active (#334).
    init<Title: View>(hotkey: Hotkey, @ViewBuilder label: () -> Title) where Label == HotkeyRecorderLabel<Title> {
        let title = label()
        self.init(
            keyCombination: Binding {
                // One the app doesn't hold reads as empty, unless the note says why it doesn't work.
                hotkey.isEnabled || hotkey.isInactive || hotkey.savedConflict() != nil ? hotkey.keyCombination : nil
            } set: {
                hotkey.record($0)
            },
            strings: .thaw,
            onRecordingChange: { hotkey.setRecording($0) },
            label: { HotkeyRecorderLabel(hotkey: hotkey, title: title) }
        )
    }
}

/// A recorder's label, with a note under it when its shortcut is in use elsewhere or isn't active.
struct HotkeyRecorderLabel<Title: View>: View {
    let hotkey: Hotkey
    let title: Title
    @Environment(AppState.self) private var appState: AppState?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            title
            if let note = (appState.map(HotkeyOwnerNames.live) ?? HotkeyOwnerNames()).note(for: hotkey) {
                Text(note)
                    .font(ThawType.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
