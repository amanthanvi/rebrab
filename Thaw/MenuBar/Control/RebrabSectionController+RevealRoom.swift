//
//  RebrabSectionController+RevealRoom.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel

/// Layout › "While Hidden is shown" (MB-SEC-045, 079): what else an inline reveal of Hidden conceals to make room for it.
nonisolated enum RevealRoomSetting: String, CaseIterable, Sendable {
    case off
    /// Every app item in Visible.
    case shown
    /// The app items in Visible left of Rebrab's icon.
    case leftOfIcon

    var localized: String {
        switch self {
        case .off: String(localized: "Leave Shown items")
        case .shown: String(localized: "Hide Shown items")
        case .leftOfIcon: String(localized: "Hide items left of Rebrab’s icon")
        }
    }

    /// Whether room can't be made: Per-app hiding is chosen, or in force. One rule for the controller and the Settings
    /// picker, so the picker is never enabled while the controller makes no room, nor the other way round.
    static func isUnavailable(perAppChosen: Bool, perAppInForce: Bool) -> Bool {
        perAppChosen || perAppInForce
    }
}

/// Who made the reveal in force, for its room, recorded once as it starts (noteRevealOrigin): room is made only for the
/// user's own. Read from the reveal's cause (#108's RevealOrigin, which MenuBarSection.show passes) and the attribution.
nonisolated enum RoomOrigin: Equatable, Sendable {
    /// A request (a click on Rebrab's icon or an empty bar, a hotkey, `rebrab://toggle-hidden`, an App Intent), or a hover.
    /// Not a module's reveal-section, which is Rebrab's own (policy) or a hold.
    case user
    /// "Show every section while dragging": it keeps this origin after the mouse comes up.
    case drag
    /// Rebrab's own reveal: always-show, the zen restore, a module's reveal-section without a hold, any automatic one.
    case policy
    /// A module's hold (HeldSectionReveals).
    case moduleHold
    /// Scroll-to-show (RevealCause.isScroll).
    case scroll
    /// The user's reveal, after a transition ended its room (endRoom): it stays revealed, without room.
    case lapsed
}

/// What #108's RevealOrigin doesn't tell apart: a hover and a scroll are both gestures to the lock, but only a scroll is
/// a gesture to room (#132 round 1, item 4). HIDEventManager.handleShowOnScroll sets it around its reveal.
nonisolated enum RevealCause {
    @TaskLocal static var isScroll = false
}

/// What a reveal's room depends on that the controller doesn't keep itself, read from the app when a plan is made, for
/// the reveal's display.
nonisolated struct RevealRoomGates: Equatable, Sendable {
    var setting: RevealRoomSetting = .off
    /// The reveal being made, or in force, is Rebrab's own (RevealAttribution).
    var revealIsPolicy = false
    /// It is a module's hold.
    var revealIsModuleHold = false
    /// It is a scroll's (RevealCause).
    var revealIsScroll = false
    /// "Always show Hidden" is on for the reveal's display.
    var hiddenAlwaysShown = false
    /// The Rebrab Bar is open: it shows Hidden in its own window and needs no room on the bar.
    var rebrabBarShown = false
    /// An item is being ⌘-dragged now (HIDEventManager's own flag, not AppState's mirror, which lands a hop later).
    var dragging = false
    /// A module holds Hidden open (HeldSectionReveals): a hold can last minutes, and Visible would be gone for all of it.
    var hiddenHeld = false
    /// Per-app hiding is the chosen method (Layout's Hiding method), whether or not it started.
    var perAppChosen = false
}

/// The items drawn on one display's bar, left to right, from cached geometry: what room is estimated and ordered from
/// (#132 round 1, item 8). An item folded into macOS's overflow, or on another display, isn't in it.
nonisolated struct RevealRoomRow: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        var identifier: String
        var bundle: String?
        var width: CGFloat
    }

    var entries: [Entry] = []
    /// Rebrab's icon, by canonical identifier, matched as its own control item (matchesVisibleControlItem).
    var icon: String?

    var identifiers: [String] {
        entries.map(\.identifier)
    }

    /// The row from the cached items: drawn, centred on display, and right of macOS's overflow button when one is drawn
    /// there (what is left of it is folded).
    static func make(items: [MenuBarItem], display: CGRect, overflowButtonMaxX: CGFloat?) -> RevealRoomRow {
        let drawn = items
            .filter { item in
                item.isOnScreen && display.contains(CGPoint(x: item.bounds.midX, y: item.bounds.midY))
                    && overflowButtonMaxX.map { item.bounds.minX >= $0 } != false
            }
            .sorted { $0.bounds.minX < $1.bounds.minX }
        return RevealRoomRow(
            entries: drawn.map { Entry(identifier: $0.canonicalIdentifier, bundle: $0.tag.namespace.bundleIdentifier, width: $0.bounds.width) },
            icon: drawn.first { $0.tag.matchesVisibleControlItem }?.canonicalIdentifier
        )
    }
}

