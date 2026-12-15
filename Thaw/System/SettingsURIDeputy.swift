//
//  SettingsURIDeputy.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Synchronization

/// What a deputy route does to other apps' menu bar items with Rebrab's Accessibility (#159, ADR 0017).
nonisolated enum SettingsURIDeputyAccess: String, Sendable {
    /// Presses an item: opens its menu, or does what a click on it does.
    case press
    /// Reads items' names and text.
    case read
}

/// The four routes that press or read other apps' menu bar items with Rebrab's Accessibility. The approvals list, which
/// any program running as the user can write, decides none of them: a sender that isn't built in is asked in a dialog
/// that names the access. For the two launcher routes a yes is kept until Rebrab quits or the Mac locks or sleeps; the
/// two diagnostics ask every time.
nonisolated enum SettingsURIDeputyRoute: Equatable, Sendable {
    case activateItem
    case listItems
    case proxyPress
    case dumpItems

    var access: SettingsURIDeputyAccess {
        switch self {
        case .activateItem, .proxyPress: .press
        case .listItems, .dumpItems: .read
        }
    }

    /// Whether a yes is kept (SettingsURIDeputyGrants) rather than asked for again next time.
    var keepsGrant: Bool {
        switch self {
        case .activateItem, .listItems: true
        case .proxyPress, .dumpItems: false
        }
    }
}

nonisolated extension SettingsURIRequest {
    /// The deputy route this request is, nil for every other route. Every route is named, so a new one has to choose.
    var deputyRoute: SettingsURIDeputyRoute? {
        switch route {
        case .launcher(.activateItem, _): .activateItem
        case .launcher(.listItems, _): .listItems
        case .proxyPress: .proxyPress
        case .dumpItems: .dumpItems
        case .launcher(.listProfiles, _), .launcher(.applyProfile, _), .launcher(.getAppearance, _), .launcher(.moveItem, _),
             .set, .toggle, .get, .authorize, .revealItem, .releaseItem, .revealSection, .releaseSection, .watchSpaces,
             .unwatchSpaces, .watchNowPlaying, .unwatchNowPlaying, .toggleThawBar, .searchPrefilled, .action, .malformed,
             .unrecognized:
            nil
        }
    }
}

/// Route-bound deputy admission captured synchronously at `SettingsURIHandler.admit(forDispatch:...)`
/// and carried across async handoffs to the live effect (`list-items`, `activate-item`, `proxy-press`).
/// Holds a reference to the exact `SettingsURIDeputyGrants` store that admitted the request.
nonisolated struct DeputyAdmission: Sendable {
    let admittedEpoch: Int
    private let readEpoch: @Sendable () -> Int

    @MainActor
    init(grants: SettingsURIDeputyGrants, epoch: Int) {
        self.admittedEpoch = epoch
        self.readEpoch = { grants.currentEpoch }
    }

    func isStillValid() -> Bool {
        readEpoch() == admittedEpoch
    }
}

/// The kept yeses for the two launcher deputy routes, held only in this process (#159, ADR 0017). The approvals list
/// lives in preferences any program running as the user can write, so a grant to press or read other apps' items is
/// kept where none can reach it. It is never written anywhere, so it ends when Rebrab quits; `RevealGate.relockAndHide`
/// clears it when the Mac locks, sleeps or switches user, and so does an approval edit Rebrab applies in Privacy, turning
/// "Let apps change settings" off, End Menu Bar Access Now, or a reset of all settings.
///
/// App Intents hold their own yes, apart from every sender's (SET-021, `IntentDeputy`): an intent can't learn its caller,
/// so one holder serves them all, keyed by access only. No sender reaches it, and it reaches no sender's. The same clear
/// ends it, so it lasts one launch: until Rebrab quits, the Mac locks or sleeps, or Rebrab applies an approval edit in Privacy,
/// turns "Let apps change settings" off, ends Menu Bar Access or resets all settings.
@MainActor
final class SettingsURIDeputyGrants {
    static let shared = SettingsURIDeputyGrants()
    static let withdrawnWhileAsking = "Menu Bar Access was withdrawn while asking"

