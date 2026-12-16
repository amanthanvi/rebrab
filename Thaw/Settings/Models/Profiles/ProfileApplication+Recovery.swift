//
//  ProfileApplication+Recovery.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControlCore
import MenuBarModel

extension ProfileApplication {
    struct Arrangement {
        let place: (spaceKey: String?, displayUUID: String?)
        let sections: [String: MenuBarSectionName]
        let order: [MenuBarSectionName: [String]]
        let pins: Set<String>
        let alwaysHiddenPins: Set<String>
        let groups: MenuBarItemGroupSet
        let spacers: [MenuBarSpacer]
        let alwaysHiddenEnabled: Bool
        let newItemsPlacement: MenuBarItemManager.NewItemsPlacement

        init(manager: ProfileManager, appState: AppState) {
            place = manager.place()
            let controller = appState.menuBarManager.sectionController
            sections = controller.sectionAssignment
            order = controller.sectionItemOrder
            pins = appState.itemManager.pinnedHiddenBundleIDs
            alwaysHiddenPins = appState.itemManager.pinnedAlwaysHiddenBundleIDs
            groups = appState.itemGroupManager.groupSet
            spacers = appState.spacerManager.spacers
            alwaysHiddenEnabled = appState.settings.layout.enableAlwaysHiddenSection
            newItemsPlacement = appState.itemManager.newItemsPlacement
        }

        func stillMatches(_ other: Arrangement) -> Bool {
            preferencesMatch(other) && sections == other.sections && order == other.order
        }

        var fields: ProfileArrangementRequest.Current {
            .init(
                pinnedHidden: pins,
                pinnedAlwaysHidden: alwaysHiddenPins,
                groups: groups,
                alwaysHiddenEnabled: alwaysHiddenEnabled,
                newItemsPlacement: newItemsPlacement,
                spacers: spacers
            )
        }
    }
}

extension ProfileApplication {
    /// There are two intervals in which a commit by anyone else disqualifies recovery. The profile's own
    /// synchronous commit separates them. The repair lane protects it from other repairs, but the verifier
    /// suspends and a user can still change the layout or start a new apply.
    @MainActor
    final class Recovery {
        let before: Arrangement
        private(set) var backup: LayoutBackup?
        private let externalChanges: Set<String>
        private let folders: Set<UUID>
        private let hidingMode: HidingBackendMode
        private var watch: LayoutBackups.PreimageWatch
        private var armed = false
        private var committed: Arrangement?

        init(before: Arrangement, appState: AppState) {
            self.before = before
            externalChanges = appState.menuBarManager.sectionController.appsChangedInSystemSettings
            folders = appState.groupFolders.folderIDs
            hidingMode = MenuBarMechanism.shared.mode
            watch = LayoutBackups.PreimageWatch(appState: appState)
        }

        func capture(_ backup: LayoutBackup) {
            self.backup = backup
        }

        func cancel() {
            watch.cancel()
        }

        /// Neither the layout backup nor a profile owns system overrides or a dropped folder's metadata.
        private func unchangedContext(in appState: AppState) -> Bool {
            appState.groupFolders.folderIDs == folders && appState.groupFolders.canWrite
                && appState.menuBarManager.sectionController.appsChangedInSystemSettings == externalChanges
                && MenuBarMechanism.shared.mode == hidingMode
        }

        func checkBeforeCommit(in application: ProfileApplication) {
            defer { watch.cancel() }
            guard let backup, let table = backup.table, backup.drawn != nil, !table.isEmpty,
                  Set(backup.pinnedHiddenBundleIDs) == before.pins, Set(backup.pinnedAlwaysHiddenBundleIDs) == before.alwaysHiddenPins,
                  (backup.spacers ?? []) == before.spacers, application.safeToRecover, application.positions == table,
                  unchangedContext(in: application.appState), watch.change(in: application.appState) == nil,
                  before.stillMatches(application.arrangement)
            else { return }
            armed = true
        }

        func recordCommit(in application: ProfileApplication) {
            guard armed else { return }
            armed = false
            committed = application.arrangement
            watch = LayoutBackups.PreimageWatch(appState: application.appState)
        }

        func beginRestore() {
            watch.cancel()
            committed = nil
            armed = true
        }

        func stillOwnsCommit(in application: ProfileApplication) -> Bool {
            guard let committed, committed.place == before.place else { return false }
            return unchangedContext(in: application.appState) && watch.change(in: application.appState) == nil
                && committed.stillMatches(application.arrangement)
        }

        /// Replay the writer's *confirmed* changes as evidence only. A missing read, possible write, gap
        /// between receipts or an unexplained position (including a new key) makes recovery unsafe.
        static func expectedPositions(
            startingAt table: [String: Double], outcomes: [OrderWriteOutcome]
        ) -> [String: Double]? {
            guard !table.isEmpty, table.values.allSatisfy({ abs($0) < 0x1p52 }) else { return nil }
            var expected = table
            for outcome in outcomes {
                // The writer includes its successful changes in possiblyTouched. An additional prefix is
                // evidence of a failed write before a retry, whose effects are still unknown.
                guard outcome.disposition != .unconfirmed, outcome.committed.isEmpty || outcome.disposition == .committed,
                      outcome.possiblyTouched.isEmpty || outcome.possiblyTouched == outcome.committed
                else { return nil }
                for change in outcome.committed {
                    let key = change.key.rawValue
                    guard change.isWritable, expected[key] == change.from else { return nil }
                    expected[key] = change.to
                }
            }
            return expected.isEmpty ? nil : expected
        }
    }

