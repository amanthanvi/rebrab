//
//  MenuBarItemManager+OrganizeNow.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// MB-SEC-038: Layout's Organize on the live bar. The run, its undo and its undo step are OrganizeRun's and the rules
/// OrganizeNow's; this supplies the live gates, the record and the environment.
extension MenuBarItemManager {
    /// Puts each section's recorded order back on the bar, as one explicit edit the user asked for (allowed in Manual,
    /// as Layout edits are) and one undo step. Gates: the live ones unless a test gives its own.
    func organizeNow(undoManager: UndoManager?, gates: OrganizeRun.Gates? = nil) async -> OrganizeRun.Outcome {
        if let refusal = (gates ?? organizeGates()).refusal { return .refused(refusal) }
        guard let controller = rulesController else { return .refused(OrganizeNow.notInControl) }
        let (outcome, written) = await OrganizeRun.run(
            recorded: { [weak self] in self?.organizeRecord(controller: controller) },
            revisions: { Self.organizeRevisions(controller: controller) },
            revealed: { controller.revealedSection },
            repairs: repairs,
            environment: organizeEnvironment(controller: controller)
        )
        if let written, let undoManager {
            OrganizeRun.registerUndo(
                written,
                token: OrganizeUndoToken(),
                undoManager: undoManager,
                undo: { [weak self] written in
                    guard let self, let controller = rulesController else { return .kept(OrganizeNow.notInControl) }
                    return await OrganizeRun.undo(
                        written, gates: organizeGates(), repairs: repairs, environment: organizeEnvironment(controller: controller)
                    )
                },
                redo: { [weak self] in
                    Task { @MainActor in
                        guard let self else { return }
                        let outcome = await self.organizeNow(undoManager: undoManager)
                        self.appState?.layoutFeedback.postOrganize(outcome)
                    }
                },
                notify: { [weak self] reason in self?.appState?.layoutFeedback.post(OrganizeNow.undoRefused(reason)) }
            )
            MenuBarItemManager.diagLog.info("Organize: \(written.changed.count) key(s) written; undo registered: \(undoManager.canUndo)")
        }
        MenuBarItemManager.diagLog.info("Organize: \(String(describing: outcome))")
        return outcome
    }

    /// The live gates: Rebrab's own controller, a writable table, not stood down, the screen unlocked, the bar drawn, no
    /// reveal's room in force.
    func organizeGates() -> OrganizeRun.Gates {
        let mechanism = MenuBarMechanism.shared
        return OrganizeRun.Gates(
            underRebrab: rulesController is RebrabSectionController,
            canWriteTable: mechanism.canWriteTable,
            stoodDown: mechanism.standDownReason != nil,
            screenLocked: refuseMenuBarMutationWhileScreenLocked("organize"),
            barHidden: HiddenBarGate.decision(barDrawn: HiddenBarGate.isBarDrawn(mechanism), isExplicit: true) != .write,
            roomInForce: rulesController?.roomConcealedIdentifiers.isEmpty == false
        )
    }

    /// Each section's revision, read with the record: Organize's concealed write for a section drops when it moved (B1).
    static func organizeRevisions(controller: any MenuBarSectionControlling) -> [MenuBarSectionName: UInt64] {
        Dictionary(uniqueKeysWithValues: MenuBarSectionName.allCases.map { ($0, controller.sectionEditRevision(for: $0)) })
    }

    /// Each section's recorded order, read inside the lane; nil while a ⌘-drag isn't mirrored into the saved order yet,
    /// as drift correction stands back then (SavedOrderMirrorGate).
    func organizeRecord(controller: any MenuBarSectionControlling) -> [MenuBarSectionName: [String]]? {
        guard !savedOrderMirrorGate.mirrorIsBehind(userDragEndedAt: lastUserMenuBarDragEnd) else { return nil }
        return Dictionary(uniqueKeysWithValues: MenuBarSectionName.allCases.map { section in
            (section, (controller.sectionItemOrder[section] ?? []).filter { controller.section(for: $0) == section })
        })
    }

