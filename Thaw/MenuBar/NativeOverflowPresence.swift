//
//  NativeOverflowPresence.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import CoreGraphics
import MenuBarControlCore
import MenuBarModel
import Observation

/// The displays where macOS's own overflow arrow is showing, and the Visible items it has folded behind it there,
/// copied from the section engine, which doesn't publish them (M2 S3). Refreshed when the item cache is published,
/// whenever the engine's report changes, as the Rebrab Bar opens, and on every accepted scan that finds the cache
/// unchanged: that one asks the engine's answers alone, with no listing (MenuBarItemManager.refreshOverflowAnswer), since a
/// purge (purgeItems or purgeDepartedOwners) changes the cache without publishing it (#293). Layout's out-of-room warning names and moves a
/// display's fresh, keyed matches, and the Rebrab Bar lists the folded set of its own display under Hidden, so the items
/// can be reached while macOS's » holds them.
///
/// The folded set is resolved item by item (NativeOverflowSignals.foldedListing) in a task, from one bar read and one
/// table read made off the main actor; the main actor never reads the bar or the table for it. Each display's listing is
/// one of (Listing):
/// - current: the last read covered the display; its matches, and how many folded entries it couldn't name;
/// - unavailable: the last listing couldn't read, or the read didn't cover the display. The last known matches are kept
///   for display only, marked stale, and age out after `staleLimit` failed listings.
///
/// No listing yet, while one is in flight, is pending (the Rebrab Bar shows its loading row). A stand-down, a display
/// change and a MenuBarAgent restart drop every listing and any listing in flight; a re-list queued meanwhile still runs.
@MainActor
@Observable
final class NativeOverflowPresence {
    /// A display's listing.
    enum Listing: Equatable {
        /// The last read covered the display: its matches by canonical identifier, and how many of its folded entries
        /// couldn't be named.
        case current(matches: [String: FoldedMatch], unnamed: Int)
        /// The last listing couldn't read, or the read didn't cover the display: the last known matches, kept for display
        /// only, how many listings have failed since, and how many folded entries the last current listing couldn't name.
        case unavailable(stale: [String: FoldedMatch], failures: Int, unnamed: Int)

        /// How many folded entries the last current listing couldn't name, kept while it's unavailable.
        var unnamed: Int {
            switch self {
            case let .current(_, unnamed), let .unavailable(_, _, unnamed): unnamed
            }
        }
    }

    /// What one display's last listing showed of it (NS-SURF-019 plan §1), so a reader's evidence that the display has
    /// nothing folded is that display's own, never another display's or another listing's.
    struct ReadEvidence: Equatable {
        /// The revision the listing started at.
        var startedAt: Int
        /// The listing couldn't read the bar or the table.
        var failed: Bool
        /// The read covered the display.
        var covered: Bool
        /// The display's matches as the listing ended: its current ones, or the kept ones until they age out.
        var matches: [String: FoldedMatch]
        /// How many folded entries the display's last current listing couldn't name.
        var unnamed: Int
    }

    /// Failed listings after which a kept set no longer shows.
    static let staleLimit = 3

    private(set) var displayIDs: Set<CGDirectDisplayID> = []
    private(set) var listings: [CGDirectDisplayID: Listing] = [:]
    /// Whether a listing is running now.
    private(set) var isListing = false
    /// The engine's three-valued answer for each connected display, written when it changes (NS-SURF-019 plan §1).
    private(set) var answers: [CGDirectDisplayID: NativeOverflow.State] = [:]
    /// Bumped on every refresh of the answers, as a reader asks for its own read (listNow) and as every listing ends,
    /// so a reader can tell evidence from before and after a point. A monotonic stamp for evidence, not a change signal:
    /// it bumps on every refresh, which may be once a scan. Never read it in a view body to force a redraw.
    private(set) var revision = 0
    /// When the last invalidation of the answers began (a display change, an engine reset); the engine takes no evidence from
    /// before it (`RebrabSectionController.discardOverflowEvidence`). Nil until one: the settings process never has one.
    @ObservationIgnored private(set) var evidenceFloor: ContinuousClock.Instant?
    /// The engine that answered last, told of each invalidation at once (`noteInvalidation`).
    @ObservationIgnored private weak var engine: RebrabSectionController?
    /// Each display's evidence from the last listing made for it: written as a listing ends, for every display it was
    /// made for (the active ones and those a reader asked to cover); dropped with the listings.
    private(set) var readEvidence: [CGDirectDisplayID: ReadEvidence] = [:]

