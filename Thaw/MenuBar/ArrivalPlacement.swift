//
//  ArrivalPlacement.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// MB-SEC-041: under Rebrab's controller a new app's first icon goes where the user put Layout's
/// New Items marker. A marker the user set is their standing instruction, so the placement is the user's edit:
/// - the record first, explicit, with the icon as the only moved item, its order worked out inside the commit from the
///   order Layout lists (so a ⌘-drag the mirror hasn't taken yet stands);
/// - then the bar, through the guarded writer, under the one-key allowlist a swap's landing uses (SwapWriteScope, its
///   arriving item the icon): in Visible one move of the icon beside the marker's anchor, in a concealed section its order
///   written once. Each write resolves the icon's key from its own pairing under the writer lock, and a plan that would
///   change any other key, a respace included, is refused whole and writes nothing.
///
/// Only a marker the user set counts (userSetMarkerIndex): the default one, and every fallback, leave the icon an
/// assignment, as before. Placements run one at a time (enqueue). None runs while Rebrab is stood down, in Manual (the
/// bar is the user's there, and the cache mirror would take the record back to it), or while the move breaker is open;
/// one waits while a profile, a restore or a reset applies. The user's own order wins: a ⌘-drag or a Layout edit since the
/// placement began stops its write. Nothing says placed unless the store wrote the icon's key.
@MainActor
enum ArrivalPlacement {
    /// What placing an arrival on the bar came to.
    enum Outcome: Equatable {
        /// The store wrote the icon's key, nothing refused it, and in Visible the bar shows it at the marker.
        case placed
        /// The writer refused it or skipped it, with why: the icon stays where macOS put it, in its section.
        case refused(String)
        /// Nothing refused it, and nothing says it is there: the store wrote no key, the bar didn't confirm it, or the user's
        /// own order came first.
        case notConfirmed
        /// The bar already shows it beside the marker's anchor: nothing written, nothing said (#152 round 2, item 10).
        case alreadyThere
    }

    /// A committed place: the section's order in the record before the placement and after it.
    struct Commit: Equatable {
        let section: MenuBarSectionName
        let before: [String]
        let after: [String]
        /// The icon placed.
        var identifier = ""
    }

    /// The placement running now: the next one waits for it, so no landing holds another's icon fixed (#152 round 1, item 1).
    private static var chain: Task<Outcome?, Never>?
    /// Placements between their commit and the end of their store write: a swap waits for them
    /// (SwapEnvironment.layoutEditPending), and drift correction stands back (driftEligibility). A Visible placement ends its
    /// count once the move returns, before the bar's confirmation reads (#152 round 2, item 4). The count is the task's
    /// (ArrivalPending.pendingCount): the app's one, or a test's own (#152 round 3, item 11).
    static var pending: Int {
        ArrivalPending.pendingCount.value
    }

    /// A count of placements pending.
    @MainActor
    final class PendingCount {
        fileprivate(set) var value = 0

        nonisolated init() {}
    }

    /// One placement's count in pending, ended once, by the move or by the placement's end, in the count it began in.
    @MainActor
    final class PendingToken {
        private let count: PendingCount
        private var ended = false

        var isEnded: Bool {
            ended
        }

        fileprivate init(_ count: PendingCount) {
            self.count = count
        }

        func end() {
            guard !ended else { return }
            ended = true
            count.value -= 1
        }
    }

    /// Counts a placement in pending until its token ends.
    static func beginPending() -> PendingToken {
        let count = ArrivalPending.pendingCount
        count.value += 1
        return PendingToken(count)
    }
    /// How long a placement waits for a profile apply, a restore or a reset before leaving the icon an assignment: this many
    /// looks, layoutApplyPoll apart (20 s).
    static let layoutApplyLooks = 40
    static let layoutApplyPoll: Duration = .milliseconds(500)

    /// Runs placement once every placement before it has landed. Returns its task, whose value is what the placement came
    /// to (nil when none was tried: no key yet in a concealed section, no marker the user set, or a blocker); an answer to
    /// MB-SEC-042's prompt reads it.
    @discardableResult
    static func enqueue(_ placement: NewIconArrivals.Placement, in environment: Environment) -> Task<Outcome?, Never> {
        let previous = chain
        let task = Task { @MainActor in
            _ = await previous?.value
            return await place(placement, in: environment)
        }
        chain = task
        return task
    }

