//
//  ArrivalPlacement+Visible.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel

/// A Visible arrival's write (#152 round 2): one store move of the icon to beside the marker's anchor, under the one-key
/// scope, so only the icon's key is written. Nothing else is re-applied and the section's other items are never
/// reordered: the move reads the bar, not the record, so an item the record doesn't list is never planned.
/// - It waits, up to readyLooks looks, for the icon drawn on the bar (not in macOS's overflow) with a key, beside an
///   anchor drawn in Visible (not in the overflow either) with a key. Every gate (VisibleBar.refusal), the user's own order
///   and a swap or layout apply under way (VisibleBar.stopped) are checked on each look, again once the lane is held, and
///   again right before each write, the settle retry's included. A swap or layout apply stops it quietly.
/// - What stops it is said: an anchor that isn't drawn, an icon or anchor with no certain key, an icon or anchor in macOS's
///   overflow (even with a key: bringing it out would push an item the user placed into the overflow; two such looks end the
///   wait), a bar it can't read, or a move that would change another key. It never falls back to the section's apply.
/// - The move pairs from a fresh walk when the store asks for one (VisibleBar.freshWalk).
/// - After a write that placed the icon's key, MenuBarAgent is nudged as every write path nudges it (VisibleBar.didWrite),
///   and the bar is walked afresh, nothing written again, until it shows the icon beside its anchor. "Already there" is
///   confirmed by a fresh walk too.
extension ArrivalPlacement {
    /// Where a marker the user set puts an arrival: beside an anchor the user chose, on its left or its right.
    struct Beside: Equatable {
        let anchor: String
        let rightOfAnchor: Bool
    }

    /// The marker's anchor and side, when the user set it in section, else nil. Unlike userSetMarkerIndex it doesn't ask for
    /// the anchor in the record: a Visible placement moves on the bar beside an anchor drawn there (#152 round 2, item 6).
    nonisolated static func userSetMarkerAnchor(
        _ marker: NewItemsPlacement,
        markerSection: MenuBarSectionName?,
        newItemsSection: MenuBarSectionName,
        in section: MenuBarSectionName
    ) -> Beside? {
        guard markerSection == section, newItemsSection == section, let anchor = marker.anchorIdentifier else { return nil }
        switch marker.relation {
        case .leftOfAnchor: return Beside(anchor: anchor, rightOfAnchor: false)
        case .rightOfAnchor: return Beside(anchor: anchor, rightOfAnchor: true)
        case .sectionDefault: return nil
        }
    }

    /// One store read of the icon and its anchor (MechanismPositionStore.arrivalReadiness).
    nonisolated struct Readiness: Equatable, Sendable {
        var iconKeyed: Bool
        var anchorKeyed: Bool
        var iconInOverflow: Bool
        var anchorInOverflow: Bool
        /// Whether the bar was read: without a read neither overflow can be told, so nothing is placed (fails closed).
        var barRead: Bool

        /// Nothing known: no store, or no read.
        static let unknown = Readiness(iconKeyed: false, anchorKeyed: false, iconInOverflow: false, anchorInOverflow: false, barRead: false)
    }

