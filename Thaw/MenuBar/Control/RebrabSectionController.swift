//
//  RebrabSectionController.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Combine
import CoreGraphics
import Foundation
import MenuBarModel

/// Rebrab's section controller (ADR 0014, M1): which section each item is in,
/// each section's order, what is revealed, and the hiding that follows.
///
/// Membership and order are a SectionLayoutRecord, saved on every change.
/// Hiding is per app: every change of the record, of what is revealed or of
/// what is being presented works out a HidingPlan and hands it to the hiding
/// backend, one application at a time. Moving items on the bar stays with the
/// item manager, which writes through the position store.
@MainActor
final class RebrabSectionController: MenuBarSectionControlling, MenuBarObservedOrderAdopting {
    /// Held strongly: the app's adapter holds AppState weakly, so there is no cycle.
    var context: (any SectionControlContext)?
    let hider: any SectionHiding
    let defaults: UserDefaults
    let diagLog = DiagLog(category: "RebrabSectionController")
    /// Takes each change of assignment in place of the log, for a test to count them (RebrabSectionController+AssignmentLog).
    var assignmentChangeSink: ((AssignmentChange) -> Void)?

    private(set) var record: SectionLayoutRecord
    /// The saved record when it can't be read (#474): nothing is saved over it until it's set aside. Meanwhile `record` is
    /// made from the saved order. Only RebrabSectionController+RecordHold changes it after `init`.
    var recordHold: RecordHold?
    var retained: [String: MenuBarItem]
    let revealedSubject = CurrentValueSubject<MenuBarSectionName?, Never>(nil)
    let layoutSubject = PassthroughSubject<Void, Never>()

    /// Items shown for a Present (search, the Rebrab Bar, a hotkey), by identifier.
    var presenting: Set<String> = []
    /// Avoid reading the journal when an ordinary reveal ends.
    var mayHaveTemporaryPosition = false
    /// Live temporary-reveal owners per canonical key so overlapping opens neither overwrite
    /// older grants nor cancel another owner's presentation.
    var activeTemporaryReveals: [String: [ActiveTemporaryReveal]] = [:]
    var nextPresentationToken: UInt64 = 0
    var isEndingSession = false
    var automaticOverflow = AutomaticOverflow()
    var bridgingClock = false
    /// A reveal's room: who made it, on which display, a drag's hold-off, the release retries (+RevealRoom).
    let roomState = RevealRoomState()
    /// When the Clock bridge's lease was taken. While a reveal lock is configured, the bar shows for a fixed time from
    /// here, however long the lease runs (MB-SEC-056).
    var clockBridgeAcquired: ContinuousClock.Instant?
    /// The Clock bridge's time: the continuous clock, unless a test drives it.
    var clockBridgeTime = ClockBridgeTime()
    private var lastAvailability: Bool

    /// The plan last handed to the hiding backend.
    private(set) var appliedPlan = HidingPlan()
    private var isApplying = false
    private(set) var applyAgain = false
    private var applyWaiters: [CheckedContinuation<Void, Never>] = []
    var applyTickets = ApplyTickets()

    /// Rebrab's own bundle identifiers, never hidden.
    let ownBundleIDs: Set<String>

    /// The 30-day prune's state (RebrabSectionController+Prune).
    var prune = RetainedSnapshotPrune.State()

    /// What a concealed relaunch's ownerless snapshot reads (RebrabSectionController+Ownerless).
    var ownerlessInputs = OwnerlessInputs()

    /// What macOS's overflow answer keeps between looks (RebrabSectionController+Overflow), this controller's own.
    var overflowObservations = OverflowObservations()

    /// #296's stand-in merge between passes (RebrabSectionController+StandInMerge).
    var standInMerge = StandInMergeState()
    /// #309's untitled keys no item wears, between passes (RebrabSectionController+UntitledKeyDrift).
    var untitledDrift = UntitledKeyDriftState()

    init(
        context: (any SectionControlContext)?,
        hider: any SectionHiding,
        defaults: UserDefaults = .standard,
        ownBundleIDs: Set<String> = ThawMenuBarIdentity.ownedBundleIdentifiers,
        setAsideFolder: URL? = nil
    ) {
        self.context = context
        self.hider = hider
        self.defaults = defaults
        self.ownBundleIDs = ownBundleIDs
        let stored = SectionLayoutRecord.loadState(from: defaults)
        // Held, the saved order comes from these defaults as stored: the app builds this before the item manager loads
        // its copy, so the context's is still empty here (#474).
        let savedOrder = stored.isHeld ? SavedSectionOrderDefaults.read(from: defaults) : context?.savedSectionOrder ?? [:]
        record = stored.record ?? SectionLayoutRecord(savedOrder: savedOrder)
        recordHold = stored.isHeld ? RecordHold(state: stored, savedOrderAtLaunch: savedOrder) : nil
        retained = [:]
        lastAvailability = hider.unavailableReason == nil
        loadRetainedStore(setAsideIn: setAsideFolder ?? SetAsideCopy.directory())
        if recordHold != nil { holdRetainedStore() }
    }