    /// Commits the icon's place at the marker the user set, then writes it to the bar. Returns what it came to, nil when
    /// nothing was tried.
    @discardableResult
    static func place(_ placement: NewIconArrivals.Placement, in environment: Environment) async -> Outcome? {
        let identifier = placement.identifier
        let canonical = MenuBarItemTag.canonicalPersistentIdentifier(identifier)
        // A concealed placement writes the icon's key: with none yet it is an assignment, with no commit and no lane asked
        // for (#152 round 2, item 8).
        if placement.section != .visible, await !environment.hasKey(identifier) {
            diagLog.info("\(identifier) stays an assignment: macOS hasn’t given it a place in the order yet")
            return nil
        }
        guard await mayPlace(identifier, in: environment) else { return nil }
        // An app that quit while this waited has nothing to place.
        guard environment.isListed(identifier) else {
            diagLog.info("\(identifier) stays an assignment: it isn't on the menu bar any more")
            return nil
        }
        // The user said where the icon goes while this waited (MB-SEC-042's answer): that wins.
        guard stillAssigned(placement, in: environment) else { return nil }
        let started = ContinuousClock.now
        let token = beginPending()
        defer { token.end() }
        let committed = Self.commit(identifier, in: placement.section, environment: environment)
        if committed == nil {
            // In Visible a marker the user set beside an item the record doesn't list still places it: one move on the bar,
            // whose order the mirror then takes into the record (#152 round 2, item 6).
            guard placement.section == .visible, environment.markerBeside(placement.section) != nil else {
                diagLog.info("\(identifier) stays an assignment: no New Items marker the user set in \(placement.section) to place it at")
                return nil
            }
            diagLog.info("\(identifier): the New Items marker's anchor isn't in the record; moving it beside the anchor on the bar")
            SwapController.noteMovedByUser([canonical])
        }
        let outcome: Outcome
        if let reason = environment.blocker() {
            diagLog.info("\(identifier) not written at the New Items marker: \(reason)")
            outcome = .notConfirmed
        } else if !stillAssigned(placement, in: environment) {
            outcome = .notConfirmed
        } else if environment.userOrdered(started) {
            diagLog.info("\(identifier) not written at the New Items marker: the user ordered the bar since")
            outcome = .notConfirmed
        } else {
            let landing = await ArrivalPending.$token.withValue(token) {
                await write(canonical, in: placement.section, since: started, environment: environment)
            }
            outcome = Self.outcome(of: landing, for: canonical)
            report(outcome, for: identifier, posted: landing.posted, environment: environment)
        }
        // A concealed section's record lists what Layout shows: a place the bar didn't take comes out of it again.
        if outcome != .placed, outcome != .alreadyThere, placement.section != .visible, let committed { environment.uncommit(committed) }
        return outcome
    }

    /// Whether the icon is still assigned the placement's section: an answer to MB-SEC-042's prompt that moved it elsewhere
    /// while this waited stops it, before its commit and again before its write.
    private static func stillAssigned(_ placement: NewIconArrivals.Placement, in environment: Environment) -> Bool {
        guard let assigned = environment.assignedSection(placement.identifier), assigned != placement.section else { return true }
        diagLog.info("\(placement.identifier) not placed in \(placement.section): it is assigned to \(assigned) now")
        return false
    }

    /// Whether this placement goes on: nothing blocks it, and no layout apply or swap is running (it waits for them,
    /// bounded).
    private static func mayPlace(_ identifier: String, in environment: Environment) async -> Bool {
        var looks = 0
        while looks < layoutApplyLooks, environment.layoutApplying() || environment.swapBusy() {
            await environment.pause(layoutApplyPoll)
            looks += 1
        }
        if environment.layoutApplying() || environment.swapBusy() {
            diagLog.info("\(identifier) stays an assignment: a layout or a swap was still applying")
            return false
        }
        if let reason = environment.blocker() {
            diagLog.info("\(identifier) stays an assignment: \(reason)")
            return false
        }
        return true
    }

