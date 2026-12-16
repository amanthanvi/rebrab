//
//  ActionRunner.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Runs a menu entry's action. What an action may do is decided by ActionPolicy, here at the moment it
/// runs, and every utility asks for what it needs only when it is first used.
@MainActor
enum ActionRunner {
    enum Source { case menu, primaryClick }

    /// How long a request to another app is given.
    static let appleEventTimeout: TimeInterval = 5
    /// Finder empties a large Trash before it answers, so this is given longer.
    static let emptyTrashTimeout: TimeInterval = 300

    static func run(
        _ action: WidgetAction,
        in environment: any ActionEnvironment,
        fileSystem: any ActionFileSystem = DiskFileSystem(),
        from source: Source = .menu
    ) async -> ActionOutcome {
        guard ActionPolicy.isAllowed(action, fileSystem: fileSystem) else {
            return .refused(String(localized: "Rebrab doesn't allow this action."))
        }
        switch action.kind {
        case WidgetAction.openURL, WidgetAction.openFile:
            return open(action, in: environment, fileSystem: fileSystem)
        case WidgetAction.runScript:
            return await runScript(action, in: environment, fileSystem: fileSystem, from: source)
        case WidgetAction.performShortcut:
            return perform(action, in: environment)
        default:
            return await utility(action, in: environment)
        }
    }

    private static func open(_ action: WidgetAction, in environment: any ActionEnvironment, fileSystem: any ActionFileSystem) -> ActionOutcome {
        let url = ActionPolicy.url(for: action) ?? ActionPolicy.fileURL(for: action, fileSystem: fileSystem)
        guard let url else { return .refused(String(localized: "Rebrab doesn't allow this action.")) }
        return environment.open(url) ? .ran : .failed(String(localized: "It couldn't be opened."))
    }

    private static func runScript(_ action: WidgetAction, in environment: any ActionEnvironment, fileSystem: any ActionFileSystem, from source: Source) async -> ActionOutcome {
        guard let url = ActionPolicy.scriptURL(for: action, fileSystem: fileSystem) else {
            return .refused(String(localized: "Rebrab doesn't allow this action."))
        }
        if source == .primaryClick, action.programSelection?.allows(url.path) != true {
            return .refused(String(localized: "Choose the program again in the widget editor before running it with one click."))
        }
        return await environment.runProgram(url.path, timeout: ScriptSettings.maximumTimeout)
            ? .ran : .failed(String(localized: "The script failed or took too long."))
    }

    private static func perform(_ action: WidgetAction, in environment: any ActionEnvironment) -> ActionOutcome {
        guard let shortcut = KeyboardShortcut.parse(action.target) else {
            return .refused(String(localized: "Rebrab doesn't allow this action."))
        }
        // Posting events needs Accessibility. It is checked without asking, and nothing is sent without it.
        guard environment.canPostEvents() else {
            return .refused(String(localized: "Turn on Accessibility for Rebrab Widgets in System Settings to post keyboard shortcuts."))
        }
        // The events go to whatever app is in front, so never while this one is.
        guard !environment.isFrontmost() else {
            return .refused(String(localized: "Rebrab Widgets is in front, so the shortcut would land in its own window. Nothing was posted."))
        }
        switch environment.post(shortcut) {
        case .posted: return .ran
        case let .noSuchKey(key): return .refused(String(localized: "The keyboard layout in use has no key for “\(key)”. Nothing was posted."))
        case let .needsShift(key):
            return .refused(String(localized: "On the keyboard layout in use, “\(key)” is typed with ⇧, so \(shortcut.displayText) would post another key. Write it as \(shortcut.withShift.displayText). Nothing was posted."))
        case .failed: return .failed(String(localized: "The shortcut couldn't be posted."))
        }
    }