/// The room a reveal makes. Room is made only while an inline reveal of Hidden the
/// user made is in force, on the display it was made on, with Standard hiding; it ends with the reveal or a transition
/// (endRoom), a failed replacement included (releaseRoomOutliving), and a change of gate re-plans (replanRoom).
extension RebrabSectionController {
    /// Records who made the reveal now in force, and on which display, as it starts. A reveal MenuBarSection.show didn't
    /// start (Rebrab's own) has no cause and no display, and makes no room.
    func noteRevealOrigin() {
        let pending = pendingReveal
        pendingReveal = nil
        revealDisplay = pending?.display
        // A reveal forced onto the bar is a drag's, whatever asked for it (#132 round 2, item 6).
        let origin = pending?.forcingInline == true ? .drag : Self.origin(gates(on: pending?.display), cause: pending?.cause)
        revealOrigin = origin
        // The drawn row is read once, as the user's reveal starts: what room hides isn't drawn after, so a later read
        // would give the room back (#132 round 2, item 1). Without it there is no room.
        roomState.row = origin == .user ? pending?.display.flatMap { context?.revealRoomRow(on: $0) } : nil
    }

    /// The gates on displayID, as the app reads them now.
    func gates(on displayID: CGDirectDisplayID?) -> RevealRoomGates {
        context?.revealRoomGates(on: displayID) ?? RevealRoomGates()
    }

    static func origin(_ gates: RevealRoomGates, cause: RevealOrigin?) -> RoomOrigin {
        if gates.dragging { return .drag }
        if gates.revealIsModuleHold { return .moduleHold }
        if gates.revealIsPolicy { return .policy }
        switch cause {
        case .request: return .user
        case .gesture: return gates.revealIsScroll ? .scroll : .user
        case .automatic, nil: return .policy
        }
    }

    /// The room the plan in force makes, with the drawn items it adds to Visible: none unless the user's own reveal of
    /// Hidden is in force, unlocked, on a known display, and no ⌘-drag holds room off.
    func revealRoom() -> (room: HidingPlan.RevealRoom, row: RevealRoomRow) {
        guard unlockedReveal == .hidden, revealOrigin == .user, !roomState.heldOffForDrag, let display = revealDisplay,
              let row = roomState.row
        else { return (.none, RevealRoomRow()) }
        return (revealRoomRule(gates: gates(on: display), row: row), row)
    }

    /// The room an inline reveal of Hidden would make with gates and the drawn row: none under Per-app hiding (chosen or
    /// in force), which would switch every Visible app off in System Settings on each reveal, while always-show holds
    /// Hidden, while the Rebrab Bar is open, during a ⌘-drag, whose drop targets in Visible must stay drawn, or while a
    /// module holds Hidden.
    func revealRoomRule(gates: RevealRoomGates, row: RevealRoomRow) -> HidingPlan.RevealRoom {
        guard !RevealRoomSetting.isUnavailable(perAppChosen: gates.perAppChosen, perAppInForce: hider.isPerApp),
              !gates.hiddenAlwaysShown, !gates.rebrabBarShown, !gates.dragging, !gates.hiddenHeld
        else { return .none }
        switch gates.setting {
        case .off:
            return .none
        case .shown:
            return .shown
        case .leftOfIcon:
            // The icon's place is the drawn one; without it on this display's bar nothing more is concealed.
            return .leftOfIcon(visibleOrder: row.identifiers, icon: row.icon ?? "")
        }
    }