    /// The record, as the user's edit with the icon its only moved item. A landing in flight is told it is the user's
    /// (noteMovedByUser), never that the user edited the layout since it began, so it doesn't yield to a placement.
    static func commit(_ identifier: String, in section: MenuBarSectionName, environment: Environment) -> Commit? {
        let moved: Set<String> = [MenuBarItemTag.canonicalPersistentIdentifier(identifier)]
        let committed = ExplicitLayoutEdit.perform {
            EditScope.carrying(moved) {
                environment.commit(identifier, section) { environment.markerIndex(section, $0) }
            }
        }
        if committed != nil { SwapController.noteMovedByUser(moved) }
        return committed
    }

    /// The bar's write, the icon's key alone. In Visible, one move of the icon beside the marker's anchor (writeVisible); a
    /// concealed section's order is written once, since Standard never draws it.
    static func write(_ canonical: String, in section: MenuBarSectionName, since started: ContinuousClock.Instant, environment: Environment) async -> SwapLanding {
        if section == .visible {
            guard let beside = environment.markerBeside(section) else {
                diagLog.info("\(canonical) not written at the New Items marker: the marker the user set isn't in Visible any more")
                return SwapLanding(confirmed: false)
            }
            return await environment.writeVisible(canonical, beside, started)
        }
        let report = SwapLandingReport()
        return await MenuBarItemManager.landSwapOrder(arriving: [canonical], report: report) {
            await environment.writeConcealed(section)
        }
    }

    /// Placed only when the store wrote the icon's key and nothing refused it or yielded; a refusal, the writer's or a skip's,
    /// says why.
    nonisolated static func outcome(of landing: SwapLanding, for canonical: String) -> Outcome {
        if let reason = landing.refused[canonical] { return .refused(reason) }
        if landing.alreadyThere { return .alreadyThere }
        guard landing.confirmed, !landing.yielded, landing.placed.contains(canonical) else { return .notConfirmed }
        return .placed
    }

    /// Layout and the diag log say what happened; a refusal names the item and why, unless the store already told Layout.
    /// Nothing says "placed" for an icon the store didn't write.
    static func report(_ outcome: Outcome, for identifier: String, posted: Bool, environment: Environment) {
        switch outcome {
        case .placed:
            diagLog.info("\(identifier) is at the New Items marker")
        case .alreadyThere:
            diagLog.info("\(identifier) is at the New Items marker already")
        case .notConfirmed:
            diagLog.info("\(identifier): Rebrab didn't write it at the New Items marker, or the bar doesn't show it there")
        case let .refused(reason):
            diagLog.info("\(identifier) not placed at the New Items marker: \(reason)")
            guard !posted else { return }
            environment.post(refusal(itemName: environment.name(identifier), reason: reason).naming(items: [identifier]))
        }
    }

    /// "Couldn’t place “X” at the New Items marker. Rebrab left it where macOS put it, in its section: …". Something Rebrab
    /// did, not the user, so it is a note in Layout that VoiceOver announces at normal priority.
    nonisolated static func refusal(itemName: String, reason: String) -> LayoutBarFeedbackCenter.Refusal {
        var refusal = LayoutBarFeedbackCenter.Refusal(
            title: String(localized: "Couldn’t place “\(itemName)” at the New Items marker", comment: "Title when a new item couldn't be placed"),
            message: String(localized: "Rebrab left it where macOS put it, in its section: \(reason).", comment: "Why a new item wasn't placed")
        )
        refusal.announcesUrgently = false
        return refusal
    }

    static let diagLog = DiagLog(category: "ArrivalPlacement")
}

extension ArrivalPlacement {
    /// The New Items marker's index among a section's other items, when the user set it there (#152 round 1, item 2): the
    /// marker is in section, next to an anchor the user chose, and that anchor is among them. Nil for the default marker
    /// (which Reset Settings puts back), for a marker whose anchor is gone or not in the record, and wherever Layout's
    /// fallbacks (the profile's siblings, the section's default index) would have guessed.
    nonisolated static func userSetMarkerIndex(
        _ marker: NewItemsPlacement,
        markerSection: MenuBarSectionName?,
        newItemsSection: MenuBarSectionName,
        in section: MenuBarSectionName,
        among identifiers: [String]
    ) -> Int? {
        guard let beside = userSetMarkerAnchor(marker, markerSection: markerSection, newItemsSection: newItemsSection, in: section) else {
            return nil
        }
        let canonical = MenuBarItemTag.canonicalPersistentIdentifier(beside.anchor)
        guard let index = identifiers.firstIndex(of: beside.anchor)
            ?? identifiers.firstIndex(where: { MenuBarItemTag.canonicalPersistentIdentifier($0) == canonical })
        else { return nil }
        return beside.rightOfAnchor ? index + 1 : index
    }

