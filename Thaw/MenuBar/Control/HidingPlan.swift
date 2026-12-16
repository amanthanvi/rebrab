//
//  HidingPlan.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControlCore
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
    var appleItems = AppleItemPlan()
    /// Only an explicitly opted-in Standard plan may control a system switch.
    var standardAppleItems = false
    /// These switches remain protected during opt-out even while a temporary grant is active.
    var configuredAppleLocks: Set<AppleMenuSwitch> = []
    /// Switches that must not be restored without replacement concealment, including
    /// independent Apple items whose shared host also has a visible sibling.
    var protectedAppleItems: Set<AppleMenuSwitch> = []
    /// Identifiers concealed by this plan.
    var concealedIdentifiers: Set<String> = []
    /// Apps Rebrab knows (assigned or listed) that this plan shows: Standard
    /// allows them whatever their activation policy.
    var shownApps: Set<String> = []
    /// Visible items concealed temporarily for a reveal, overflow or Zen. The controller uses
    /// these identifiers to exclude them from repairs and retry a failed restoration.
    var madeRoom: Set<String> = []
    /// Request only. Never input to Per-app switch writes or journal replay.
    /// A confirmed temporary assertion reports its actual coverage under madeRoom.
    var perAppZen: Set<String> = []
    /// A Clock click can lift the Standard assertion, never reconcile persistent switches.
    var isClockRelease = false

    /// Only confirmed switch coverage survives the lift. The full plan is recomputed
    /// when Notification Center finishes, including any intervening layout changes.
    var releasingForClock: Self {
        var release = Self()
        release.isClockRelease = true
        release.appleItems = appleItems
        release.concealedIdentifiers = appleItems.concealed
        release.standardAppleItems = standardAppleItems
        release.configuredAppleLocks = configuredAppleLocks
        release.protectedAppleItems = protectedAppleItems
        return release
    }

    var isEmpty: Bool {
        hiddenApps.isEmpty && hiddenSystemTitles.isEmpty && appleItems.identifiers.isEmpty && perAppZen.isEmpty
    }

    /// The plan with only these apps hidden: what Per-app actually switched
    /// off, plus any Apple items whose own switch read back as hidden.
    func restricted(toApps apps: Set<String>, apple: Set<AppleMenuSwitch> = []) -> HidingPlan {
        var plan = HidingPlan()
        plan.hiddenApps = hiddenApps.intersection(apps)
        plan.splitApps = splitApps
        plan.shownApps = shownApps.union(hiddenApps.subtracting(apps))
        plan.concealedIdentifiers = concealedIdentifiers.filter { identifier in
            MenuBarItemTag.persistentIdentifierParts(identifier).map { plan.hiddenApps.contains($0.namespace) } ?? false
        }
        plan.appleItems = appleItems.restricted(to: apple)
        plan.protectedAppleItems = protectedAppleItems.intersection(apple)
        plan.concealedIdentifiers.formUnion(plan.appleItems.concealed)
        plan.madeRoom = madeRoom.intersection(plan.concealedIdentifiers)
        return plan
    }

    /// Standard may have installed an assertion alongside individual switches.
    /// Keep its independent coverage even if the grant for switch writes lapsed.
    func confirmingStandardAppleItems(_ confirmed: Set<AppleMenuSwitch>) -> Self {
        var plan = self
        plan.concealedIdentifiers.subtract(appleItems.concealed)
        plan.appleItems = appleItems.restricted(to: confirmed)
        plan.concealedIdentifiers.formUnion(plan.appleItems.concealed)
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
        room: RevealRoom = .none,
        perApp: Bool = false,
        standardAppleItems: Bool = false,
        overflow: Set<String> = []
    ) -> HidingPlan {
        let concealed = concealedSections(revealed: revealed)
        var madeRoom: Set<String> = revealed == nil ? [] : room.concealedVisible(in: assignment)
        if !perApp { madeRoom.formUnion(overflow) }
        var plan = HidingPlan()
        plan.standardAppleItems = standardAppleItems && !perApp
        plan.planAppleItems(assignment: assignment, concealed: concealed, presenting: presentingIdentifiers, perApp: perApp)
        // Per owner app: whether every one of its items is concealed.
        var allConcealed: [String: Bool] = [:]
        var concealedOf: [String: Set<String>] = [:]
        for (identifier, section) in assignment {
            guard let (owner, title) = Self.owner(of: identifier, excluding: ownBundleIDs, perApp: perApp) else { continue }
            // Zen may cover a dedicated Visible owner without touching a system switch.
            // Shared hosts are never eligible for a temporary whole-app hide.
            let temporary = section == .visible && madeRoom.contains(identifier) && !AppleMenuItems.isSharedHost(owner)
            if !temporary, plan.usesStandardSwitch(identifier, owner: owner) { continue }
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
            } else {
                plan.shownApps.insert(owner)
                if !hidden, concealedOf[owner] != nil { plan.splitApps.insert(owner) }
            }
        }
        plan.madeRoom = plan.concealedIdentifiers.intersection(madeRoom)
        return plan
    }

    private mutating func planAppleItems(
        assignment: [String: MenuBarSectionName],
        concealed: Set<MenuBarSectionName>,
        presenting: Set<String>,
        perApp: Bool
    ) {
        if perApp || standardAppleItems {
            let items = AppleItemPlan(assignment: assignment, concealed: concealed, presenting: presenting)
            appleItems = perApp ? items : items.restricted(to: AppleMenuItems.standardSwitches)
            concealedIdentifiers.formUnion(appleItems.concealed)
        }
        if !perApp { protectedAppleItems = AppleItemPlan.assignedHides(in: assignment) }
    }

    private mutating func usesStandardSwitch(_ identifier: String, owner: String) -> Bool {
        guard standardAppleItems, let item = AppleMenuItems.identify(identifier), AppleMenuItems.standardSwitches.contains(item) else { return false }
        if owner != SharedConstants.menuBarHostingBundleID { shownApps.insert(owner) }
        return true
    }

    /// The owner bundle and title of a persisted identifier, or nil for Rebrab's own items and the null namespace.
    private static func owner(of identifier: String, excluding own: Set<String>, perApp: Bool) -> (String, String)? {
        guard let parts = MenuBarItemTag.persistentIdentifierParts(identifier),
              parts.namespace != "null", !own.contains(parts.namespace),
              !AppleMenuItems.requiresIndividualSwitch(identifier),
              !perApp || !AppleMenuItems.isSwitchHost(parts.namespace)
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