    private static func utility(_ action: WidgetAction, in environment: any ActionEnvironment) async -> ActionOutcome {
        switch action.kind {
        case WidgetAction.beep:
            environment.beep()
            return .ran
        case WidgetAction.openTrash:
            return environment.openTrash() ? .ran : .failed(String(localized: "The Trash couldn't be opened."))
        case WidgetAction.lockImmediately:
            guard !Task.isCancelled, environment.confirm(
                title: String(localized: "Lock this Mac now?"),
                message: String(localized: "You’ll need to unlock it to continue."),
                confirmTitle: String(localized: "Lock Now")
            ) else { return .cancelled }
            return environment.lockImmediately() ? .ran : .failed(String(localized: "Rebrab couldn’t lock this Mac. Choose Lock Screen from the Apple menu."))
        case WidgetAction.lockScreen:
            return environment.startScreenSaver() ? .ran : .failed(String(localized: "The screen saver couldn't start."))
        case WidgetAction.mute:
            let change = UtilityTarget.change(action.target, onWord: "mute", offWord: "unmute") ?? .toggle
            return environment.setMuted(change) ? .ran : .failed(String(localized: "This sound output can't be muted."))
        case WidgetAction.desktopIcons:
            return await desktopIcons(action, in: environment)
        default:
            return await appleEvent(action, in: environment)
        }
    }

    /// Hide or show desktop icons restarts Finder, so a second one never starts while the first is still going.
    private static var changingDesktopIcons: Set<ObjectIdentifier> = []

    private static func desktopIcons(_ action: WidgetAction, in environment: any ActionEnvironment) async -> ActionOutcome {
        // One change at a time for each Mac (each environment), so two clicks never overlap.
        let id = ObjectIdentifier(environment)
        guard changingDesktopIcons.insert(id).inserted else { return .refused(String(localized: "The desktop icons are still being changed.")) }
        defer { changingDesktopIcons.remove(id) }
        let change = UtilityTarget.change(action.target, onWord: "hide", offWord: "show") ?? .toggle
        let step = DesktopIconsPlan.plan(current: environment.readCreateDesktop(), backup: environment.desktopIconsBackup, change: change)
        // The backup is kept before anything is written, so a failure half way never loses the old value.
        environment.desktopIconsBackup = step.backup
        if let write = step.write {
            environment.writeCreateDesktop(write)
            guard await environment.restartFinder() else {
                return .failed(String(localized: "Finder didn't start again. Open it from the Dock, or restart it with Option-click on its icon › Relaunch."))
            }
        }
        return .ran
    }

    /// The two actions that control another app: Empty Trash (Finder) and Light or Dark (System Events).
    private static func appleEvent(_ action: WidgetAction, in environment: any ActionEnvironment) async -> ActionOutcome {
        let script: String
        let bundleID: String
        let timeout: TimeInterval
        if action.kind == WidgetAction.emptyTrash {
            // It can't be undone, so it asks first, before anything is sent.
            guard environment.confirm(
                title: String(localized: "Empty the Trash?"),
                message: String(localized: "Everything in the Trash will be deleted for good."),
                confirmTitle: String(localized: "Empty Trash")
            ) else { return .cancelled }
            script = "tell application \"Finder\" to empty trash"
            bundleID = "com.apple.finder"
            timeout = emptyTrashTimeout
        } else if action.kind == WidgetAction.appearance {
            script = AppleScripts.appearance(dark: UtilityTarget.appearance(action.target).dark)
            bundleID = "com.apple.systemevents"
            timeout = appleEventTimeout
        } else {
            return .refused(String(localized: "Rebrab doesn't allow this action."))
        }
        // macOS is asked first, with no time limit, so the question can be read before the bounded request starts.
        guard await environment.authorizeControl(of: bundleID) == .done else { return notAllowed }
        guard !Task.isCancelled else { return .cancelled }
        switch await environment.runAppleScript(script, timeout: timeout) {
        case .done: return .ran
        case .notAuthorized: return notAllowed
        case .timedOut:
            return action.kind == WidgetAction.emptyTrash
                ? .failed(String(localized: "Finder is still emptying the Trash, or didn't answer."))
                : .failed(String(localized: "The app didn't answer in time."))
        case .failed: return .failed(String(localized: "The app didn't answer."))
        }
    }

    private static var notAllowed: ActionOutcome {
        .refused(String(localized: "macOS didn't let Rebrab Widgets control that app. You can allow it in System Settings › Privacy & Security › Automation."))
    }
}

/// The few scripts the utilities send, written here so they can be read and tested.
enum AppleScripts {
    static func appearance(dark: Bool?) -> String {
        let value = dark.map { $0 ? "true" : "false" } ?? "not dark mode"
        return "tell application \"System Events\" to tell appearance preferences to set dark mode to \(value)"
    }

    /// The script bounded by a time limit, so an app that doesn't answer can't hold the module.
    static func bounded(_ source: String, timeout: TimeInterval) -> String {
        "with timeout of \(Int(timeout)) seconds\n\(source)\nend timeout"
    }
}