    private static let diagLog = DiagLog(category: "NativeOverflowPresence")
    /// Bumped whenever what a listing in flight was made for stops holding.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var connected: Set<CGDirectDisplayID>?
    @ObservationIgnored private var agentPID: Int32?
    @ObservationIgnored private var listing: Task<Void, Never>?
    @ObservationIgnored private var listingToken: UUID?
    /// The items a refresh asked for while a listing ran: listed once more when it ends.
    @ObservationIgnored private var listAgain: (items: [MenuBarItem], store: MechanismPositionStore)?
    @ObservationIgnored private var screenObserver: (any NSObjectProtocol)?
    /// Displays every listing covers whatever the answer, for a reader that asked for its own read (listNow), until it
    /// stops covering them (stopCovering).
    @ObservationIgnored private var alsoCovering: Set<CGDirectDisplayID> = []

    init() {
        // A display change drops every listing at once: what was folded where no longer holds.
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                BarObservation.shared.invalidate()
                self?.didChangeScreens(displays: Set(NSScreen.screens.map(\.displayID)))
            }
        }
    }

    /// Refreshes from the app: every connected display and the engine's answer at once; the folded sets once a
    /// listing has read the bar and the table.
    func refresh(from appState: AppState) {
        refresh(displays: Set(NSScreen.screens.map(\.displayID)), from: appState.menuBarManager.sectionController)
        guard let store = NativeOverflowSignals.liveStore() else { return }
        list(appState.itemManager.managedItems(for: .visible).filter { !$0.isControlItem }, store: store)
    }

    /// Lists items' folded sets for the displays where the overflow shows, in a task; one at a time, the last request
    /// running once more after it. Returns the task it started, if it started one.
    @discardableResult
    func list(_ items: [MenuBarItem], store: MechanismPositionStore) -> Task<Void, Never>? {
        guard !displayIDs.isEmpty || !alsoCovering.isEmpty else { return nil }
        guard listing == nil else {
            listAgain = (items, store)
            return nil
        }
        let request = generation
        let startedAt = revision
        let token = UUID()
        listingToken = token
        isListing = true
        let task = Task { [weak self] in
            let inputs = await NativeOverflowSignals.listingInputs(store)
            // A listing an invalidation dropped publishes nothing and leaves the next one alone.
            guard let self, listingToken == token else { return }
            listing = nil
            listingToken = nil
            isListing = false
            if request != generation || Task.isCancelled {
                Self.diagLog.debug("listing: dropped (invalidated)")
            } else if let (snapshot, table) = inputs {
                publish(items, snapshot: snapshot, table: table, store: store)
                endListing(startedAt: startedAt, failed: false) { NativeOverflow.state(of: snapshot, on: CGDisplayBounds($0)) != nil }
            } else {
                // Unknown, not empty: each display's last set is kept, stale, until it ages out.
                Self.diagLog.debug("listing: no bar read or table; unavailable")
                noteFailure(on: displayIDs.union(alsoCovering))
                endListing(startedAt: startedAt, failed: true) { _ in false }
            }
            runQueuedListing()
        }
        listing = task
        return task
    }

    /// Asks every listing from now on to cover displayID too, whatever the answer is (listNow), until stopCovering.
    func coverAlso(_ displayID: CGDirectDisplayID) {
        alsoCovering.insert(displayID)
    }

    /// A reader's own request starts here: the revision is bumped, so evidence from before the request never counts,
    /// and returned.
    func revisionForRequest() -> Int {
        revision += 1
        return revision
    }

    /// Stops covering displayID beyond its answer: a listing is made for it again only while macOS's overflow shows there.
    func stopCovering(_ displayID: CGDirectDisplayID) {
        alsoCovering.remove(displayID)
    }

    /// Records each display's evidence as a listing ends, for every display it was made for. A display it published
    /// nothing for keeps its kept matches and unnamed count (noteFailure), and its evidence says so.
    private func endListing(startedAt: Int, failed: Bool, covered: (CGDirectDisplayID) -> Bool) {
        var next = readEvidence
        for display in displayIDs.union(alsoCovering) {
            next[display] = ReadEvidence(
                startedAt: startedAt,
                failed: failed,
                covered: !failed && covered(display),
                matches: matches(on: display),
                unnamed: listings[display]?.unnamed ?? 0
            )
        }
        if next != readEvidence { readEvidence = next }
        revision += 1
    }

    private func runQueuedListing() {
        guard let again = listAgain else { return }
        listAgain = nil
        list(again.items, store: again.store)
    }

    /// Takes the folded sets from one read. The read is of one bar: the display it covers gets a current listing, and
    /// every other display where the overflow shows loses its current evidence. A read by another MenuBarAgent than the
    /// last one drops everything first.
    private func publish(_ items: [MenuBarItem], snapshot: MenuBarSnapshot, table: PositionTable, store: MechanismPositionStore) {
        if let agentPID, agentPID != snapshot.agentPID { dropListings() }
        agentPID = snapshot.agentPID
        var keyed: Set<String> = []
        let resolved = ItemResolver.resolve(snapshot, table: table)
        let foldedItems = NativeOverflowSignals.foldedListing(items, snapshot: snapshot, table: table, resolved: resolved) {
            let key = store.resolve($0, in: table, peers: items, forWriting: false, snapshot: snapshot, bar: resolved)
                ?? StandInTableIdentity.listingKey(for: $0, among: items, in: snapshot, table: table)
            if key != nil { keyed.insert($0.canonicalIdentifier) }
            return key
        }
        let doubted = foldedItems.filter { $0.match == .processOnly && keyed.contains($0.item.canonicalIdentifier) }.count
        let foldedEntries = snapshot.items.filter { ItemResolver.isInOverflow($0, of: snapshot) }.count
        let unnamed = max(0, foldedEntries - foldedItems.count)
        Self.diagLog.debug("listing: \(items.count) Visible item(s), \(keyed.count) keyed, \(foldedItems.count) listed of \(foldedEntries) folded entries (\(unnamed) unlisted: no unique identity, or not Rebrab's to list; \(doubted) keyed but in doubt, listed by process); table \(table.raw.count) key(s)")
        let matches = Dictionary(foldedItems.map { ($0.item.canonicalIdentifier, $0.match) }) { first, _ in first }
        var next = listings
        var uncovered: Set<CGDirectDisplayID> = []
        // A display a reader asked to cover (listNow) is listed whatever its answer, so a cached "nothing folded"
        // answer can't hide what the read found.
        for display in displayIDs.union(alsoCovering) {
            if NativeOverflow.state(of: snapshot, on: CGDisplayBounds(display)) != nil {
                next[display] = .current(matches: matches, unnamed: unnamed)
            } else {
                uncovered.insert(display)
            }
        }
        if next != listings { listings = next }
        noteFailure(on: uncovered)
    }

    /// A listing that couldn't speak for displays: a current listing becomes unavailable, its matches kept for display
    /// only; an unavailable one counts one more failure.
    private func noteFailure(on displays: Set<CGDirectDisplayID>) {
        var next = listings
        for display in displays {
            switch next[display] {
            case let .current(matches, unnamed)?: next[display] = .unavailable(stale: matches, failures: 1, unnamed: unnamed)
            case let .unavailable(stale, failures, unnamed)?:
                next[display] = .unavailable(stale: stale, failures: failures + 1, unnamed: unnamed)
            case nil: break
            }
        }
        if next != listings { listings = next }
    }

    /// Drops every listing and its evidence, and makes any listing in flight publish nothing.
    private func dropListings() {
        generation += 1
        if !listings.isEmpty { listings = [:] }
        if !readEvidence.isEmpty { readEvidence = [:] }
    }

    /// One invalidation (a display change, an engine reset): its time, every answer unknown until fresh evidence answers, the
    /// engine told at once (its floor moves before it can look again), and the chevron sweeps of the earlier generation forgotten.
    func noteInvalidation(displays: Set<CGDirectDisplayID>, isSettingsProcess: Bool = SettingsProcessApp.isRequested) {
        // The settings process has no engine to answer: its preview keeps listing candidates.
        guard !isSettingsProcess else { return }
        let floor = ContinuousClock.now
        evidenceFloor = floor
        markAnswersUnknown(displays: displays)
        engine?.discardOverflowEvidence(before: floor)
        MenuBarItemAXProvider.invalidateChevronSweeps()
    }

    /// Tells the engine the last invalidation's time, so it takes no older evidence, and remembers it for the next one.
    func discardStaleEvidence(of controller: any MenuBarSectionControlling) {
        engine = controller as? RebrabSectionController
        if let floor = evidenceFloor { engine?.discardOverflowEvidence(before: floor) }
    }

    /// Every stored answer, and every connected display's (a newly connected one has none yet), reads "can't tell" until a fresh
    /// read or probe answers.
    private func markAnswersUnknown(displays: Set<CGDirectDisplayID>) {
        let next = Dictionary(uniqueKeysWithValues: Set(answers.keys).union(displays).map { ($0, NativeOverflow.State.unknown) })
        if next != answers { answers = next }
        revision += 1
    }

    /// Drops every listing, its evidence and any listing in flight (a stand-down, a display change, a MenuBarAgent
    /// restart): a reader's "nothing folded" then needs a read made after it. A re-list queued meanwhile still runs, for
    /// what holds now.
    func invalidate() {
        dropListings()
        listing?.cancel()
        listing = nil
        listingToken = nil
        if isListing { isListing = false }
        runQueuedListing()
    }

    /// Rereads the engine's answer for every connected display. A change of connected displays drops everything; a
    /// display whose overflow went lists nothing folded.
    func refresh(displays: Set<CGDirectDisplayID>, isActive: (CGDirectDisplayID) -> Bool) {
        refresh(displays: displays) { isActive($0) ? .active(controls: []) : .inactive }
    }

    /// Rereads the engine's three-valued answer for every connected display; the displays where the overflow shows are
    /// its active ones.
    func refresh(displays: Set<CGDirectDisplayID>, state: (CGDirectDisplayID) -> NativeOverflow.State) {
        let floorAtStart = evidenceFloor
        if let connected, connected != displays { invalidate() }
        connected = displays
        let next = Dictionary(uniqueKeysWithValues: displays.map { ($0, state($0)) })
        // An invalidation raised while the engine answered (a new MenuBarAgent, a changed display set) outdates the whole batch,
        // every display's: the queued refresh collects it again from evidence taken after the reset.
        guard evidenceFloor == floorAtStart else { return }
        if next != answers { answers = next }
        revision += 1
        let active = displays.filter { next[$0]?.isActive == true }
        // Observation notifies on every write, so an equal set is not written back. A display a reader covers keeps the
        // listing in flight, its listing and its evidence, whatever its answer: its reader asked for them.
        if active != displayIDs {
            if !displayIDs.subtracting(active).subtracting(alsoCovering).isEmpty { generation += 1 }
            displayIDs = active
        }
        let listed = active.union(alsoCovering)
        let kept = listings.filter { listed.contains($0.key) }
        if kept != listings { listings = kept }
        let keptEvidence = readEvidence.filter { listed.contains($0.key) }
        if keptEvidence != readEvidence { readEvidence = keptEvidence }
    }

    /// Copies the section engine's answer for every connected display.
    func refresh(displays: Set<CGDirectDisplayID>, from controller: any MenuBarSectionControlling) {
        discardStaleEvidence(of: controller)
        refresh(displays: displays) { NativeOverflowPresence.answer(of: controller, on: $0) }
    }

    #if DEBUG
        /// Tests set a display's current listing directly; identifiers given alone are keyed by their own name.
        func setFoldedForTesting(_ identifiers: Set<String>, on displayID: CGDirectDisplayID, match: FoldedMatch? = nil, unnamed: Int = 0) {
            let matches = Dictionary(identifiers.map { ($0, match ?? .key(ItemKey("status:\($0)"))) }) { first, _ in first }
            listings[displayID] = .current(matches: matches, unnamed: unnamed)
        }

        /// Tests put a listing in flight (or end it), so a display with no listing yet reads as pending.
        func setIsListingForTesting(_ value: Bool) {
            isListing = value
        }

        /// Tests set a display's listing as it is, each match its own.
        func setListingForTesting(_ listing: Listing, on displayID: CGDirectDisplayID) {
            listings[displayID] = listing
        }
    #endif
}
