//
//  MenuBarHidingSection.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel
import SwiftUI
import ThawUI

/// Where the system menu bar is hidden, as one choice. Every Space is macOS's own auto-hide setting, which hides the bar on
/// every desktop; This Space is a per-Space hide that macOS has no setting for, so it is offered but unavailable.
nonisolated enum MenuBarHidingScope: CaseIterable, Hashable, Sendable {
    case never
    case thisSpace
    case everySpace

    /// Every Space wins when both overrides are on, since it covers this one.
    init(hiddenInSpace: Bool, hiddenEverywhere: Bool) {
        if hiddenEverywhere {
            self = .everySpace
        } else if hiddenInSpace {
            self = .thisSpace
        } else {
            self = .never
        }
    }

    var hidesInSpace: Bool {
        self == .thisSpace
    }

    var hidesEverywhere: Bool {
        self == .everySpace
    }

    /// One override to send to macOS.
    enum Request: Equatable, Sendable {
        case everySpace(hidden: Bool)
        case thisSpace(hidden: Bool)
    }

    /// The overrides that change when moving from the current state to this
    /// choice. A request that hides goes before one that shows, so the menu
    /// bar never comes back for a moment between the two.
    func requests(fromHiddenInSpace inSpace: Bool, hiddenEverywhere everywhere: Bool) -> [Request] {
        var requests: [Request] = []
        if everywhere != hidesEverywhere {
            requests.append(.everySpace(hidden: hidesEverywhere))
        }
        if inSpace != hidesInSpace {
            requests.append(.thisSpace(hidden: hidesInSpace))
        }
        return requests.filter(\.hides) + requests.filter { !$0.hides }
    }
}

nonisolated extension MenuBarHidingScope {
    /// What the picker shows after a request failed. The global setting is read again from the system, never guessed as the
    /// opposite of what was asked, since a failed write can leave it at either value; a per-Space request has no system value to
    /// read and goes back.
    static func shown(
        afterFailureOf request: Request, systemHidesOnDesktop: Bool?, hiddenInSpace: Bool, hiddenEverywhere: Bool
    ) -> (inSpace: Bool, everywhere: Bool) {
        switch request {
        case .everySpace: (hiddenInSpace, systemHidesOnDesktop ?? false)
        case let .thisSpace(hidden): (!hidden, hiddenEverywhere)
        }
    }
}

nonisolated extension MenuBarHidingScope.Request {
    var hides: Bool {
        switch self {
        case let .everySpace(hidden), let .thisSpace(hidden): hidden
        }
    }
}

/// The picker for MenuBarHidingScope on Displays. It shows the system's own auto-hide setting, moves at once when a choice is
/// made, and goes back to the setting as the system holds it when the change doesn't take.
struct MenuBarHidingSection: View {
    let spaceID: UInt64
    @Binding var isHiddenInSpace: Bool
    @Binding var isHiddenEverywhere: Bool
    /// Called for each request macOS accepted, with the Space it was sent for.
    var onAccepted: (MenuBarHidingScope.Request, UInt64) -> Void = { _, _ in /* Does nothing until the owner sets it. */ }
    @State private var failure: LocalizedStringResource?

    private var presentation: any MenuBarPresentationControlling {
        MenuBarPresentationProvider.forSettings
    }

    var body: some View {
        ThawSection {
            ThawPicker("Hide the menu bar", selection: scopeBinding) {
                Text("Never").tag(MenuBarHidingScope.never)
                Text("In this Space").tag(MenuBarHidingScope.thisSpace)
                    .selectionDisabled(spaceID == 0 || !MenuBarPresentationProvider.supportsPerSpaceControl)
                Text("In every Space").tag(MenuBarHidingScope.everySpace)
            }
            .settingsSearchAnchor("spaces.hideInThisSpace")
            .annotation(
                "Hides the system menu bar on every desktop, or shows it again. This is macOS's own “Automatically hide and show the menu bar” setting, so it stays as you set it after \(Constants.displayName) quits.",
                more: "In full-screen Spaces the bar follows your own System Settings choice, which \(Constants.displayName) leaves alone. In this Space is unavailable: macOS has no way to hide the menu bar in one Space only."
            )
        } footer: {
            if let failure {
                SettingsWarningPill(
                    title: "macOS didn't apply that change. Try again.",
                    message: failure,
                    systemImage: "exclamationmark.triangle.fill",
                    tint: .orange
                )
            }
        }
    }

    private var scopeBinding: Binding<MenuBarHidingScope> {
        Binding {
            MenuBarHidingScope(hiddenInSpace: isHiddenInSpace, hiddenEverywhere: isHiddenEverywhere)
        } set: { scope in
            apply(scope)
        }
    }

    /// Moves the picker at once and sends the overrides that change. A
    /// request macOS declines puts back only the override it was for, since
    /// the ones before it took effect.
    private func apply(_ scope: MenuBarHidingScope) {
        let requests = scope.requests(fromHiddenInSpace: isHiddenInSpace, hiddenEverywhere: isHiddenEverywhere)
        isHiddenInSpace = scope.hidesInSpace
        isHiddenEverywhere = scope.hidesEverywhere
        failure = nil
        let spaceID = spaceID
        Task {
            for request in requests {
                let succeeded = switch request {
                case let .everySpace(hidden):
                    await presentation.setSystemMenuBarHidden(hidden)
                case let .thisSpace(hidden):
                    spaceID != 0 ? await presentation.setSystemMenuBarHidden(hidden, spaceID: spaceID) : false
                }
                guard succeeded else {
                    let shown = MenuBarHidingScope.shown(
                        afterFailureOf: request,
                        systemHidesOnDesktop: MenuBarPresentationProvider.storedAutohideHidesOnDesktop(),
                        hiddenInSpace: isHiddenInSpace,
                        hiddenEverywhere: isHiddenEverywhere
                    )
                    isHiddenInSpace = shown.inSpace
                    isHiddenEverywhere = shown.everywhere
                    failure = "macOS didn't change the menu bar. Check System Settings › Menu Bar."
                    return
                }
                onAccepted(request, spaceID)
            }
        }
    }
}
