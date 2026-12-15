//
//  HeldItemReveals.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel

/// Items other apps asked to keep shown with rebrab://reveal-item?hold=true. An item hides when its last holder
/// lets go, and a module that quits lets go of everything, so a crash can't leave items stuck in view.
@MainActor
final class HeldItemReveals {
    /// The app's held reveals, which Zen's start and end and Privacy's withdrawal read (#416). Nothing else conceals an
    /// item a hold shows: a hold's presentation is its own token, and other opens end only theirs.
    private(set) static weak var current: HeldItemReveals?

    /// The hold's own presentation of one item: the controller that showed it and the token it gave (#416). Ending it
    /// ends that presentation only, so an open made by a click, Search or a timer keeps its own token, timer and grant.
    struct Handle: Equatable {
        /// The controller's `MenuBarManager.sectionControllerGeneration`, never an address a later controller can reuse (#480).
        let controllerGeneration: UInt64
        let token: UInt64
    }

    private let begin: (String) -> Handle?
    private let end: (String, Handle?) -> Void
    /// Whether nothing may be shown now: Zen Mode is on, which keeps hidden items out of sight (#245), or its end waits for
    /// a drag to stop (MB-REV-016b).
    private let isSuppressed: () -> Bool
    private var holders: [String: Set<String>] = [:]
    /// The items the holds show now, with their handles. A hold kept while Zen Mode is on shows nothing, so it has none.
    private var shown: [String: Handle?] = [:]

    init(
        begin: @escaping (String) -> Handle?,
        end: @escaping (String, Handle?) -> Void,
        isSuppressed: @escaping () -> Bool = { false }
    ) {
        self.begin = begin
        self.end = end
        self.isSuppressed = isSuppressed
    }

    /// Holds that show and hide through two plain actions, with no handle; tests record them.
    convenience init(reveal: @escaping (String) -> Void, conceal: @escaping (String) -> Void, isSuppressed: @escaping () -> Bool = { false }) {
        self.init(begin: { reveal($0); return nil }, end: { identifier, _ in conceal(identifier) }, isSuppressed: isSuppressed)
    }

    /// The holds for manager's menu bar: each hold's presentation is its own token on the section controller it has
    /// when the hold shows, and ends only there (#416), and nothing is shown while its Zen Mode is on. Tests replace the
    /// two actions.
    static func make(
        for manager: MenuBarManager,
        reveal: ((String) -> Void)? = nil,
        conceal: ((String) -> Void)? = nil
    ) -> HeldItemReveals {
        if let reveal, let conceal {
            return HeldItemReveals(reveal: reveal, conceal: conceal, isSuppressed: { [weak manager] in manager?.automaticRevealsHeldForZen == true })
        }
        return HeldItemReveals(
            begin: { [weak manager] identifier in
                guard let manager else { return nil }
                return Handle(controllerGeneration: manager.sectionControllerGeneration, token: manager.sectionController.beginTemporaryItemReveal(identifier))
            },
            end: { [weak manager] identifier, handle in
                // A controller replaced since has no presentation of this hold's; its tokens are its own.
                guard let handle, let manager, manager.sectionControllerGeneration == handle.controllerGeneration else { return }
                manager.sectionController.endTemporaryItemReveal(identifier, token: handle.token)
            },
            isSuppressed: { [weak manager] in manager?.automaticRevealsHeldForZen == true }
        )
    }

    /// Shows the hold's presentation of identifier, a new one each time; the one it replaces ends after, so the item
    /// never leaves the bar in between.
    private func show(_ identifier: String) {
        let replaced = shown[identifier]
        shown[identifier] = .some(begin(identifier))
        // Plain actions have no handle to end; showing again is all they did before.
        if case let .some(.some(old)) = replaced { end(identifier, old) }
    }

