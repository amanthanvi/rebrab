//
//  SearchPanelActivationState.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import NotchCoreUI

/// The showing and environment that admitted an item action outlive its own close.
struct SearchPanelActivationState {
    nonisolated enum Route: Equatable, Sendable {
        case activate(CGDirectDisplayID)
        case concealed(CGDirectDisplayID, CGMouseButton, ItemClickModifiers)
        case showOnly

        var displayID: CGDirectDisplayID? {
            switch self {
            case let .activate(display), let .concealed(display, _, _): display
            case .showOnly: nil
            }
        }

        init?(_ action: SearchActivation, display: () -> CGDirectDisplayID?) {
            if action == .showOnly {
                self = .showOnly
                return
            }
            guard let display = display() else { return nil }
            if action == .click {
                self = .activate(display)
            } else {
                self = .concealed(display, action == .optionClick ? .left : .right, action.clickModifiers)
            }
        }
    }

    struct Admission {
        let showing: UInt64
        let environment: UInt64
        let route: Route
    }

    private var generation: UInt64 = 0
    private var environment: UInt64 = 0
    private(set) var showing: UInt64?
    private(set) var pasteTarget: NotchPasteTarget?

    @discardableResult
    mutating func beginShowing(pasteTarget: NotchPasteTarget? = nil) -> UInt64 {
        self.pasteTarget = pasteTarget
        generation &+= 1
        showing = generation
        return generation
    }

    mutating func endShowing() {
        pasteTarget = nil
        showing = nil
    }

    mutating func environmentChanged() {
        environment &+= 1
    }

    func admit(_ route: Route) -> Admission? {
        showing.map { Admission(showing: $0, environment: environment, route: route) }
    }

    func canFinish(_ admission: Admission, displayIsAttached: (CGDirectDisplayID) -> Bool) -> Bool {
        if let display = admission.route.displayID, !displayIsAttached(display) { return false }
        guard environment == admission.environment else { return false }
        return generation == admission.showing
    }

    /// A new showing, Space, display or login session supersedes a pending command,
    /// even if the replacement panel has already closed again.
    func canFinishCommand(admittedIn previous: Self) -> Bool {
        showing == nil && previous.generation == generation && previous.environment == environment
    }
}

/// The AppKit and manager edges of Search admission, replaceable by a hosted fixture.
struct SearchPanelActivationEnvironment {
    var frontmostTarget: () -> NotchPasteTarget? = { NotchPasteTarget(application: NSWorkspace.shared.frontmostApplication) }
    var readWindowDisplay: (NSWindow) -> CGDirectDisplayID? = { $0.screen?.displayID }
    var displayIsAttached: (CGDirectDisplayID) -> Bool = { NSScreen.screen(for: $0) != nil && CGDisplayIsActive($0) != 0 }
    var waitUntilClosed: (NSPanel) async -> Void = { await $0.waitUntilClosed(timeout: .milliseconds(200)) }

    /// Only format the result count and first match when VoiceOver needs them.
    var announce: (@autoclosure () -> String) -> Void = { message in
        if NSWorkspace.shared.isVoiceOverEnabled { AccessibilityAnnouncements.post(message()) }
    }

    var presentWindow: (NSPanel) -> Void = { $0.makeKeyAndOrderFront(nil) }
    var isKeyWindow: (NSPanel) -> Bool = { $0.isKeyWindow }
    var showWithoutClicking: (MenuBarItem, AppState) -> Void = { MenuBarSearchItemActions.showWithoutClicking($0, appState: $1) }
    var popUp: (NSMenu, NSView) -> Void = { menu, anchor in
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: anchor.bounds.maxY), in: anchor)
    }
}
