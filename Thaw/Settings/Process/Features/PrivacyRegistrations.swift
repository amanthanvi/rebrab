//
//  PrivacyRegistrations.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The ordinary registrations an approvals action withdraws (#416): item holds, the hidden section's hold and Spaces
/// watches, each keyed by the sender's bundle identifier. They are read live, when the action starts and again when it
/// checks its result, and an action that finds nothing creates nothing: the item holds and their quit watcher are only
/// read if they exist. Built-in senders, Now Playing and Widgets' process watches are never touched.
@MainActor
struct PrivacyRegistrations {
    /// Which owners an action withdraws.
    enum Scope: Equatable {
        /// End, Add and turning the switch on withdraw nothing.
        case none
        /// Remove: every ordinary owner whose key equals the removed row as admission compares them, by Swift `==`.
        case family(String)
        /// Off and Reset: every ordinary owner.
        case allOrdinary

        func selects(_ owner: String) -> Bool {
            switch self {
            case .none: false
            case let .family(row): owner == row
            case .allOrdinary: true
            }
        }
    }

    var items: () -> HeldItemReveals? = { HeldItemReveals.current }
    var section: () -> HeldSectionReveals? = { HeldSectionReveals.current }
    var spaces: () -> SpaceReporter? = { SpaceReporter.shared }
    /// Whether an owner is Rebrab's own (any build, partner or module), whose holdings no approval removal releases.
    var isBuiltIn: (String) -> Bool = { SettingsURIApprovalGate.claimsToBeRebrab($0, ownBundleIdentifier: Bundle.main.bundleIdentifier) }

    /// The ordinary owners in scope now.
    func owners(in scope: Scope) -> Set<String> {
        guard scope != .none else { return [] }
        var all = items()?.senders ?? []
        all.formUnion(section()?.senders ?? [])
        all.formUnion(spaces()?.watchers ?? [])
        return all.filter { scope.selects($0) && !isBuiltIn($0) }
    }

    /// Whether any ordinary owner in scope is registered now: Remove's live proof for a row no longer stored (r3 §3).
    func hasOwner(in scope: Scope) -> Bool {
        !owners(in: scope).isEmpty
    }

    /// The logical withdrawal, made before the action's first write: the owners in scope hold and watch nothing from
    /// now on. What it leaves to conceal is concealed by ``Withdrawal/reconcile()``, once, before the readback.
    func withdraw(_ scope: Scope) -> Withdrawal {
        let owners = owners(in: scope)
        guard !owners.isEmpty else { return Withdrawal(items: nil, unheldItems: [], section: nil, sectionUnheld: false) }
        let items = items()
        let section = section()
        let unheldItems = items?.withdraw(senders: owners) ?? []
        let sectionUnheld = section?.withdraw(senders: owners) ?? false
        spaces()?.withdraw(senders: owners)
        return Withdrawal(items: items, unheldItems: unheldItems, section: section, sectionUnheld: sectionUnheld)
    }

    /// What a withdrawal owes the bar. It runs once, on every exit, whether the action is confirmed or not, and hides
    /// only what nobody holds when it runs.
    final class Withdrawal {
        private let items: HeldItemReveals?
        private let unheldItems: [String]
        private let section: HeldSectionReveals?
        private let sectionUnheld: Bool
        private var isReconciled = false

        fileprivate init(items: HeldItemReveals?, unheldItems: [String], section: HeldSectionReveals?, sectionUnheld: Bool) {
            self.items = items
            self.unheldItems = unheldItems
            self.section = section
            self.sectionUnheld = sectionUnheld
        }

        func reconcile() {
            guard !isReconciled else { return }
            isReconciled = true
            if !unheldItems.isEmpty { items?.concealUnheld(unheldItems) }
            if sectionUnheld { section?.concealIfUnheld() }
        }
    }
}
