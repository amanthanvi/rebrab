//
//  PrivacyApprovalsCoordinator+Unconfirmed.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension PrivacyApprovalsCoordinator {
    /// What a later confirmed action must be about to settle an unconfirmed one: the literal row, the switch, or End.
    enum UnconfirmedTarget: Hashable {
        case row(Data)
        case switchControl
        case endAccess
    }

    struct Unconfirmed: Identifiable, Equatable {
        let target: UnconfirmedTarget
        /// The row's literal identifier; empty for the switch and End.
        let bundleID: String
        let isRemoval: Bool
        /// The value a switch edit asked for; nil for everything else.
        let switchOn: Bool?

        var id: UnconfirmedTarget { target }

        init(_ edit: Link.Edit) {
            switch edit {
            case let .add(bundleID, _, _):
                target = .row(Data(bundleID.utf8))
                self.bundleID = bundleID
                isRemoval = false
                switchOn = nil
            case let .remove(bundleID):
                target = .row(Data(bundleID.utf8))
                self.bundleID = bundleID
                isRemoval = true
                switchOn = nil
            case let .setSwitch(on):
                target = .switchControl
                bundleID = ""
                isRemoval = false
                switchOn = on
            case .endAccess:
                target = .endAccess
                bundleID = ""
                isRemoval = false
                switchOn = nil
            }
        }
    }

    /// A confirmation that lasts while the pane is up, until the next action or a refresh that shows the switch on.
    enum Banner: Equatable {
        case switchedOff
        case accessEnded
        /// A Remove of an app the pane no longer listed went through: the app ended what it still had (#416, #425).
        case unlistedAccessEnded
    }
}
