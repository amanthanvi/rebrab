//
//  ActionKinds.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The kinds of action a menu entry can run, as the strings they are saved under.
extension WidgetAction {
    static let runScript = "runScript"
    static let performShortcut = "performShortcut"
    static let desktopIcons = "desktopIcons"
    static let openTrash = "openTrash"
    static let emptyTrash = "emptyTrash"
    /// The original action starts the screen saver. Keep its on-disk name and behavior.
    static let lockScreen = "lockScreen"
    static let lockImmediately = "lockImmediately"
    static let appearance = "appearance"
    static let mute = "mute"
    static let beep = "beep"

    /// The kinds this version runs, in the order the editor lists them.
    static let runnableKinds = [
        openURL, openFile, runScript, performShortcut, openTrash, emptyTrash, lockScreen, lockImmediately, appearance, mute, desktopIcons, beep,
    ]

    /// What the action does to the Mac that a person should know before adding it, or nil for one that is harmless.
    /// The editor shows it beside the action.
    static func warning(forKind kind: String) -> String? {
        switch kind {
        case performShortcut: String(localized: "Posts keyboard events to whatever app is in front. Needs Accessibility for Rebrab Widgets.")
        case runScript: String(localized: "Runs the program you choose, with no arguments, for up to 10 seconds. It acts with the permissions Rebrab Widgets holds (Automation, Accessibility), so only choose a program you trust.")
        case emptyTrash: String(localized: "Empties the Trash for good, after asking. Asks to control Finder the first time.")
        case lockImmediately: String(localized: "Asks for confirmation each time, then locks your Mac immediately. Some versions of macOS may not support this action.")
        case lockScreen: String(localized: "Starts the screen saver, which locks the Mac if your lock settings ask for a password at once.")
        case appearance: String(localized: "Switches between Light and Dark. Asks to control System Events the first time.")
        case mute: String(localized: "Mutes or unmutes the sound output.")
        case desktopIcons: String(localized: "Hides or shows the desktop icons by changing a Finder setting and restarting Finder. The setting is put back when you show them.")
        default: nil
        }
    }

    static func title(forKind kind: String) -> String {
        titles[kind] ?? kind
    }

    private static let titles: [String: String] = [
        openURL: String(localized: "Open a URL"),
        openFile: String(localized: "Open a file or app"),
        runScript: String(localized: "Run a script"),
        performShortcut: String(localized: "Perform a keyboard shortcut"),
        openTrash: String(localized: "Open the Trash"),
        emptyTrash: String(localized: "Empty the Trash"),
        lockScreen: String(localized: "Start the screen saver"),
        lockImmediately: String(localized: "Lock the screen now"),
        appearance: String(localized: "Switch Light or Dark"),
        mute: String(localized: "Mute or unmute"),
        desktopIcons: String(localized: "Hide or show desktop icons"),
        beep: String(localized: "Play the system beep"),
    ]

    /// The label for an action that uses a text field.
    static func targetLabel(forKind kind: String) -> String? {
        switch kind {
        case openURL: String(localized: "URL")
        case openFile, runScript: String(localized: "Path")
        default: nil
        }
    }
}

/// The values the targets of the utility actions can take.
enum UtilityChange: String, Sendable {
    case on, off, toggle
}

enum UtilityTarget {
    /// `appearance`: dark and light are the two states, toggle flips them.
    static func appearance(_ target: String) -> (dark: Bool?, valid: Bool) {
        switch target.lowercased() {
        case "dark": (true, true)
        case "light": (false, true)
        case "toggle", "": (nil, true)
        default: (nil, false)
        }
    }

    /// `mute` and `desktopIcons`: the change a target asks for. For desktop icons "hide" is on, "show" is off.
    static func change(_ target: String, onWord: String, offWord: String) -> UtilityChange? {
        switch target.lowercased() {
        case onWord: .on
        case offWord: .off
        case "toggle", "": .toggle
        default: nil
        }
    }
}

extension WidgetDefinition {
    /// Whether a menu entry of the widget hides or shows the desktop icons.
    var changesDesktopIcons: Bool {
        nodes.contains { node in
            guard case let .menu(settings) = node.kind else { return false }
            return settings.entries.contains { $0.action?.kind == WidgetAction.desktopIcons }
        }
    }
}
