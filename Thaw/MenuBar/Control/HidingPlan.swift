//
//  HidingPlan.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// What has to be concealed right now, worked out from the section layout and
/// what is revealed (ADR 0014, Decision 3, Hide).
///
/// Both hiding backends work per app, so the plan is per app too: an app is
/// hidden only when every item of it that Rebrab knows is in a concealed
/// section. One item in Visible keeps the whole app on the bar; Layout marks
/// such apps ("items of one app share a visibility").
nonisolated struct HidingPlan: Equatable, Sendable {
    /// Apps to hide, by bundle identifier.
    var hiddenApps: Set<String> = []
    /// Apps that have items in a concealed section but stay visible because
    /// another of their items is in a shown section.
    var splitApps: Set<String> = []
    /// Apple system items (MenuBarAgent titles) assigned to a concealed section.
    var hiddenSystemTitles: Set<String> = []
    /// Identifiers concealed by this plan.
    var concealedIdentifiers: Set<String> = []
    /// Apps Rebrab knows (assigned or listed) that this plan shows: Standard
    /// allows them whatever their activation policy.
    var shownApps: Set<String> = []
    /// Visible identifiers this plan conceals only to make room for a reveal (RevealRoom): what has to come back when
    /// the reveal ends, so the controller can tell that room is still in force.
    var madeRoom: Set<String> = []

    var isEmpty: Bool {
        hiddenApps.isEmpty && hiddenSystemTitles.isEmpty
    }

    /// The plan with only these apps hidden: what Per-app actually switched
    /// off. Per-app leaves Apple items alone.
    func restricted(toApps apps: Set<String>) -> HidingPlan {
        var plan = HidingPlan()
        plan.hiddenApps = hiddenApps.intersection(apps)
        plan.splitApps = splitApps
        plan.shownApps = shownApps.union(hiddenApps.subtracting(apps))
        plan.concealedIdentifiers = concealedIdentifiers.filter { identifier in
            MenuBarItemTag.persistentIdentifierParts(identifier).map { plan.hiddenApps.contains($0.namespace) } ?? false
        }
        plan.madeRoom = madeRoom.intersection(plan.concealedIdentifiers)
        return plan
    }

    /// The sections concealed while revealed is shown.
    static func concealedSections(revealed: MenuBarSectionName?) -> Set<MenuBarSectionName> {
        switch revealed {
        case nil: [.hidden, .alwaysHidden]
        case .hidden?, .visible?: [.alwaysHidden]
        case .alwaysHidden?: []
        }
    }

    /// - Parameters:
    ///   - assignment: canonical identifier → section.
    ///   - revealed: the revealed section, if any.
    ///   - presenting: apps shown for a Present, whatever their section.
    ///   - presentingIdentifiers: items shown for a Present.
    ///   - ownBundleIDs: Rebrab's own bundle identifiers, never hidden.
    ///   - room: what else a reveal conceals to make room for it (RevealRoom).
    static func make(
        assignment: [String: MenuBarSectionName],
        revealed: MenuBarSectionName?,
        presenting: Set<String> = [],
        presentingIdentifiers: Set<String> = [],
        ownBundleIDs: Set<String> = [],
        room: RevealRoom = .none
    ) -> HidingPlan {
        let concealed = concealedSections(revealed: revealed)
        let madeRoom = revealed == nil ? [] : room.concealedVisible(in: assignment)
        var plan = HidingPlan()
        // Per owner app: whether every one of its items is concealed.
        var allConcealed: [String: Bool] = [:]
        var concealedOf: [String: Set<String>] = [:]
        for (identifier, section) in assignment {
            guard let (owner, title) = Self.owner(of: identifier, excluding: ownBundleIDs) else { continue }
            let inConcealed = concealed.contains(section) || madeRoom.contains(identifier)
            let isConcealed = inConcealed && !presentingIdentifiers.contains(identifier)
            if owner == SharedConstants.menuBarHostingBundleID {
                if isConcealed {
                    plan.hiddenSystemTitles.insert(title)
                    plan.concealedIdentifiers.insert(identifier)
                }
                continue
            }
            allConcealed[owner] = (allConcealed[owner] ?? true) && isConcealed
            if inConcealed { concealedOf[owner, default: []].insert(identifier) }
        }
        for (owner, hidden) in allConcealed {
            if hidden, !presenting.contains(owner) {
                plan.hiddenApps.insert(owner)
                plan.concealedIdentifiers.formUnion(concealedOf[owner] ?? [])
                plan.madeRoom.formUnion((concealedOf[owner] ?? []).intersection(madeRoom))
            } else {
                plan.shownApps.insert(owner)
                if !hidden, concealedOf[owner] != nil { plan.splitApps.insert(owner) }
            }
        }
        return plan
    }

    /// The owner bundle and title of a persisted identifier, or nil for Rebrab's own items and the null namespace.
    private static func owner(of identifier: String, excluding own: Set<String>) -> (String, String)? {
        guard let parts = MenuBarItemTag.persistentIdentifierParts(identifier),
              parts.namespace != "null", !own.contains(parts.namespace)
        else { return nil }
        return (parts.namespace, parts.title)
    }
}

extension HidingPlan {
    /// What else a reveal of Hidden (or Always Hidden) conceals, to make room for it on a full bar (MB-SEC-045, 079;
    /// M2 S8). Only an app's item in Visible is concealed for room; macOS's own items (MenuBarAgent's, and any Apple
    /// app's: Clock, Control Center, the Input menu) and Rebrab's own stay. The rule only hides: it writes no order.
    nonisolated enum RevealRoom: Equatable, Sendable {
        /// Nothing more is concealed (the default).
        case none
        /// Every app item in Visible ("Hide Shown items while Hidden is revealed").
        case shown
        /// The app items in Visible left of Rebrab's icon. visibleOrder lists Visible's identifiers left to right, the
        /// icon's among them; without the icon in it, nothing more is concealed, so the bar shows too much rather
        /// than too little.
        case leftOfIcon(visibleOrder: [String], icon: String)

        /// The identifiers in Visible this conceals while a section is revealed.
        func concealedVisible(in assignment: [String: MenuBarSectionName]) -> Set<String> {
            let candidates: [String]
            switch self {
            case .none:
                return []
            case .shown:
                candidates = Array(assignment.keys)
            case let .leftOfIcon(order, icon):
                guard let index = order.firstIndex(of: icon) else { return [] }
                candidates = Array(order[..<index])
            }
            return Set(candidates.filter { assignment[$0] == .visible && !Self.isMacOSItem($0) })
        }

        /// MenuBarAgent's items and other Apple apps' items, which a reveal never hides to make room.
        private static func isMacOSItem(_ identifier: String) -> Bool {
            guard let namespace = MenuBarItemTag.persistentIdentifierParts(identifier)?.namespace else { return true }
            return namespace == SharedConstants.menuBarHostingBundleID || namespace.hasPrefix("com.apple.")
        }
    }
}
