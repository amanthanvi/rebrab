//
//  MenuBarMechanism+ZenSupport.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
import MenuBarModel

/// Visible owners in Zen are never candidates for persistent switch writes. Keep the
/// temporary layer separate until both the ordinary pass and the assertion have finished.
extension MenuBarMechanism {
    var permitsPerAppZen: Bool {
        isHidingAllowed && isPerApp && standDownReason == nil && !leavingPerAppSignal.isRaised &&
            Defaults.bool(forKey: .enableNativeAppHiding) && Defaults.bool(forKey: .zenClearsPerApp) &&
            !TestingWriteScope.isRestricted && isAccessibilityTrusted() && grantState(.tracked).isUsableForWrites
    }

    var canReinstallAssertion: Bool {
        mode == .standard || (standard.isTemporaryZen && permitsPerAppZen)
    }

    func dropTemporaryZenAssertion(invalidate: Bool = false) {
        // A pass may still be waiting for the journal before installing its first assertion.
        if invalidate && isPerApp { advanceAppleRevision() }
        if standard.isTemporaryZen { standard.stop() }
    }

    func applyPerAppWithZen(_ plan: HidingPlan, presenting: Set<String>, revision: UInt64) async -> HidingApplyOutcome {
        var persistent = plan
        persistent.perAppZen = []
        let result = await applyPerApp(persistent, presenting: presenting, revision: revision)
        guard isCurrentAppleRevision(revision), isPerApp else { return .superseded }
        guard case let .applied(base) = result, !plan.perAppZen.isEmpty, permitsPerAppZen else {
            dropTemporaryZenAssertion()
            return result
        }

        let overlay = ZenAssertion(keys: plan.perAppZen, presenting: presenting)
        guard !overlay.keys.isEmpty else {
            dropTemporaryZenAssertion()
            return result
        }
        do {
            try await standard.apply(
                hidden: overlay.owners,
                hiddenSystemItems: Self.systemItems(for: overlay.systemTitles),
                alwaysAllowed: ThawMenuBarIdentity.ownedBundleIdentifiers.union(presenting)
                    .union(base.hiddenApps).union(base.shownApps.subtracting(overlay.owners)),
                temporaryZen: true
            )
        } catch {
            guard isCurrentAppleRevision(revision), isPerApp else { return .superseded }
            dropTemporaryZenAssertion()
            diagLog.warning("Zen could not temporarily hide shown items. Per-app switches remain in effect.")
            return result
        }
        guard isCurrentAppleRevision(revision), isPerApp else { return .superseded }
        guard permitsPerAppZen, standard.isTemporaryZen, standard.hasReliableAssertion else {
            dropTemporaryZenAssertion()
            return result
        }
        return .applied(overlay.confirmed(on: base, concealed: standard.concealedBundleIDs))
    }

    private struct ZenAssertion {
        var keys: Set<String> = []
        var owners: Set<String> = []
        var systemTitles: Set<String> = []

        init(keys: Set<String>, presenting: Set<String>) {
            for key in keys {
                guard let (owner, title) = MenuBarItemTag.persistentIdentifierParts(key),
                      ZenConcealment.mayHide(key, own: ThawMenuBarIdentity.ownedBundleIdentifiers, keepingControls: false)
                else { continue }
                if owner == SharedConstants.menuBarHostingBundleID {
                    systemTitles.insert(title)
                } else {
                    guard !presenting.contains(owner), !AppleMenuItems.isSharedHost(owner) else { continue }
                    owners.insert(owner)
                }
                self.keys.insert(key)
            }
        }

        func confirmed(on base: HidingPlan, concealed: Set<String>) -> HidingPlan {
            var effective = base
            let apps = owners.intersection(concealed)
            let installed = keys.filter { key in
                guard let (owner, title) = MenuBarItemTag.persistentIdentifierParts(key) else { return false }
                return owner == SharedConstants.menuBarHostingBundleID ? systemTitles.contains(title) : apps.contains(owner)
            }
            effective.hiddenApps.formUnion(apps)
            effective.shownApps.subtract(apps)
            effective.hiddenSystemTitles.formUnion(systemTitles)
            effective.madeRoom.formUnion(installed)
            effective.concealedIdentifiers.formUnion(installed)
            return effective
        }
    }
}
