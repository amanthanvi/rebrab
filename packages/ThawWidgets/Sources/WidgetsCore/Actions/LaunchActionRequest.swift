//
//  LaunchActionRequest.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// A Debug-only way for whoever launches Rebrab to run one widget menu entry's action once, without pressing the
/// widget's item. A live check needs it because on a full bar the items sit in macOS's overflow, where nothing can
/// press them. The host passes `-RebrabWidgetsRunActionOnStart <widget id>/<entry id>` to the Widgets module on its first
/// start, so only the launcher can give it, and nothing is saved anywhere.
///
/// Only a few harmless kinds run. Everything else is refused and said so, so no argument can post keys, empty the
/// Trash, change Finder or lock the Mac, and a kind added later is refused until it is added here on purpose.
enum LaunchActionRequest {
    static let argument = "-RebrabWidgetsRunActionOnStart"

    /// The kinds the argument may run: Light or Dark, the system beep, mute and opening a file or app.
    static let allowedKinds: Set<String> = [WidgetAction.appearance, WidgetAction.beep, WidgetAction.mute, WidgetAction.openFile]

    struct Request: Equatable {
        let widgetID: UUID
        let entryID: String
    }

    /// The request in the launch arguments: `<widget id>/<entry id>` after the argument, or nil.
    static func request(in arguments: [String]) -> Request? {
        guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) else { return nil }
        let parts = arguments[index + 1].split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let id = UUID(uuidString: String(parts[0])), !parts[1].isEmpty else { return nil }
        return Request(widgetID: id, entryID: String(parts[1]))
    }

    enum Plan: Equatable {
        case run(WidgetAction)
        case refuse(String)
    }

    /// What to do with a request: the entry's action when it is one of the allowed kinds, or why not.
    static func plan(for request: Request, in library: WidgetLibrary) -> Plan {
        guard let widget = library.widgets.first(where: { $0.id == request.widgetID }) else {
            return .refuse("no widget with that id")
        }
        guard widget.isEnabled else { return .refuse("the widget is switched off") }
        let entries = widget.nodes.flatMap { node -> [MenuEntry] in
            if case let .menu(settings) = node.kind { settings.entries } else { [] }
        }
        guard let entry = entries.first(where: { $0.id == request.entryID }) else { return .refuse("no menu entry with that id") }
        guard let action = entry.action else { return .refuse("the entry has no action") }
        guard allowedKinds.contains(action.kind) else { return .refuse("the \(action.kind) action is not one this argument may run") }
        return .run(action)
    }

    /// The app an allowed action asks macOS to let Rebrab Widgets control, if any. Only Light or Dark does.
    static func controlledApp(of action: WidgetAction) -> String? {
        action.kind == WidgetAction.appearance ? "com.apple.systemevents" : nil
    }

    /// Runs the request, and reports each step in a line for the log. An action that would raise macOS's Automation
    /// question is not run unless the answer is already yes, so this never causes a prompt.
    @MainActor
    static func run(
        _ request: Request,
        in library: WidgetLibrary,
        environment: any ActionEnvironment,
        report: (String) -> Void
    ) async {
        switch plan(for: request, in: library) {
        case let .refuse(reason):
            report("not run: \(reason)")
        case let .run(action):
            if let app = controlledApp(of: action) {
                let consent = await environment.controlConsent(of: app)
                guard consent == .granted else {
                    report("not run: no Automation consent for \(app) (\(consent))")
                    return
                }
            }
            let outcome = await ActionRunner.run(action, in: environment)
            // The log is public, so it names the target only for Light or Dark; a file's path can name the person.
            let target = action.kind == WidgetAction.appearance ? " \(action.target)" : ""
            report("ran \(action.kind)\(target): \(outcome)")
        }
    }
}