    /// What a Visible placement does to the bar: reads it, and makes its one move with a user edit's lane hold.
    struct VisibleBar {
        /// The lane for a user edit (RepairOrchestrator.enterForUserEdit), held for the read and the move only.
        var enter: @MainActor () async -> RepairLane.Hold?
        var leave: @MainActor (RepairLane.Hold) -> Void
        /// The bar now, from a walk.
        var read: @MainActor () async -> [MenuBarItem]
        /// The bar walked with every known owner answering, these items' owners first (SettledEdit.freshWalk); nil when the
        /// walk failed. The move pairs from it, and the confirmation and "already there" read it.
        var freshWalk: @MainActor ([MenuBarItem]) async -> [MenuBarItem]?
        /// Whether a drawn item is in Visible, as the controller has it.
        var inVisible: @MainActor (MenuBarItem) -> Bool
        /// The bounds of the display the item cache was read on (MenuBarItemManager.itemDisplayID): only its items count
        /// for adjacency. Nil counts every item.
        var display: @MainActor () -> CGRect? = { nil }
        /// The store an explicit Layout edit writes (MenuBarPositionStoreProvider.forLayoutEdit), asked inside the edit.
        var store: @MainActor () -> PermittedPositionStore
        /// The icon's and the anchor's keys and overflow, from one store read (arrivalReadiness), the bar's read off the main
        /// actor first where it can be.
        var readiness: @MainActor (_ icon: MenuBarItem, _ anchor: MenuBarItem, _ peers: [MenuBarItem]) async -> Readiness
        /// The move breaker hears of the write (MoveCircuitBreaker.note(.storeWrite)).
        var noteWrite: @MainActor () -> Void
        /// MenuBarAgent's nudge after a write that placed the icon's key, as every write path gives it
        /// (notePreferredPositionsSelfWrite, moveActivity.noteMoveOperation, requestMenuBarAgentPositionRefresh): whether a
        /// nudge was armed. A write without one isn't confirmed.
        var didWrite: @MainActor () -> Bool
        /// Whether the user ordered the bar since the placement began (MenuBarItemManager.userOrderedVisible).
        var userOrdered: @MainActor () -> Bool
        /// Whether a swap is landing or swapping back, or a profile, a restore or a reset applies: the placement stands
        /// back for it, quietly.
        var stopped: @MainActor () -> Bool
        /// Why no move may be made now, or nil: every gate (visibleGate). Waited out while looking; a refusal once the lane
        /// is held.
        var refusal: @MainActor () -> String?
        var pause: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    }

    /// How long a placement waits for its icon and anchor to be ready: this many looks, readyPoll apart (15 s).
    static let readyLooks = 30
    static let readyPoll: Duration = .milliseconds(500)
    /// Looks that find the icon or its anchor in macOS's overflow before the wait ends: a full bar doesn't clear in 15 s.
    static let overflowLooks = 2
    /// How long the bar has to show the icon beside its anchor after the move: this many looks, besidePoll apart.
    static let besideLooks = 8
    static let besidePoll: Duration = .milliseconds(500)

    /// Why no Visible move may be made now, or nil: Rebrab stood down, Manual or the breaker open (blocker); a section
    /// shown; room made for Hidden; MenuBarAgent restarting; the bar hidden; MenuBarAgent ignoring preferred positions; the
    /// bar settling after a reveal or a hide (the nudge's hold); the screen locked.
    nonisolated static func visibleGate(
        blocker: String?,
        revealed: MenuBarSectionName?,
        roomMade: Bool,
        agentRestarting: Bool,
        barDrawn: Bool,
        agentIgnoresPositions: Bool,
        nudgeHeld: Bool,
        screenLocked: Bool
    ) -> String? {
        if let blocker { return blocker }
        if let revealed { return "\(revealed) is shown" }
        if roomMade { return "Hidden is open with room made" }
        if agentRestarting { return "MenuBarAgent is restarting" }
        if !barDrawn { return "the menu bar is hidden" }
        if agentIgnoresPositions { return "MenuBarAgent ignores preferred positions" }
        if nudgeHeld { return "the menu bar is still settling after a reveal or a hide" }
        if screenLocked { return "the screen is locked" }
        return nil
    }

    /// What one look at the bar says.
    enum Look {
        case ready(icon: MenuBarItem, anchor: MenuBarItem)
        /// The icon is beside its anchor already, by the read in hand (a fresh walk confirms it).
        case alreadyThere(icon: MenuBarItem, anchor: MenuBarItem)
        /// Not yet, and why, as the refusal says if it stays so.
        case notYet(String)
        /// The icon or its anchor is in macOS's overflow, and why.
        case inOverflow(String)
    }

