//
//  LayoutBarFeedback+Naming.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// What a refusal names, so the reveal lock screens it when it's announced and as Layout shows it (MB-SEC-056, 2.7). Every
/// refusal that names an item, an app or a group carries it, and `RevealGate.screenedRefusal` puts its screened title, and
/// message, in place of its own while what it names is behind a lock: a notice still up after a relock names nothing.
extension LayoutBarFeedbackCenter.Refusal {
    /// Names items, or any item of the apps owners: screened as a locked item's, with screenedMessage in place of a message
    /// that names the app.
    nonisolated func naming(items: [String], owners: [String] = [], screenedMessage: String? = nil) -> Self {
        guard !namesNothing else { return self }
        var copy = self
        copy.screenTarget = LayoutBarFeedbackCenter.ScreenTarget(
            itemIdentifiers: items,
            ownerIdentifiers: owners,
            screenedTitle: String(localized: "Couldn’t move a locked item"),
            screenedMessage: screenedMessage
        )
        return copy
    }

    /// Names a group, which an unnamed group is after its members: screened while any of them is behind a lock.
    nonisolated func naming(group members: [MenuBarItem]) -> Self {
        naming(groupOf: members.map(\.uniqueIdentifier))
    }

    /// The same, for a group's member identifiers. A message its maker marked as naming a member gives way to the maker's.
    nonisolated func naming(groupOf members: [String]) -> Self {
        guard !namesNothing else { return self }
        var copy = self
        copy.screenTarget = LayoutBarFeedbackCenter.ScreenTarget(
            itemIdentifiers: members,
            screenedTitle: LayoutBarFeedbackCenter.screenedGroupTitle,
            screenedMessage: screenTarget?.screenedMessage
        )
        return copy
    }
}

extension LayoutBarFeedbackCenter {
    /// A group refusal's title once a member is behind a lock. The lock came on after the refusal, so it says nothing of
    /// why; the lock's own group refusal (`LayoutGroupEditScreen`) keeps its title.
    static nonisolated var screenedGroupTitle: String {
        String(
            localized: "About a group with locked items",
            comment: "Title shown in place of one naming a Layout group, or an item of it, once one of its items is behind the reveal lock"
        )
    }
}