    /// Applies the saved layout's hiding once the app is ready. Saves the record, with its version, unless it's held.
    func start() {
        if recordHold == nil { record.save(to: defaults) }
        scheduleApply()
    }

    // MARK: State

    var sectionAssignment: [String: MenuBarSectionName] {
        record.assignment
    }

    var sectionItemOrder: [MenuBarSectionName: [String]] {
        record.order
    }

    var isOperational: Bool {
        true
    }

    var revealedSection: MenuBarSectionName? {
        revealedSubject.value
    }

    var isHidingAvailable: Bool {
        hider.unavailableReason == nil
    }

    /// Why hiding is unavailable, for Settings.
    var hidingUnavailableReason: String? {
        hider.unavailableReason
    }

    var isRestrictionApplied: Bool {
        isHidingAvailable && !appliedPlan.isEmpty
    }

    func section(for item: MenuBarItem) -> MenuBarSectionName {
        if item.isControlItem { return controlItemSection(item) }
        return section(for: item.uniqueIdentifier)
    }

    /// An item never assigned shows where its app is: hiding is per app, so
    /// an unassigned item of a hidden app is hidden with its siblings.
    func section(for identifier: String) -> MenuBarSectionName {
        AppleMenuItems.section(for: identifier, in: record.assignment) ?? record.assignedSection(of: identifier) ?? hiddenAppSection(of: identifier) ?? .visible
    }

    func authoredSection(for identifier: String) -> MenuBarSectionName {
        record.assignedSection(of: identifier) ?? .visible
    }

    private func controlItemSection(_ item: MenuBarItem) -> MenuBarSectionName {
        if item.tag.matchesHiddenControlItem { return .hidden }
        if item.tag.matchesSectionBoundaryControlItem { return .alwaysHidden }
        return .visible
    }

    /// Visible reads hidden while Hidden is concealed: the Rebrab icon belongs to Visible,
    /// and show(.visible) reveals Hidden, so a click on the icon toggles that reveal.
    func isSectionHidden(_ section: MenuBarSectionName) -> Bool {
        HidingPlan.concealedSections(revealed: revealedSection).contains(section == .visible ? .hidden : section)
    }

    var effectivelyConcealedIdentifiers: Set<String> {
        guard isHidingAvailable else { return [] }
        let unassignedOfHiddenApps = (context?.liveItems ?? []).map(\.canonicalIdentifier).filter {
            record.assignedSection(of: $0) == nil && hiddenAppSection(of: $0) != nil
        }
        return appliedPlan.concealedIdentifiers.union(unassignedOfHiddenApps).union(withdrawnAppleIdentifiers)
    }

    var assignedSnapshotTags: Set<MenuBarItemTag> {
        Set(record.assignment.keys.compactMap { retained[$0]?.tag })
    }

    /// The retained snapshot as it's published: its ownerless copy (RebrabSectionController+Ownerless) when it has one.
    func snapshot(for identifier: String) -> MenuBarItem? {
        retained[SectionLayoutRecord.key(identifier)].map(published)
    }

    // MARK: Observation

    var revealedSectionChanges: AnyPublisher<MenuBarSectionName?, Never> {
        revealedSubject.removeDuplicates().eraseToAnyPublisher()
    }

    var layoutChanges: AnyPublisher<Void, Never> {
        layoutSubject.eraseToAnyPublisher()
    }

    var listingChanges: AnyPublisher<Void, Never> {
        listing.changes.eraseToAnyPublisher()
    }

    // MARK: Editing the layout

    fileprivate var revisions = SectionRevisionState()

    /// `explicit` marks an edit the user made in Layout (or a profile or reset), and counts only inside `ExplicitLayoutEdit`: the
    /// stand-ins, the takeover and the new-icon follower reach the same entry points and are not the user's edit. An explicit edit
    /// starts from the order Layout lists (adoptListed), and if it changes the Visible order, Layout lists that order until the bar
    /// follows (isAuthoredOrderPending).
    @discardableResult
    func commit(
        reapply: Bool,
        explicit: Bool = false,
        spacerOrigin: SpacerAssignmentResolver.Origin? = nil,
        file: StaticString = #fileID,
        _ edit: (inout SectionLayoutRecord) -> Bool
    ) -> SpacerAssignmentResolver.Result {
        // Nothing changes or is saved over a record this build couldn't read (#474); entry points refuse before this.
        guard recordHold == nil else { return refuseHeldCommit() }
        let explicit = explicit && ExplicitLayoutEdit.isActive
        let previousRecord = record
        var next = record
        if explicit { adoptListed(into: &next) }
        let visibleBefore = next.members(of: .visible)
        let didEdit = edit(&next)
        let resolved = resolveSpacers(next, origin: explicit ? spacerOrigin : nil)
        if explicit {
            SpacerOrderProtection.current?.noteCommit(resolved, changed: resolved.changesArrangement(from: record))
        }
        guard resolved.record != record || (didEdit && resolved.corrected.isEmpty) else { return resolved }
        invalidateReplayPlan()
        record = resolved.record
        noteAssignmentChanges(from: previousRecord, explicit: explicit, file: file)
        revisions.noteCommit(from: previousRecord, to: record)
        if explicit, record.members(of: .visible) != visibleBefore { noteVisibleEdit() }
        record.save(to: defaults)
        context?.orderDidCommit()
        layoutSubject.send()
        if reapply { scheduleApply() }
        return resolved
    }