    /// The icon's one move beside the anchor, then MenuBarAgent's nudge and the bar's confirmation.
    static func writeVisible(_ canonical: String, beside: Beside, on bar: VisibleBar) async -> SwapLanding {
        let report = SwapLandingReport()
        var ended = Step.done(nil)
        let landing = await MenuBarItemManager.landSwapOrder(arriving: [canonical], report: report) {
            ended = await waitAndMove(canonical, beside: beside, on: bar, report: report)
            guard case let .done(converged) = ended else { return ended.isAlreadyThere ? true : nil }
            return converged
        }
        switch ended {
        case .alreadyThere: return SwapLanding(confirmed: true, alreadyThere: true)
        case .yielded: return SwapLanding(confirmed: true, placed: landing.placed, yielded: true, posted: landing.posted)
        default: return landing
        }
    }

    /// How a look at the bar, or the whole wait, ended.
    private enum Step {
        /// Not ready yet, and why (nil: as the look before said); or a gate held, with its reason. Both look again.
        case notYet(String?), gated(String)
        /// The icon or its anchor is in macOS's overflow: overflowLooks of these end the wait.
        case inOverflow(String)
        /// The user ordered the bar since the placement began, or a swap or layout apply is under way: it stands back.
        case yielded
        /// The icon is beside its anchor already, as a fresh walk shows.
        case alreadyThere
        /// The move wrote the icon's key (moveHolding to attempt only).
        case moved(icon: MenuBarItem, anchor: MenuBarItem)
        /// What the landing came to: whether the move was written and confirmed; nil when it was stopped.
        case done(Bool?)

        var isAlreadyThere: Bool {
            if case .alreadyThere = self { return true }
            return false
        }
    }

    /// Looks until the icon and its anchor are ready, up to readyLooks times, and makes the move; else says why not.
    private static func waitAndMove(_ canonical: String, beside: Beside, on bar: VisibleBar, report: SwapLandingReport) async -> Step {
        var reason = String(localized: "macOS hasn’t drawn it on the menu bar yet")
        var gate: String?
        var overflowed = 0
        for number in 0 ..< readyLooks {
            if number > 0 { await bar.pause(readyPoll) }
            guard !Task.isCancelled else { return .done(nil) }
            let step = await attempt(canonical, beside: beside, on: bar, report: report)
            switch step {
            case let .notYet(why):
                reason = why ?? reason
                gate = nil
            case let .gated(why):
                gate = why
            case let .inOverflow(why):
                (reason, gate, overflowed) = (why, nil, overflowed + 1)
                if overflowed >= overflowLooks { return .done(skip(canonical, why)) }
            default:
                return step
            }
        }
        if let gate {
            diagLog.info("\(canonical) not written at the New Items marker: \(gate)")
            return .done(nil)
        }
        return .done(skip(canonical, reason))
    }

    /// One look: a swap or layout apply, every gate and the user's order, the bar, and once ready the move under the lane,
    /// MenuBarAgent's nudge and the bar's confirmation.
    private static func attempt(_ canonical: String, beside: Beside, on bar: VisibleBar, report: SwapLandingReport) async -> Step {
        guard !bar.stopped() else { return .yielded }
        // A gate is waited out: a reveal or room made ends, MenuBarAgent comes back.
        if let gate = bar.refusal() { return .gated(gate) }
        guard !bar.userOrdered() else { return .yielded }
        let first = await look(canonical, beside, live: await bar.read(), bar: bar)
        if let step = await step(for: first, canonical, beside, bar: bar) { return step }
        guard let hold = await bar.enter() else { return .done(nil) }
        let held = await moveHolding(hold, canonical, beside: beside, on: bar)
        guard case let .moved(icon, anchor) = held else { return held }
        guard report.placed.contains(canonical) else { return .done(false) }
        guard bar.didWrite() else {
            diagLog.info("\(canonical): written, but MenuBarAgent couldn't be nudged to take it")
            return .done(false)
        }
        return .done(await confirmBeside(canonical, beside: beside, walkingFor: [icon, anchor], bar: bar))
    }