    private var grants: Set<String> = []

    /// The intents' yeses, by access (SET-021).
    private var intentAccess: Set<SettingsURIDeputyAccess> = []

    /// Counts the clears, empty ones included. A dialog that was up across a clear gives nothing.
    private(set) var epoch = 0
    /// Thread-safe mirror of `epoch` so off-main press commit checks can verify deputy validity without hopping actors.
    private let epochLock = Mutex<Int>(0)

    nonisolated var currentEpoch: Int {
        epochLock.withLock { $0 }
    }

    /// Counts the times an intent's session check found the Mac locked or another user at it, whether or not a yes was
    /// held (`retireIntents`). An intents' dialog that is up across one gives nothing, even when another run saw the
    /// loss and the session is back by the time it closes: `IntentDeputy.ask` reads this before it asks and checks it
    /// while the dialog is up and after. Only the intents' dialogs read it; a clear of every holder moves `epoch`.
    private(set) var intentsLossCount = 0

    /// How many senders' grants are held.
    var count: Int {
        grants.count
    }

    /// How many of the intents' accesses are held.
    var intentsCount: Int {
        intentAccess.count
    }

    /// Whether this program, pinned as it is now, may use access.
    func allows(_ sender: SettingsURISender, _ access: SettingsURIDeputyAccess) -> Bool {
        grants.contains(Self.key(sender, access))
    }

    /// Whether any program whose identifier is bundleID's by admission's equality holds a grant: what a Remove of a row
    /// no longer listed still has to end (#416).
    func holdsAny(forFamily bundleID: String) -> Bool {
        grants.contains { key in
            key.split(separator: "\u{1F}", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) == bundleID
        }
    }

    func give(_ sender: SettingsURISender, _ access: SettingsURIDeputyAccess) {
        grants.insert(Self.key(sender, access))
    }

    /// Whether App Intents may use access in this launch.
    func allowsIntents(_ access: SettingsURIDeputyAccess) -> Bool {
        intentAccess.contains(access)
    }

    func giveIntents(_ access: SettingsURIDeputyAccess) {
        intentAccess.insert(access)
    }

    /// Ends the intents' yeses alone, when an intent's session check finds the Mac locked or another user at it
    /// (`IntentDeputy.stillEligible`), and counts the loss, so an intents' dialog that is up is withdrawn. The epoch
    /// stays: a sender's dialog that is up isn't the intents' to withdraw.
    func retireIntents(because _: String) {
        intentsLossCount += 1
        guard !intentAccess.isEmpty else { return }
        SettingsURIHandler.diagLog.info("Settings URI: ended \(intentAccess.count) grant(s) for intents: the session was locked or away")
        intentAccess.removeAll()
    }

    /// Ends every grant, the intents' included.
    func clear(because _: String) {
        epoch += 1
        let updated = epoch
        #if DEBUG
            epochLock.withLock { $0 = mirrorFaultForTesting ?? updated }
        #else
            epochLock.withLock { $0 = updated }
        #endif
        guard !grants.isEmpty || !intentAccess.isEmpty else { return }
        SettingsURIHandler.diagLog.info("Settings URI: ended \(grants.count) menu bar grant(s) and \(intentAccess.count) for intents")
        grants.removeAll()
        intentAccess.removeAll()
    }

    /// The epoch one clear moved to. A Privacy action checks it before its first write and again before it confirms
    /// (#415), so it never reports a clear that a later clear or grant has overtaken.
    struct ClearReceipt: Equatable {
        let epoch: Int
    }

    /// Ends every grant and returns the receipt for this clear.
    func clearWithReceipt(because reason: String) -> ClearReceipt {
        clear(because: reason)
        return ClearReceipt(epoch: epoch)
    }

    /// Whether receipt's clear still stands: no clear since, the mirror the press paths read agrees, and nothing is held.
    func holds(_ receipt: ClearReceipt) -> Bool {
        epoch == receipt.epoch && currentEpoch == receipt.epoch && grants.isEmpty && intentAccess.isEmpty
    }