    /// What Layout lists by (RebrabSectionController+Listing).
    var listing = LayoutListingState()

    func resetAssignment(to assignment: [String: MenuBarSectionName]) {
        endRoom(because: "the layout is reset")
        commit(reapply: true, explicit: true, spacerOrigin: .layout) { record in
            let before = record
            record.reset(to: assignment)
            return record != before
        }
    }

    @discardableResult
    func adoptObservedOrder(_ observed: [MenuBarSectionName: [String]]) -> Bool {
        var changed = false
        commit(reapply: false) { record in
            changed = record.adoptObserved(observed)
            return changed
        }
        return changed
    }

    // MARK: Applying

    /// Asks for an application; calls made while one runs coalesce into one more. The application, and
    /// the hidingDidChange repairs it starts, are automatic even when an explicit edit asked for them.
    func scheduleApply() {
        invalidateReplayPlan()
        noteApplyRequested()
        applyTickets.request(stopGeneration: hider.hidingStopGeneration)
        applyAgain = true
        guard !isApplying else { return }
        isApplying = true
        ExplicitLayoutEdit.automaticTask { [weak self] in
            await self?.runApplications()
        }
    }

    /// Applies now and returns once the bar reflects the current state.
    func applyNow() async {
        scheduleApply()
        await withCheckedContinuation { continuation in
            if isApplying {
                applyWaiters.append(continuation)
            } else {
                continuation.resume()
            }
        }
    }

    private func runApplications() async {
        let appliedBefore = appliedPlan
        while applyAgain {
            applyAgain = false
            await prepareReplayForApply()
            if let liveItems = context?.liveItems { retainAndDate(liveItems) }
            let covered = applyTickets.requested
            let plan = currentPlan()
            guard applyTickets.stopGeneration == hider.hidingStopGeneration, isHidingAvailable else {
                finishUnavailableApply()
                applyTickets.finish(through: covered)
                break
            }
            if plan.hiddenApps != appliedPlan.hiddenApps {
                diagLog.info(Self.planLogSummary(revealed: revealedSection, plan: plan))
            }
            // What is reported concealed is what the backend hid, not what was asked for.
            switch await hider.apply(plan, presenting: plan.isClockRelease ? [] : presentingBundleIDs) {
            case let .applied(inForce): activationInstalled(inForce)
            case .failed: releaseRoomOutliving(plan)
            case .superseded:
                applyAgain = true
                continue
            }
            applyTickets.finish(through: covered)
        }
        isApplying = false
        let waiters = applyWaiters
        applyWaiters = []
        waiters.forEach { $0.resume() }
        if runReportsChange(appliedBefore: appliedBefore) { context?.hidingDidChange() }
    }

    @discardableResult
    func refreshHidingAvailability() -> Bool {
        let available = isHidingAvailable
        defer { lastAvailability = available }
        guard available != lastAvailability else { return false }
        // A stand-down ends room; a resume never makes it again from the reveal it kept (#132 round 1, item 6).
        if !available { endRoom(because: "hiding stood down") }
        overflowAvailabilityChanged()
        scheduleApply()
        return true
    }
}

// Outside the class body, which is at its length limit.
extension RebrabSectionController {
    /// For the room's release and activation (RebrabSectionController+RevealRoom): the plan in force, and another run.
    func recordApplied(_ plan: HidingPlan) {
        appliedPlan = plan
    }

    func requestApplyAgain() {
        applyAgain = true
    }

    /// Count-and-state summary for unified logs; never names concealed app bundle IDs.
    nonisolated static func planLogSummary(revealed: MenuBarSectionName?, plan: HidingPlan) -> String {
        "plan: \(revealed?.rawValue ?? "nothing") revealed; hiding \(plan.hiddenApps.count) app(s), showing \(plan.shownApps.count) app(s), concealing \(plan.concealedIdentifiers.count) item(s)"
    }
}

/// Monotonic layout revisions, one per section, bumped by each commit that changes the section's members or their order.
struct SectionRevisionState {
    private var bySection: [MenuBarSectionName: UInt64] = [:]

    func revision(for section: MenuBarSectionName) -> UInt64 {
        bySection[section] ?? 0
    }

    mutating func noteCommit(from previous: SectionLayoutRecord, to next: SectionLayoutRecord) {
        for section in MenuBarSectionName.allCases where next.members(of: section) != previous.members(of: section) {
            bySection[section, default: 0] &+= 1
        }
    }
}

extension RebrabSectionController {
    /// Whether expected is the hiding plan applied now, with no apply running or queued (a profile's hiding check, PRF-019).
    func hidingPlanIsInForce(_ expected: HidingPlan) -> Bool {
        !isApplying && !applyAgain && isHidingAvailable && appliedPlan == expected
    }

    func sectionEditRevision(for section: MenuBarSectionName) -> UInt64 {
        revisions.revision(for: section)
    }
}