    /// What a placement reads and writes: the live app's (live), or a test's.
    struct Environment {
        /// Why no placement may run now, or nil: Rebrab stood down, Manual, the move breaker open.
        var blocker: @MainActor () -> String?
        /// A profile apply, a restore or a reset is running (SwapEnvironment.layoutApplying).
        var layoutApplying: @MainActor () -> Bool
        /// A swap is landing or swapping back (SwapController.isBusy).
        var swapBusy: @MainActor () -> Bool = { false }
        /// Whether the item cache still lists the icon: its app hasn't quit.
        var isListed: @MainActor (String) -> Bool = { _ in true }
        /// Whether the icon has a key in the order table (NewIconSectionFollower.tableKey, off the main actor).
        var hasKey: @MainActor (String) async -> Bool = { _ in true }
        /// The section the record assigns the icon now; nil when unknown.
        var assignedSection: @MainActor (String) -> MenuBarSectionName? = { _ in nil }
        /// The marker's index among a section's other items, when the user set it there (userSetMarkerIndex).
        var markerIndex: @MainActor (MenuBarSectionName, [String]) -> Int?
        /// The marker's anchor and side, when the user set it in a section (userSetMarkerAnchor).
        var markerBeside: @MainActor (MenuBarSectionName) -> Beside?
        /// Commits the icon at the index among the section's other items, and returns what it committed
        /// (RebrabSectionController.commitArrival).
        var commit: @MainActor (_ identifier: String, _ section: MenuBarSectionName, _ index: ([String]) -> Int?) -> Commit?
        /// Takes a place the bar didn't take back out of the record (RebrabSectionController.uncommitArrival).
        var uncommit: @MainActor (Commit) -> Void
        /// Whether the user ordered the bar since then: a ⌘-drag, or a Layout edit (MenuBarItemManager.userOrderedVisible).
        var userOrdered: @MainActor (ContinuousClock.Instant) -> Bool
        /// Visible's one move of the icon beside the anchor, the user's order since the instant winning (writeVisible).
        var writeVisible: @MainActor (_ canonical: String, _ beside: Beside, _ started: ContinuousClock.Instant) async -> SwapLanding
        /// A concealed section's write, run under the landing's scope; whether it wrote (writeConcealedOrderNow).
        var writeConcealed: @MainActor (MenuBarSectionName) async -> Bool
        /// The name Layout shows for an item.
        var name: @MainActor (String) -> String
        /// Tells Layout (MechanismPositionStore.refusalCenter).
        var post: @MainActor (LayoutBarFeedbackCenter.Refusal) -> Void
        var pause: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    }
}

/// The running placement's pending count, for the Visible move to end once it returns; and the count placements are pending
/// in: production's one, which every placement task inherits, or a test's own (`$pendingCount.withValue(.init())`).
nonisolated enum ArrivalPending {
    @TaskLocal static var token: ArrivalPlacement.PendingToken?
    @TaskLocal static var pendingCount = ArrivalPlacement.PendingCount()
}

extension ArrivalPlacement {
    /// The order a concealed section's record goes back to when the bar didn't take a placement: the icon moved back after
    /// the item it followed before, wherever the rest of the order has moved since. Only while the icon is where the
    /// placement put it, after the same item as then; nil otherwise, or when nothing changed (#152 round 2, item 8).
    nonisolated static func takingBack(_ placed: Commit, from current: [String]) -> [String]? {
        let icon = placed.identifier
        guard placed.before != placed.after, let index = current.firstIndex(of: icon), let placedAt = placed.after.firstIndex(of: icon)
        else { return nil }
        let leftNow = index > 0 ? current[index - 1] : nil, leftThen = placedAt > 0 ? placed.after[placedAt - 1] : nil
        guard leftNow == leftThen else { return nil }
        var order = current
        order.remove(at: index)
        guard let was = placed.before.firstIndex(of: icon) else { return nil }
        let leftBefore = was > 0 ? placed.before[was - 1] : nil
        let at = leftBefore.flatMap { order.firstIndex(of: $0).map { $0 + 1 } } ?? (leftBefore == nil ? 0 : min(was, order.count))
        order.insert(icon, at: at)
        return order == current ? nil : order
    }
}