    /// The plan for the record, presents and own items with revealed shown and room made. Drawn items the record
    /// doesn't assign count as Visible for the room only; nothing is recorded.
    func plan(revealed: MenuBarSectionName?, room: (room: HidingPlan.RevealRoom, row: RevealRoomRow)) -> HidingPlan {
        // A switched-off app's listed item never raises the assertion (MenuBarItemAXProvider.hidingAssignment).
        let switchedOff = MenuBarItemAXProvider.listedOnly(in: context?.liveItems ?? []).switchedOff
        let concealed = HidingPlan.concealedSections(revealed: revealed)
        var assignment = record.assignment
        // Room only with a revealed section, as HidingPlan.make has it, so the plan never relies on its caller (#132 r3).
        if room.room != .none, revealed != nil {
            // Only the drawn, unassigned items the rule itself hides are taken as Visible (#132 round 2, item 9): any
            // other would make its app split, and the plan with room would hide less than the plan without it.
            let unassigned = room.row.identifiers.map(SectionLayoutRecord.key).filter { assignment[$0] == nil }
            var trial = assignment
            for key in unassigned { trial[key] = .visible }
            let concealed = room.room.concealedVisible(in: trial)
            for key in unassigned where concealed.contains(key) { assignment[key] = .visible }
        }
        var temporary = overflowRoom(in: &assignment, revealed: revealed)
        if !hider.isPerApp { temporary.formUnion(zenRoom(in: &assignment, switchedOff: switchedOff)) }
        if hider.isPerApp || AppleMenuItems.hasStandardConsent {
            // Do not hide a pair of identically named items by changing one switch.
            for item in context?.liveItems ?? [] where item.tag.instanceIndex > 0 && AppleMenuItems.ambiguousSwitch(item.canonicalIdentifier) != nil {
                assignment[item.canonicalIdentifier] = .visible
            }
        }
        var plan = HidingPlan.make(
            assignment: MenuBarItemAXProvider.hidingAssignment(assignment, switchedOff: switchedOff, concealed: concealed),
            revealed: revealed,
            presenting: presentingBundleIDs,
            presentingIdentifiers: unlockedPresenting,
            ownBundleIDs: ownBundleIDs,
            room: room.room,
            perApp: hider.isPerApp,
            standardAppleItems: AppleMenuItems.hasStandardConsent,
            overflow: temporary
        )
        plan.perAppZen = perAppZenRoom(in: assignment, revealed: revealed, switchedOff: switchedOff)
        if !plan.appleItems.identifiers.isEmpty {
            plan.appleItems.observed = observedAppleSwitches.intersection(plan.appleItems.requested)
        }
        // Listed items' owners (drawn or retained) that the plan doesn't hide are known to be shown.
        let listedOwners = Set((context?.liveItems ?? []).compactMap(\.tag.namespace.bundleIdentifier))
        plan.shownApps.formUnion(listedOwners.subtracting(plan.hiddenApps).subtracting(ownBundleIDs))
        return plan
    }

    /// The width a user's inline reveal of Hidden on displayID would free: the drawn widths, on that display's bar, of
    /// the apps the room rule adds to the plan's hidden apps. A split app (an item in the section revealed), a presented
    /// app and a folded item free nothing. Zero where no room would be made: a drag's reveal, Rebrab's own, a module's
    /// hold, a scroll, or Hidden locked.
    func revealRoomFreedWidth(on displayID: CGDirectDisplayID, cause: RevealOrigin) -> CGFloat {
        let gates = gates(on: displayID)
        let locked = context?.lockedSections ?? []
        guard Self.origin(gates, cause: cause) == .user, !RevealGate.sectionsShown(revealing: .hidden).contains(where: locked.contains)
        else { return 0 }
        let stored = revealOrigin == .user && revealDisplay == displayID ? roomState.row : nil
        let row = stored ?? context?.revealRoomRow(on: displayID) ?? RevealRoomRow()
        let rule = revealRoomRule(gates: gates, row: row)
        guard rule != .none else { return 0 }
        let added = plan(revealed: .hidden, room: (rule, row)).hiddenApps.subtracting(plan(revealed: .hidden, room: (.none, row)).hiddenApps)
        return row.entries.filter { $0.bundle.map(added.contains) == true }.reduce(0) { $0 + $1.width }
    }

    /// Re-plans when a gate changed and room could change: a user's reveal of Hidden in force with the setting on, or
    /// room in force. Otherwise nothing runs (#132 round 1, item 5). A run only room re-plans asked for, whose effective
    /// plan is unchanged, queues no repair (runApplications).
    func replanRoom() {
        guard couldMakeRoom || hasOverflowRoom || !appliedPlan.madeRoom.isEmpty else { return }
        scheduleRoomReplan()
    }

    /// Whether room could be made now: the user's own unlocked reveal of Hidden is in force, with the setting on.
    var couldMakeRoom: Bool {
        unlockedReveal == .hidden && revealOrigin == .user && gates(on: revealDisplay).setting != .off
    }

