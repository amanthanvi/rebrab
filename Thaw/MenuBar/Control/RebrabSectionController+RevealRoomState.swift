//
//  RebrabSectionController+RevealRoomState.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import MenuBarModel

/// The retries of a plan that would release room (releaseRoomOutliving): after 300 ms, 1 s and 2 s, then none, until a
/// plan installs (reset).
@MainActor
final class RoomReleaseRetry {
    static let waits: [Duration] = [.milliseconds(300), .seconds(1), .seconds(2)]
    private var next = 0
    private var task: Task<Void, Never>?
    /// Tests replace the wait.
    var sleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }

    /// Schedules retry after the next wait, unless one is pending; false once every wait has run, unless repeatingLast,
    /// which goes on with the last wait (2 s) for as long as it is asked.
    func scheduleIfLeft(repeatingLast: Bool = false, _ retry: @escaping @MainActor () -> Void) -> Bool {
        if task != nil { return true }
        guard next < Self.waits.count || repeatingLast else { return false }
        let wait = Self.waits[min(next, Self.waits.count - 1)]
        next += 1
        task = Task { @MainActor [weak self] in
            await self?.sleep(wait)
            // A plan installed meanwhile (reset): this retry never runs, and the handle is the next retry's (#132 r3).
            guard !Task.isCancelled else { return }
            self?.task = nil
            retry()
        }
        return true
    }

    /// A plan installed: the next failure starts the waits again.
    func reset() {
        next = 0
        task?.cancel()
        task = nil
    }
}

/// What the controller keeps of a reveal's room, in one place (RebrabSectionController.roomState).
@MainActor
final class RevealRoomState {
    var zen: ZenConcealment?
    /// Who made the reveal in force, recorded as it starts; nil with none.
    var origin: RoomOrigin?
    /// The display the reveal in force was made on, as MenuBarSection.show chose it.
    var display: CGDirectDisplayID?
    /// The cause, display and forcing MenuBarSection.show has for the reveal it is about to start (noteRevealOrigin takes
    /// them).
    var pendingReveal: (cause: RevealOrigin, display: CGDirectDisplayID?, forcingInline: Bool)?
    /// The drawn row of the user's reveal, read once as it starts: what room is ordered and estimated from while it lasts.
    var row: RevealRoomRow?
    /// A ⌘-drag holds room off until a plan without it is in force and the drag is over.
    var heldOffForDrag = false
    var noRoomInForceSinceDrag = false
    let releaseRetry = RoomReleaseRetry()
    /// Whether an apply was asked for, since the last run, by anything but a room re-plan (runApplications).
    var otherApplyRequested = true
    var inRoomReplan = false
    /// Whether the last activation failed (applyNowReportingFailure).
    var lastActivationFailed = false
}

/// The plan without room didn't install after a MenuBarAgent restart: the restart's retry runs again.
nonisolated struct RoomPlanNotInstalled: Error {}

extension RebrabSectionController {
    var revealOrigin: RoomOrigin? {
        get { roomState.origin }
        set { roomState.origin = newValue }
    }

    var revealDisplay: CGDirectDisplayID? {
        get { roomState.display }
        set { roomState.display = newValue }
    }

    /// Set by MenuBarSection.show just before it starts a reveal.
    var pendingReveal: (cause: RevealOrigin, display: CGDirectDisplayID?, forcingInline: Bool)? {
        get { roomState.pendingReveal }
        set { roomState.pendingReveal = newValue }
    }

    /// What a reveal's room conceals now: the repairs leave these alone (MenuBarSectionControlling).
    var roomConcealedIdentifiers: Set<String> {
        appliedPlan.madeRoom
    }

    var roomHeldOffForDrag: Bool {
        get { roomState.heldOffForDrag }
        set { roomState.heldOffForDrag = newValue }
    }

    var noRoomInForceSinceDrag: Bool {
        get { roomState.noRoomInForceSinceDrag }
        set { roomState.noRoomInForceSinceDrag = newValue }
    }

    var roomReleaseRetry: RoomReleaseRetry {
        roomState.releaseRetry
    }

    /// Applies now, and throws when the activation failed: a MenuBarAgent restart's retry installs the plan this way.
    func applyNowReportingFailure() async throws {
        await applyNow()
        if roomState.lastActivationFailed { throw RoomPlanNotInstalled() }
    }