    /// The step a look that isn't ready comes to, nil when it is ready. "Already there" stands only when a fresh walk shows
    /// it too; else the wait goes on.
    private static func step(for look: Look, _ canonical: String, _ beside: Beside, bar: VisibleBar) async -> Step? {
        switch look {
        case .ready:
            return nil
        case let .notYet(why):
            return .notYet(why)
        case let .inOverflow(why):
            return .inOverflow(why)
        case let .alreadyThere(icon, anchor):
            guard let walked = await bar.freshWalk([icon, anchor]) else { return .notYet(String(localized: "Rebrab can’t read the menu bar now")) }
            return shows(canonical, beside, walked, bar: bar) ? .alreadyThere : .notYet(String(localized: "the menu bar’s reads disagree about where it is"))
        }
    }

    /// Under the lane: every gate, the user's order, a swap or layout apply and the bar once more, then the move. The lane
    /// is left on return.
    private static func moveHolding(_ hold: RepairLane.Hold, _ canonical: String, beside: Beside, on bar: VisibleBar) async -> Step {
        defer { bar.leave(hold) }
        if let refused = bar.refusal() {
            diagLog.info("\(canonical) not written at the New Items marker: \(refused)")
            return .done(nil)
        }
        guard !bar.userOrdered(), !bar.stopped() else { return .yielded }
        let live = await bar.read()
        let looked = await look(canonical, beside, live: live, bar: bar)
        guard case let .ready(icon, anchor) = looked else { return await step(for: looked, canonical, beside, bar: bar) ?? .notYet(nil) }
        let moved = await move(icon, beside: beside, anchor: anchor, live: live, bar: bar, hold: hold)
        // The move has returned: a swap waiting for this placement may go on while the bar is read.
        ArrivalPending.token?.end()
        switch moved {
        case true?: return .moved(icon: icon, anchor: anchor)
        case false?: return .done(false)
        case nil: return .yielded
        }
    }

    /// The icon, the anchor and whether the move may be made, from the bar read in hand and one store read.
    private static func look(_ canonical: String, _ beside: Beside, live: [MenuBarItem], bar: VisibleBar) async -> Look {
        guard let icon = live.first(where: { $0.canonicalIdentifier == canonical }) else {
            return .notYet(String(localized: "macOS hasn’t drawn it on the menu bar yet"))
        }
        let visible = live.filter(bar.inVisible)
        guard let anchor = drawnAnchor(beside.anchor, among: visible), anchor.canonicalIdentifier != canonical else {
            return .notYet(String(localized: "the item the New Items marker is next to isn’t on the menu bar"))
        }
        let ready = await bar.readiness(icon, anchor, live)
        // Without a bar read the overflow can't be told: nothing is placed on a guess.
        guard ready.barRead else { return .notYet(String(localized: "Rebrab can’t read the menu bar now")) }
        // Refused even with a key: bringing it out of the overflow, or moving it beside an anchor there, would push an item
        // the user placed into it.
        if ready.iconInOverflow { return .inOverflow(String(localized: "macOS put it in the menu bar’s overflow, so there’s no room to place it")) }
        if ready.anchorInOverflow {
            return .inOverflow(String(localized: "the item the New Items marker is next to is in the menu bar’s overflow, so there’s no room to place it"))
        }
        guard ready.iconKeyed else { return .notYet(String(localized: "macOS hasn’t given it a place in the order yet")) }
        guard ready.anchorKeyed else {
            return .notYet(String(localized: "the item the New Items marker is next to has no certain place in the order"))
        }
        return isBeside(canonical, beside, among: onDisplay(visible, bar.display())) ? .alreadyThere(icon: icon, anchor: anchor) : .ready(icon: icon, anchor: anchor)
    }