    #if DEBUG
        /// Moves the off-main mirror alone, so a test can show that a Privacy action checks it.
        func setMirrorForTesting(_ value: Int) {
            epochLock.withLock { $0 = value }
        }

        /// While set, every clear leaves the mirror at this value instead of the new epoch: a torn mirror.
        var mirrorFaultForTesting: Int?
    #endif

    /// The identity with its pin (`SettingsURIApprovalGate.identityKey`) and the access: another program using the same
    /// identifier, or the same program asking for the other access, holds nothing.
    private static func key(_ sender: SettingsURISender, _ access: SettingsURIDeputyAccess) -> String {
        SettingsURIApprovalGate.identityKey(sender) + "\u{1F}" + access.rawValue
    }
}

extension SettingsURIHandler {
    /// A deputy route from a sender that passed the checks before it, returning a
    /// route-bound `DeputyAdmission` for non-built-in senders so async handlers check
    /// the exact issuing grant store before acting (#399). During Zen Mode no Menu Bar Access dialog comes up: a sender
    /// that would be asked is refused first, and a built-in sender or a kept grant goes on to the press checks
    /// (MB-REV-016b).
    static func admitDeputyForDispatch(
        _ route: SettingsURIDeputyRoute,
        identity: SettingsURISender,
        isBuiltIn: Bool,
        grants: SettingsURIDeputyGrants,
        ask: (SettingsURISender, SettingsURIDeputyRoute) -> Bool,
        isZenModeActive: () -> Bool = { false }
    ) -> RouteAdmission {
        if isBuiltIn {
            return .run(nil)
        }
        if route.keepsGrant, grants.allows(identity, route.access) {
            return .run(DeputyAdmission(grants: grants, epoch: grants.epoch))
        }
        if isZenModeActive() { return .stop(zenRefusal, code: .zenActive) }
        let epoch = grants.epoch
        let allowed = ask(identity, route)
        // Zen Mode began while the dialog was up: its answer, whichever it was, is void, and nothing is kept (MB-REV-016b).
        if isZenModeActive() { return .stop(zenRefusal, code: .zenActive) }
        guard allowed else {
            // The dialog was withdrawn by the clear (#415): the same stop as an Allow given across one.
            if grants.epoch != epoch { return .stop(SettingsURIDeputyGrants.withdrawnWhileAsking, code: .clearedWhileAsking) }
            return .stop("not approved to \(route.access.rawValue) menu bar items", code: .menuBarAccessRefused)
        }
        // A yes from a dialog the grants were cleared under (a relock or a Privacy edit) is neither kept nor acted on.
        guard grants.epoch == epoch else {
            return .stop(SettingsURIDeputyGrants.withdrawnWhileAsking, code: .clearedWhileAsking)
        }
        if route.keepsGrant {
            grants.give(identity, route.access)
        }
        return .run(DeputyAdmission(grants: grants, epoch: epoch))
    }

    /// A deputy route from a sender that passed the checks before it. A built-in trusted sender runs it as before. For
    /// anyone else the approvals list counts for nothing: a kept grant runs a launcher route, and otherwise the person is
    /// asked, every time for the two diagnostics. A yes to a launcher route is kept; nothing is added to the list.
    static func admitDeputy(
        _ route: SettingsURIDeputyRoute,
        identity: SettingsURISender,
        isBuiltIn: Bool,
        grants: SettingsURIDeputyGrants,
        ask: (SettingsURISender, SettingsURIDeputyRoute) -> Bool,
        isZenModeActive: () -> Bool = { false }
    ) -> Admission {
        admitDeputyForDispatch(route, identity: identity, isBuiltIn: isBuiltIn, grants: grants, ask: ask, isZenModeActive: isZenModeActive).admission
    }

    /// The reason a request is turned away because Zen Mode is on, shared so its HUD can't drift from it.
    static let zenRefusal = "Zen is on"
}