    /// Ends the hold's presentation of identifier, and nothing else's. A hold that shows nothing (Zen) ends nothing.
    private func hide(_ identifier: String) {
        guard let handle = shown.removeValue(forKey: identifier) else { return }
        end(identifier, handle)
    }

    func isHeld(_ identifier: String) -> Bool {
        holders[identifier] != nil
    }

    func isHeld(_ identifier: String, by sender: String) -> Bool {
        holders[identifier]?.contains(sender) == true
    }

    /// Makes these the app's holds, the ones Zen and Privacy read.
    func makeCurrent() {
        Self.current = self
    }

    /// Shows the item on every hold, not only the first: a click or another
    /// reveal may have hidden it since, and a new hold should bring it back.
    /// While Zen Mode is on the hold is kept and nothing is shown; ``resumeReveals()`` shows it when Zen ends.
    func hold(_ identifier: String, for sender: String) {
        holders[identifier, default: []].insert(sender)
        if !isSuppressed() {
            show(identifier)
        }
    }

    /// Zen Mode started: hides what the holds showed, and keeps every holder.
    func suspendReveals() {
        for identifier in holders.keys.sorted() {
            hide(identifier)
        }
    }

    /// Zen Mode ended: shows every item still held, from the holders as they are now.
    func resumeReveals() {
        guard !isSuppressed() else { return }
        for identifier in holders.keys.sorted() {
            show(identifier)
        }
    }

    func release(_ identifier: String, for sender: String) {
        guard var current = holders[identifier], current.remove(sender) != nil else { return }
        if current.isEmpty {
            holders[identifier] = nil
            hide(identifier)
        } else {
            holders[identifier] = current
        }
    }

    /// Lets go of what release-item names for this sender: one item by item-id, or every item of the
    /// bundle, since the app's items may have changed since the hold. Returns the items let go of.
    /// Exactly one of the two must be given, so a URL with both can't release another app's item.
    @discardableResult
    func release(bundle: String?, itemID: String?, for sender: String) -> [String] {
        let bundle = bundle.flatMap { $0.isEmpty ? nil : $0 }
        let itemID = itemID.flatMap { $0.isEmpty ? nil : $0 }
        let named: [String] = switch (bundle, itemID) {
        case let (nil, itemID?):
            [MenuBarItemTag.canonicalPersistentIdentifier(itemID)]
        case let (bundle?, nil):
            holders.keys.filter { $0.hasPrefix("\(bundle):") }.sorted()
        default:
            []
        }
        let held = named.filter { holders[$0]?.contains(sender) == true }
        for identifier in held {
            release(identifier, for: sender)
        }
        return held
    }

    /// Lets go of every item one sender held, as when the sender quits.
    func releaseAll(for sender: String) {
        for identifier in holders.keys.sorted() where holders[identifier]?.contains(sender) == true {
            release(identifier, for: sender)
        }
    }

    /// Every sender that holds an item now, for Privacy's withdrawal (#416).
    var senders: Set<String> {
        holders.values.reduce(into: []) { $0.formUnion($1) }
    }

    /// Privacy's logical withdrawal (#416): these senders hold nothing from now on, and nothing is concealed yet.
    /// Returns the items left with no holder, which ``concealUnheld(_:)`` hides once the action's writes are done.
    func withdraw(senders withdrawn: Set<String>) -> [String] {
        var unheld: [String] = []
        for identifier in holders.keys.sorted() {
            guard let current = holders[identifier] else { continue }
            let remaining = current.subtracting(withdrawn)
            guard remaining.count != current.count else { continue }
            if remaining.isEmpty {
                holders[identifier] = nil
                unheld.append(identifier)
            } else {
                holders[identifier] = remaining
            }
        }
        return unheld
    }

    /// The physical step after a withdrawal: hides each item only if nobody holds it now, so a hold made since keeps
    /// its item shown.
    func concealUnheld(_ identifiers: [String]) {
        for identifier in identifiers where holders[identifier] == nil {
            hide(identifier)
        }
    }
}