    /// The one store write, paired from a fresh walk when the store asks for one and retried once when it says an app's order
    /// hasn't stood yet (SettledEdit). Every gate, the user's order and a swap or layout apply are checked right before each
    /// write, the retry's included. True once it wrote; false when it didn't, noted as the icon's refusal; nil when it
    /// stood back before any write.
    private static func move(
        _ icon: MenuBarItem, beside: Beside, anchor: MenuBarItem, live: [MenuBarItem], bar: VisibleBar, hold: RepairLane.Hold
    ) async -> Bool? {
        let store = bar.store()
        let destination: MoveDestination = beside.rightOfAnchor ? .rightOfItem(anchor) : .leftOfItem(anchor)
        var held = false
        let moved = await SettledEdit.run(
            paired: [icon, anchor],
            liveItems: live,
            store: store,
            walk: { await bar.freshWalk([icon, anchor]) },
            failed: false,
            merge: { $0 || $1 },
            edit: { items, walked in
                guard bar.refusal() == nil, !bar.userOrdered(), !bar.stopped() else {
                    held = true
                    return false
                }
                bar.noteWrite()
                return store.move(
                    item: walked ? SettledEdit.refreshed(icon, in: items) ?? icon : icon,
                    to: walked ? SettledEdit.refreshed(destination, in: items) ?? destination : destination,
                    liveItems: items,
                    experimentalSystemItemHiding: false,
                    permit: StoreWritePermit(hold)
                )
            }
        )
        if moved { return true }
        if held { return nil }
        SwapLandingReport.noteSkipped(String(localized: "the order couldn’t be written"), items: [icon.canonicalIdentifier])
        return false
    }

    private static func skip(_ canonical: String, _ reason: String) -> Bool {
        diagLog.info("\(canonical) not moved to the New Items marker: \(reason)")
        SwapLandingReport.noteSkipped(reason, items: [canonical])
        return false
    }

    /// The anchor among the drawn Visible items: by its identifier, else by its canonical one.
    nonisolated static func drawnAnchor(_ anchor: String, among items: [MenuBarItem]) -> MenuBarItem? {
        let canonical = MenuBarItemTag.canonicalPersistentIdentifier(anchor)
        return items.first { $0.uniqueIdentifier == anchor } ?? items.first { $0.canonicalIdentifier == canonical }
    }

    /// The items on display, or all of them without one.
    nonisolated static func onDisplay(_ items: [MenuBarItem], _ display: CGRect?) -> [MenuBarItem] {
        guard let display else { return items }
        return items.filter { $0.bounds.midX >= display.minX && $0.bounds.midX < display.maxX }
    }

    /// Whether the bar shows the icon next to its anchor, on the marker's side, among the drawn Visible items.
    nonisolated static func isBeside(_ canonical: String, _ beside: Beside, among items: [MenuBarItem]) -> Bool {
        let ordered = items.sorted { $0.bounds.minX < $1.bounds.minX }
        guard let anchor = drawnAnchor(beside.anchor, among: ordered),
              let anchorIndex = ordered.firstIndex(where: { $0.uniqueIdentifier == anchor.uniqueIdentifier }),
              let iconIndex = ordered.firstIndex(where: { $0.canonicalIdentifier == canonical })
        else { return false }
        return iconIndex == anchorIndex + (beside.rightOfAnchor ? 1 : -1)
    }

    /// Whether a walk shows the icon beside its anchor among its Visible items on the item cache's display.
    private static func shows(_ canonical: String, _ beside: Beside, _ walked: [MenuBarItem], bar: VisibleBar) -> Bool {
        isBeside(canonical, beside, among: onDisplay(walked.filter(bar.inVisible), bar.display()))
    }

    /// Walks the bar afresh until it shows the icon beside its anchor, up to besideLooks times; a walk that fails counts as
    /// not shown. Nothing is written again.
    private static func confirmBeside(_ canonical: String, beside: Beside, walkingFor items: [MenuBarItem], bar: VisibleBar) async -> Bool {
        for number in 0 ..< besideLooks {
            if number > 0 { await bar.pause(besidePoll) }
            guard !Task.isCancelled else { return false }
            if let walked = await bar.freshWalk(items), shows(canonical, beside, walked, bar: bar) { return true }
        }
        diagLog.info("\(canonical): the bar doesn't show it beside the New Items marker's anchor yet")
        return false
    }
}