    /// An apply only a room re-plan asks for (replanRoom).
    func scheduleRoomReplan() {
        roomState.inRoomReplan = true
        defer { roomState.inRoomReplan = false }
        scheduleApply()
    }

    /// Called by scheduleApply: a request that isn't a room re-plan.
    func noteApplyRequested() {
        if !roomState.inRoomReplan { roomState.otherApplyRequested = true }
    }

    /// A plan installed (runApplications): retries of a failed release start over, and room follows what is in force.
    func activationInstalled(_ inForce: HidingPlan) {
        roomState.lastActivationFailed = false
        recordApplied(inForce)
        roomReleaseRetry.reset()
        roomActivationCompleted(inForce)
    }

    /// At a run's end: whether it reports a change (hidingDidChange). A run only room re-plans asked for, whose effective
    /// plan is unchanged, reports none, so it queues no repair (#132 round 1, item 3).
    func runReportsChange(appliedBefore: HidingPlan) -> Bool {
        defer { roomState.otherApplyRequested = false }
        return roomState.otherApplyRequested || appliedPlan != appliedBefore
    }
}

/// The transitions that end a reveal's room before anything is applied again, outside the controller (#132 round 1,
/// item 6): a display change and sleep. The session subscribes at its start (MenuBarControlSession+Resilience).
@MainActor
enum RevealRoomTransitions {
    static var sleeps: AnyPublisher<Void, Never> {
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification).map { _ in () }.eraseToAnyPublisher()
    }

    static func ending(
        _ controller: RebrabSectionController,
        invalidations: AnyPublisher<Void, Never>,
        sleeps: AnyPublisher<Void, Never>
    ) -> [AnyCancellable] {
        [
            invalidations.sink { [weak controller] in controller?.endRoom(because: "the displays changed") },
            sleeps.sink { [weak controller] in controller?.endRoom(because: "the Mac is going to sleep") },
        ]
    }
}

/// The post-restriction repair's and the strand pass's rule for a Visible item (#132 round 2, item 5): a candidate is
/// assigned to Visible and not concealed by a reveal's room. Room breaks the repairs' assumption that nothing assigned to
/// Visible is hidden; any other concealment (macOS's overflow, Rebrab's own) is left to them as before.
nonisolated enum RoomRepairRule {
    static func isVisibleCandidate(section: MenuBarSectionName, identifier: String, roomConcealed: Set<String>) -> Bool {
        section == .visible && !roomConcealed.contains(MenuBarItemTag.canonicalPersistentIdentifier(identifier))
    }
}

/// The Visible items the post-restriction repair may pulse, unpark or confirm (#132 r3): app items hiding can act on,
/// assigned to Visible and not concealed by a reveal's room (RoomRepairRule). Each of the repair's four passes filters
/// these further by its own ledgers and the bar's parked items.
nonisolated enum PostRestrictionCandidates {
    static func visible(_ items: [MenuBarItem], section: (MenuBarItem) -> MenuBarSectionName, roomConcealed: Set<String>) -> [MenuBarItem] {
        items.filter {
            !$0.isControlItem && !$0.tag.isHidingUnsupported
                && RoomRepairRule.isVisibleCandidate(section: section($0), identifier: $0.uniqueIdentifier, roomConcealed: roomConcealed)
        }
    }
}

extension MenuBarSectionControlling {
    /// PostRestrictionCandidates for items, with this controller's sections and room.
    func visibleRepairCandidates(_ items: [MenuBarItem]) -> [MenuBarItem] {
        PostRestrictionCandidates.visible(items, section: { section(for: $0) }, roomConcealed: roomConcealedIdentifiers)
    }

    /// Whether a reveal's room conceals item now.
    func isRoomConcealed(_ item: MenuBarItem) -> Bool {
        roomConcealedIdentifiers.contains(item.canonicalIdentifier)
    }
}

/// The restriction pulse, kept out of the controller's class body.
extension RebrabSectionController {
    @discardableResult
    func pulseRestrictionAfterReflow(liveItems _: [MenuBarItem]) -> Bool {
        guard isRestrictionApplied else { return false }
        scheduleApply()
        return true
    }
}
