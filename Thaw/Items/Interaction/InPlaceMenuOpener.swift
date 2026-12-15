//
//  InPlaceMenuOpener.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarModel

/// Opens a concealed item's right-click menu where it sits, through AXShowMenu,
/// so a right click from the Thaw Bar need not reveal the item first.
@MainActor
enum InPlaceMenuOpener {
    static func showMenu(
        for item: MenuBarItem,
        pid: pid_t,
        match: AXStatusItemMatch,
        authorization: PressAuthorization
    ) async -> PressDispatchOutcome {
        let snapshot = ClickReactionVerifier.snapshot(for: item)
        let dispatch = await MenuBarAXQueries.showStatusItemMenu(
            pid: pid,
            match: match,
            authorization: authorization
        )
        guard case .delivered = dispatch else {
            return dispatch
        }
        let reaction = await ClickReactionVerifier.verifyAllowingLateOpen(against: snapshot)
        return .delivered(reactionObserved: reaction.didReact)
    }
}