    private var arrangement: Arrangement {
        Arrangement(manager: manager, appState: appState)
    }

    private var positions: [String: Double] {
        #if DEBUG
            if let input = Self.testInput { return input.readPositions() }
        #endif
        return MenuBarPositionStoreProvider.current.readRawPositions()
    }

    private var safeToRecover: Bool {
        !appState.menuBarManager.isSwapInFlight && !appState.menuBarManager.swap.hasSavedSwap
            && !appState.itemManager.barSettling.isSettlingOrEnding && appState.itemManager.manualMembershipTask == nil
            && appState.itemGroupManager.readableSnapshot != nil
    }

    /// Run a single layout edit, never another profile apply. No second backup, settings, relaunches,
    /// announcements or recursive recovery. The original attempt still owns the lease and the failure.
    func recover(
        _ profile: Profile, request: ProfileApplyRequest, recovery: Recovery, report: LayoutApplyReport
    ) async -> ProfileApplyResult.Recovery {
        guard coordinator.mayRecover(request), recovery.stillOwnsCommit(in: self),
              let backup = recovery.backup, let table = backup.table,
              let expected = Recovery.expectedPositions(startingAt: table, outcomes: report.orderOutcomes)
        else { return .skipped }

        let before = recovery.before
        let layout = before.layout(from: backup)
        var target = profile
        target.menuBarLayout = layout
        let verifier = ProfileLayoutLiveVerification(appState: appState, profile: target, expectedPlace: before.place)
        let restore = LayoutApplyReport(recheckAdmission: {
            guard readinessRefusal(unreadable: .barUnreadableInLane) == nil, safeToRecover,
                  layout.spacerInput.allowsCommit(to: appState.spacerManager), positions == expected,
                  recovery.stillOwnsCommit(in: self), coordinator.mayRecover(request)
            else { return .layoutRefused }
            recovery.beginRestore()
            before.restorePreferences(in: appState)
            return nil
        })
        restore.didCommit = { recovery.recordCommit(in: self) }
        restore.setVerification { [weak restore] in
            guard let restore else { return .unverified(limits: []) }
            #if DEBUG
                if let verify = Self.testInput?.verify { return await verify() }
            #endif
            return await verifier.verdict(report: restore)
        }
        let ran = await restore.apply(layout, using: appState.itemManager)
        guard restore.profileAdmissionRefusal == nil, !restore.superseded else { return .skipped }
        guard ran, coordinator.mayRecover(request), recovery.stillOwnsCommit(in: self),
              case let .applied(limits) = restore.profileVerdict, limits.isEmpty,
              restore.spacersKeptVisible.isEmpty, appState.spacerManager.lastPersistenceFailure == nil,
              before.preferencesMatch(arrangement), SwapController.replacementCommitted(on: appState.menuBarManager.sectionController),
              Recovery.expectedPositions(startingAt: expected, outcomes: restore.orderOutcomes) != nil,
              PositionTable(raw: table.mapValues(PlistValue.real)).hasSameRanks(as: PositionTable(raw: positions.mapValues(PlistValue.real)))
        else { return .incomplete }
        return .restored
    }
}

private extension ProfileApplication.Arrangement {
    /// The backup knows the observed order, including items not explicitly assigned in the controller.
    /// The section switch, placement and groups are the accompanying in-memory preimage.
    func layout(from backup: LayoutBackup) -> MenuBarLayoutSnapshot {
        MenuBarLayoutSnapshot(
            savedSectionOrder: backup.itemOrder,
            pinnedHiddenBundleIDs: backup.pinnedHiddenBundleIDs,
            pinnedAlwaysHiddenBundleIDs: backup.pinnedAlwaysHiddenBundleIDs,
            customNames: [:],
            itemSectionMap: backup.itemSectionMap,
            itemOrder: backup.itemOrder,
            newItemsPlacement: newItemsPlacement,
            itemGroups: groups,
            spacers: spacers
        )
    }

    func restorePreferences(in appState: AppState) {
        if appState.settings.layout.enableAlwaysHiddenSection != alwaysHiddenEnabled {
            appState.settings.layout.enableAlwaysHiddenSection = alwaysHiddenEnabled
        }
        if appState.itemManager.newItemsPlacement != newItemsPlacement {
            appState.itemManager.applyNewItemsPlacement(newItemsPlacement)
        }
    }

    func preferencesMatch(_ restored: Self) -> Bool {
        place == restored.place && pins == restored.pins && alwaysHiddenPins == restored.alwaysHiddenPins
            && groups == restored.groups && spacers == restored.spacers && alwaysHiddenEnabled == restored.alwaysHiddenEnabled
            && newItemsPlacement == restored.newItemsPlacement
    }
}
