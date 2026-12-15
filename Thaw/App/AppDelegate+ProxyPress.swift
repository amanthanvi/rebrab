//
//  AppDelegate+ProxyPress.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

extension AppDelegate {
    /// Handles rebrab://proxy-press?bundle=X, AXPresses a hosted menu bar item
    /// by owner bundle, materializing it even when the host has parked it.
    /// The reveal lock comes first (MB-SEC-056): while any lock is on, an app's one listed item asks if it needs a grant,
    /// and a press with several candidates behind a lock, or with none listed, is refused for any app, since which item
    /// is pressed isn't known. After asking, only the item that was checked is opened.
    func handleProxyPressRequest(bundle: String, sender: String, deputy: DeputyAdmission? = nil) {
        guard deputy?.isStillValid() != false else { return }
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else {
            appState.diagLog.warning("Settings URI: route=proxy-press reason=app-not-running")
            return
        }
        let pid = app.processIdentifier
        let state = appState
        let candidates = Self.proxyPressCandidates(in: state.itemManager.managedItems, pid: pid)
        Task {
            let pressed = await Self.proxyPressWithGrant(
                candidates: candidates,
                bundle: bundle,
                gate: state.menuBarManager.revealGate,
                deputy: deputy,
                isConcealed: { identifier in
                    Self.isProxyPressTargetConcealed(identifier, state: state)
                },
                press: Self.proxyPressDispatch(pid: pid, deputy: deputy, state: state)
            )
            state.diagLog.info("Settings URI: route=proxy-press outcome=\(pressed ? "pressed" : "not-pressed")")
        }
    }

    /// Production live concealed check for `rebrab://proxy-press?bundle=X`, failing closed
    /// to `true` when the item is missing, concealed, off-bar, or folded so Zen start stops it.
    static func isProxyPressTargetConcealed(_ identifier: String, state: AppState) -> Bool {
        guard let item = state.itemManager.managedItems.first(where: { $0.uniqueIdentifier == identifier }) else {
            return true
        }
        let controller = state.menuBarManager.sectionController
        return !MenuBarItemManager.opensAtItsFrame(
            section: controller.section(for: item),
            isEffectivelyConcealed: controller.isEffectivelyConcealed(item),
            isNotShown: state.itemManager.itemsNotShownOnBarTags.contains(item.tag),
            isFolded: state.itemManager.isFoldedTile(item)
        )
    }

    /// The press a proxy-press request hands `proxyPressWithGrant`: it dispatches the admitted candidate with the exact
    /// authorization and item grant it was admitted with. Tests run this same closure (#425 T15).
    static func proxyPressDispatch(
        pid: pid_t,
        deputy: DeputyAdmission?,
        state: AppState
    ) -> @MainActor (String?, PressAuthorization?, UInt64?) async -> Bool {
        { identifier, authorization, mintedItemGrantID in
            await dispatchAdmittedProxyPress(
                identifier: identifier,
                pid: pid,
                authorization: authorization,
                mintedItemGrantID: mintedItemGrantID,
                deputy: deputy,
                state: state
            )
        }
    }

    static func dispatchAdmittedProxyPress(
        identifier: String?,
        pid: pid_t,
        authorization: PressAuthorization?,
        mintedItemGrantID: UInt64?,
        deputy: DeputyAdmission?,
        state: AppState
    ) async -> Bool {
        guard let identifier else {
            guard let authorization else { return false }
            if case .delivered = await MenuBarAXQueries.pressHostedItemByProcess(
                sourcePID: pid,
                authorization: authorization
            ) {
                return true
            }
            return false
        }
        // Match the admitted candidate by BOTH identifier and admitted process PID,
        // carrying the exact admitted authorization and owned item grant without re-admitting.
        guard let authorization,
              authorization.isStillAuthorized,
              !state.menuBarManager.zenRefusesOpen(identifier),
              let item = state.itemManager.managedItems.first(where: {
                  $0.uniqueIdentifier == identifier && state.itemManager.resolvedPID(for: $0) == pid
              })
        else {
            if let mintedItemGrantID {
                state.menuBarManager.revealGate.endItemGrant(
                    SectionLayoutRecord.key(identifier),
                    id: mintedItemGrantID
                )
            }
            return false
        }
        let outcome = await state.itemManager.activate(
            item: item,
            on: nil,
            authorization: authorization,
            mintedItemGrantID: mintedItemGrantID,
            deputy: deputy,
            trigger: .external
        )
        if case .completed = outcome {
            return true
        }
        // Defensive cleanup if activate returned before clickConcealedItem adopted the grant
        // (for example, no display resolved or missing menuBarManager back-reference).
        if let mintedItemGrantID {
            state.menuBarManager.revealGate.endItemGrant(
                SectionLayoutRecord.key(identifier),
                id: mintedItemGrantID
            )
        }
        return false
    }