    /// Ends the room of the reveal in force before a transition reapplies or reinstalls anything (#132 round 1, item 6):
    /// a profile or trigger commit, a layout reset, a display change, sleep, a MenuBarAgent restart, a stand-down, a
    /// reveal lock turned on. The reveal stays, without room; only a new reveal can make it again, whatever the setting
    /// is now or later (#132 r3). Returns whether room was in force.
    @discardableResult
    func endRoom(because why: String) -> Bool {
        resetOverflowRoom()
        let wasInForce = !appliedPlan.madeRoom.isEmpty
        let couldMake = couldMakeRoom
        // Whatever the setting, the reveal keeps no room after a transition, so a later switch to a room setting can't
        // make it from a row read before it.
        if revealOrigin == .user { revealOrigin = .lapsed }
        roomState.row = nil
        // Nothing to apply with the setting off and no room in force: no apply, no repair (#132 round 2, item 2).
        guard couldMake || wasInForce else { return false }
        diagLog.info("Reveal room ends: \(why)")
        scheduleRoomReplan()
        return wasInForce
    }

    /// A ⌘-drag began: room is revoked at once, active or pending, and stays off until a plan without it is in force and
    /// the drag is over (#132 round 1, item 7).
    func dragStarted() {
        guard couldMakeRoom || hasOverflowRoom || !appliedPlan.madeRoom.isEmpty else { return }
        roomState.heldOffForDrag = true
        roomState.noRoomInForceSinceDrag = false
        scheduleRoomReplan()
    }

    /// The ⌘-drag ended: room comes back once a plan without it was in force meanwhile.
    func dragEnded() {
        if roomState.heldOffForDrag, roomState.noRoomInForceSinceDrag { roomState.heldOffForDrag = false }
        replanRoom()
    }

    /// After an activation completed (runApplications): the drag hold-off follows what is in force, and when the plan in
    /// force makes room the next one wouldn't (the reveal or a gate changed meanwhile), it is applied again.
    func roomActivationCompleted(_ inForce: HidingPlan) {
        if roomState.heldOffForDrag, inForce.madeRoom.isEmpty {
            roomState.noRoomInForceSinceDrag = true
            if !gates(on: revealDisplay).dragging {
                roomState.heldOffForDrag = false
                requestApplyAgain()
            }
        }
        if Self.roomOutlives(applied: inForce, next: currentPlan()) { requestApplyAgain() }
    }

    /// Whether the plan in force still makes room that next doesn't: a reveal that ended, or a gate that closed.
    nonisolated static func roomOutlives(applied: HidingPlan, next: HidingPlan) -> Bool {
        !applied.madeRoom.isEmpty && !applied.madeRoom.isSubset(of: next.madeRoom.union(next.perAppZen))
    }

    /// After next failed to install (#76 r2 Sol 1, #132 r1 item 2): Standard keeps the old assertion when an activation
    /// fails, so room a reveal made would stay in force after the reveal ended. The plan is retried after 300 ms, 1 s and
    /// 2 s, as a MenuBarAgent restart's reinstall is; while a reveal lock is configured the old assertion, which still
    /// conceals every locked section, is never dropped. Only after the retries, with no lock, is it dropped, which shows
    /// every concealed section, Always Hidden too, until the plan installs.
    func releaseRoomOutliving(_ next: HidingPlan) {
        roomState.lastActivationFailed = true
        guard Self.roomOutlives(applied: appliedPlan, next: next) else { return }
        // With a lock on, the retries go on every 2 s after the three waits: the old assertion stays, failing closed, and
        // the room can outlast its reveal until a release installs (#132 round 2, item 4). A retry is a room re-plan: a
        // failed one reports no hiding change, so it queues no settle, repair or capture; one that installs does, since
        // the plan in force changes (#132 r3).
        let locked = context?.isAnyRevealLockOn == true
        let retrying = roomReleaseRetry.scheduleIfLeft(repeatingLast: locked) { [weak self] in self?.scheduleRoomReplan() }
        if retrying || locked {
            diagLog.warning("The plan without room didn't install; keeping the assertion in force\(retrying ? " and trying again" : "")")
            return
        }
        diagLog.warning("The plan without room didn't install after retries; dropping the assertion that made room")
        hider.dropHiding()
        recordApplied(HidingPlan())
        requestApplyAgain()
    }
}