    /// The live bar's environment.
    /// - Read: a fresh walk, then one BarObservation read inside the lane; the walk's items, and the cached items it
    ///   doesn't list (a concealed section's), are placed and keyed from that read alone, keyed within the walk's scope.
    /// - Write: by the section's path. A drawn section takes its target through the order apply a Layout edit runs
    ///   (orderOverride); a concealed one goes through writeConcealedOrderNow, which reuses the run's hold.
    func organizeEnvironment(controller: any MenuBarSectionControlling) -> OrganizeRun.Environment {
        // The concealed write tokens when the undo was asked for: its commit supersedes only writes queued before then.
        let tokensAtRequest = TokenSnapshot()
        return OrganizeRun.Environment(
            store: { MenuBarPositionStoreProvider.forLayoutEdit },
            read: { [weak self] in
                guard let self, let walk = await MenuBarItem.getFreshMenuBarItemsForMove(), !walk.isEmpty else { return nil }
                guard let reading = await BarObservation.shared.refresh(), let snapshot = reading.snapshot, let table = reading.table,
                      !table.raw.isEmpty
                else { return nil }
                let walked = Set(walk.map(\.uniqueIdentifier))
                let items = walk + itemCache.managedItems.filter { !walked.contains($0.uniqueIdentifier) }
                let placing = MechanismPositionStore(mechanism: .shared)
                let bar = placing.barRead(of: items, snapshot: snapshot, table: table)
                let keys = WalkedScope.$listed.withValue(WalkedScope.Listed(walk)) {
                    Dictionary(items.compactMap { item in
                        placing.resolve(item, in: table, peers: items, forWriting: false, snapshot: snapshot).map { (item.canonicalIdentifier, $0.rawValue) }
                    }, uniquingKeysWith: { first, _ in first })
                }
                let values = Dictionary(uniqueKeysWithValues: table.keys.compactMap { key in table[key].map { (key.rawValue, $0) } })
                return OrganizeRun.Read(items: items, places: bar.places, keys: keys, values: values)
            },
            // An edit queued while Organize runs keeps its write: it lands after Organize's, and Organize's own write for a
            // section such an edit changed drops (OrganizeWriteScope.revisions, B1).
            write: { [weak self] section, path, _, permit in
                guard let self else { return }
                await OrganizeRun.write(section, path, permit: permit, writers: organizeWriters(controller: controller))
            },
            // The undo puts back values the record doesn't hold, so a write queued before it was asked for mustn't land
            // after it. One queued since, while it waited for the lane, is a newer edit, and stands (N1).
            commit: { [weak self] in
                guard let self else { return }
                invalidateConcealedWrites(unlessNewerThan: tokensAtRequest.tokens)
                commitPreferredPositionWrite(controller: controller)
            },
            callOffDrift: { MenuBarControlSession.shared.driftCorrector?.callOff() },
            refreshCache: { [weak self] in await self?.cacheItemsRegardless(skipRecentMoveCheck: true) },
            noteUndoRequested: { [weak self] in tokensAtRequest.tokens = self?.concealedWriteState.tokens }
        )
    }

    /// The concealed write tokens an Organize undo noted when it was asked for; nil until then (every queued write is older).
    @MainActor
    private final class TokenSnapshot {
        var tokens: [MenuBarSectionName: UInt64]?
    }
}

extension MenuBarItemManager {
    /// The app's two section writers, which OrganizeRun.write routes to.
    func organizeWriters(controller: any MenuBarSectionControlling) -> OrganizeRun.Writers {
        OrganizeRun.Writers(
            drawn: { [weak self] section, orderOverride, whileRevealing, reason, permit in
                await self?.applySectionItemOrder(
                    sections: [section], controller: controller, whileRevealing: whileRevealing, orderOverride: orderOverride, reason: reason, permit: permit
                )
            },
            concealed: { [weak self] section, order in
                await self?.writeConcealedOrderNow(in: section, order: order, expectedSectionRevision: OrganizeWriteScope.revisions[section])
            }
        )
    }
}

extension LayoutBarFeedbackCenter {
    /// What Layout says after Organize: nothing when every named item moved (the bar shows it, and Undo takes it back).
    func postOrganize(_ outcome: OrganizeRun.Outcome) {
        switch outcome {
        case let .organized(moved, unmoved):
            if unmoved > 0 { post(OrganizeNow.partly(moved: moved, unmoved: unmoved)) }
        case let .alreadyInOrder(unchecked):
            post(OrganizeNow.alreadyInOrder(unchecked: unchecked))
        case let .sectionChanged(moved):
            post(OrganizeNow.sectionChanged(moved: moved))
        case let .refused(reason):
            post(OrganizeNow.refusal(reason))
        }
    }
}