    /// The items a proxy-press for the app at pid may open: those that name it as their process. A no-process copy names
    /// none (#231, #263, #283), so an item whose recorded PID another app took is never that app's candidate.
    static func proxyPressCandidates(in items: [MenuBarItem], pid: pid_t) -> [String] {
        items.filter { ($0.sourcePID ?? $0.ownerPID) == pid }.map(\.uniqueIdentifier)
    }

    #if DEBUG
    /// Compatibility seam for existing lock tests that pass a `(String?) async -> Bool` press closure.
    static func proxyPress(
        candidates: [String],
        bundle: String,
        gate: RevealGate,
        deputy: DeputyAdmission? = nil,
        press: @MainActor (String?) async -> Bool
    ) async -> Bool {
        await proxyPress(candidates: candidates, bundle: bundle, gate: gate, deputy: deputy) { identifier, authorization in
            if let authorization, !authorization.isStillAuthorized {
                return false
            }
            return await press(identifier)
        }
    }

    /// Test-only compatibility seam for proxy-press closure tests that do not adopt an owned grant ID.
    static func proxyPress(
        candidates: [String],
        bundle: String,
        gate: RevealGate,
        deputy: DeputyAdmission?,
        press: @MainActor (String?, PressAuthorization?) async -> Bool
    ) async -> Bool {
        await proxyPressWithGrant(
            candidates: candidates,
            bundle: bundle,
            gate: gate,
            deputy: deputy
        ) { identifier, authorization, mintedItemGrantID in
            let pressed = await press(identifier, authorization)
            if let identifier, let mintedItemGrantID {
                let key = SectionLayoutRecord.key(identifier)
                if !pressed || !gate.isAuthenticatedItemGrant(key: key, id: mintedItemGrantID) {
                    gate.endItemGrant(key, id: mintedItemGrantID)
                }
            }
            return pressed
        }
    }
    #endif

    /// Internal proxy-press coordinator that carries the exact admitted `(authorization, mintedItemGrantID)`
    /// across the Touch ID prompt so locked routes never re-admit or mint a grant after deputy revocation.
    static func proxyPressWithGrant(
        candidates: [String],
        bundle: String,
        gate: RevealGate,
        deputy: DeputyAdmission?,
        isConcealed: (String) -> Bool = { _ in true },
        press: @MainActor (String?, PressAuthorization?, UInt64?) async -> Bool
    ) async -> Bool {
        guard deputy?.isStillValid() != false, !gate.isTerminating else { return false }
        let generationBefore = gate.securityGeneration
        // During Zen the press by process is off, as under a lock: one candidate, pressed only if on show (MB-REV-016b).
        if !gate.isAnyLockOn, gate.menuBarManager?.isZenModeActive != true {
            guard gate.securityGeneration == generationBefore,
                  let authorization = gate.processOnlyAuthorization(bundle: bundle, deputy: deputy)
            else {
                return false
            }
            return await press(nil, authorization, nil)
        }
        guard let admitted = await gate.admitProxyItemPress(
            candidates: candidates,
            bundle: bundle,
            deputy: deputy,
            isConcealed: isConcealed
        ) else {
            return false
        }
        return await press(admitted.identifier, admitted.authorization, admitted.mintedItemGrantID)
    }
}
