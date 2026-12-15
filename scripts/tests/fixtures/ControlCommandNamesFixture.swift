//
//  ControlCommandNamesFixture.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

@MainActor
enum HotkeyAction: Equatable {
    case toggleHiddenSection, toggleZenMode
    func perform(appState: AppState) {}
    func performToggleHiddenSection(appState: AppState, onResolved: (@MainActor (Bool) -> Void)? = nil) {}
}

@MainActor
final class AppState {
    let menuBarManager = MenuBarManager()
}

@MainActor
struct MenuBarManager {
    let sectionController = SectionController()
    func section(withName: SectionName) -> Section? { nil }
}

struct SectionController { let isHidingAvailable = false }
struct Section { let isHidden = true }
enum SectionName { case hidden }

enum ZenTrigger { case controlCenter(ControlCommandObserver.Command) }

enum ZenTriggerRefusal {
    static func refusesNow(_: ZenTrigger, wouldOpen: Bool, appState: AppState) -> Bool {
        preconditionFailure("The names fixture must never dispatch a command")
    }
}

enum Constants { static let bundleIdentifier = Bundle.main.bundleIdentifier ?? "" }
@MainActor enum LiveApp { static let appState: AppState? = nil }
@MainActor enum RebrabHUD { static func show(symbol: String, text: LocalizedStringResource) {} }

struct DiagLog {
    init(category: String) {}
    func debug(_ text: String) {}
}

@main
struct ControlFixture {
    @MainActor static func main() {
        let bundleID = Constants.bundleIdentifier
        if bundleID.hasSuffix(".ThawControls") {
            guard let hidden = ControlCommandNames.toggleHidden, let zen = ControlCommandNames.toggleZen else { exit(1) }
            print(hidden)
            print(zen)
        } else {
            print(ControlCommandObserver.Command.toggleHidden.notificationName)
            print(ControlCommandObserver.Command.toggleZen.notificationName)
        }
    }
}
