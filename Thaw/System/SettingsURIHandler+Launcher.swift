//
//  SettingsURIHandler+Launcher.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import ThawModuleKit

// MARK: - Launcher Operations

extension SettingsURIHandler {
    /// Handles the launcher operations; the caller has already passed the whitelist gate.
    /// Lists need a response mechanism. The two actions run without one, as other rebrab:// actions do.
    static func handleLauncherRequest(
        _ request: LauncherURIRequest,
        sender: SettingsURISender,
        appState: AppState,
        deputy: DeputyAdmission? = nil
    ) async {
        await handleLauncherRequest(
            request,
            sender: sender,
            environment: LauncherEnvironment(appState: appState, sender: sender),
            deputy: deputy
        )
    }

    static func handleLauncherRequest(
        _ request: LauncherURIRequest,
        sender: SettingsURISender,
        environment: LauncherEnvironment,
        deputy: DeputyAdmission? = nil
    ) async {
        let requestId = request.requestId ?? UUID().uuidString
        let operation = request.operation
        diagLog.debug("Launcher URI: route=\(operation.rawValue)")

        let response: [String: Any]
        switch operation {
        case .listItems, .listProfiles, .getAppearance:
            // The same check admit makes before asking (missingParameter), so the two can't drift.
            if request.missingParameter != nil {
                diagLog.warning("Launcher URI \(operation.rawValue): missing required parameter")
                return
            }
            if operation == .listItems, deputy?.isStillValid() == false {
                diagLog.info("Launcher URI list-items: stopped, deputy authorization ended (#399)")
                return
            }
            response = queryResponse(for: operation, environment: environment, requestId: requestId)
        case .activateItem, .applyProfile:
            guard let actionResponse = await actionOperationResponse(
                for: request,
                sender: sender,
                environment: environment,
                deputy: deputy,
                requestId: requestId
            ) else {
                return
            }
            response = actionResponse
        case .moveItem:
            response = await moveItemResponse(request.move, environment: environment, requestId: requestId)
        }

        // Shared synchronous delivery boundary after the last await: never deliver a callback
        // or broadcast for a deputy-protected operation once its deputy admission has ended (#399).
        if operation == .listItems || operation == .activateItem, deputy?.isStillValid() == false {
            diagLog.info("Launcher URI \(operation.rawValue): stopped before delivery, deputy authorization ended (#399)")
            return
        }

        deliverLauncherResponse(response, for: request, requestId: requestId, recipient: sender)
    }

    private static func actionOperationResponse(
        for request: LauncherURIRequest,
        sender: SettingsURISender,
        environment: LauncherEnvironment,
        deputy: DeputyAdmission?,
        requestId: String
    ) async -> [String: Any]? {
        let operation = request.operation
        guard request.missingParameter == nil, let identifier = request.identifier else {
            let missing = request.missingParameter ?? "\(operation.identifierParameter ?? "identifier")=<id>"
            diagLog.warning("Launcher URI \(operation.rawValue): missing required parameter")
            return LauncherURIResponse.failure(
                LauncherURIResponse.invalidRequest,
                details: "Provide \(missing)",
                operation: operation,
                requestId: requestId
            )
        }
        if operation == .activateItem {
            guard deputy?.isStillValid() != false else {
                diagLog.info("Launcher URI activate-item: stopped, deputy authorization ended (#399)")
                return nil
            }
            return await activateItemResponse(
                identifier: identifier,
                environment: environment,
                deputy: deputy,
                requestId: requestId
            )
        }
        let episode = trustedProfileEpisode(request.profileEpisode, sender: sender, builtInTrust: environment.trustsSender)
        if let epoch = TriggerPauseHost.profileAdmission.epoch {
            guard episode != nil, ProfileSwitchAnnouncer.acceptsTrigger(epoch) else { return nil }
        }
        return await applyProfileResponse(
            identifier: identifier,
            environment: environment,
            requestId: requestId,
            episode: episode,
            retryCompleted: { result in
                deliverLauncherResponse(profileReply(result, requestId: requestId), for: request, requestId: requestId, recipient: sender)
            }
        )
    }

    /// The answer to an operation that only reads state.
    private static func queryResponse(
        for operation: LauncherURIOperation,
        environment: LauncherEnvironment,
        requestId: String
    ) -> [String: Any] {
        switch operation {
        case .listItems:
            listItemsResponse(environment: environment, requestId: requestId)
        case .getAppearance:
            LauncherURIResponse.success(environment.appearance(), operation: .getAppearance, requestId: requestId)
        case .listProfiles, .activateItem, .applyProfile, .moveItem:
            listProfilesResponse(environment: environment, requestId: requestId)
        }
    }

    private static func listItemsResponse(environment: LauncherEnvironment, requestId: String) -> [String: Any] {
        // An empty list would read as an empty menu bar, so say why instead.
        guard environment.hasAccessibilityPermission() else {
            return LauncherURIResponse.failure(
                LauncherURIResponse.permissionMissing,
                details: "Accessibility permission is not granted",
                operation: .listItems,
                requestId: requestId
            )
        }
        return LauncherURIResponse.success(
            LauncherURIPayload.ItemList(items: environment.items()),
            operation: .listItems,
            requestId: requestId
        )
    }

    /// The same filter the Shortcuts item picker uses, so every listed
    /// identifier is one activate-item resolves.
    static func launcherItems(
        from items: [MenuBarItem],
        section: (MenuBarItem) -> MenuBarSection.Name
    ) -> [LauncherURIPayload.Item] {
        items.filter(\.isUserActionable).map { launcherItem($0, section: section($0)) }
    }

    private static func launcherItem(_ item: MenuBarItem, section: MenuBarSection.Name) -> LauncherURIPayload.Item {
        LauncherURIPayload.Item(
            id: item.uniqueIdentifier,
            name: MenuBarItemDisplayName.displayName(for: item),
            section: section.rawValue,
            bundleId: itemBundleIdentifier(item)
        )
    }

    /// The bundle identifier a list gives for item: its app's. An ownerless snapshot names no process (#231), so its app
    /// is the one its identity names, as a trigger looks it up. `list-items` and List Menu Bar Items both use this.
    static func itemBundleIdentifier(_ item: MenuBarItem) -> String? {
        (item.sourceApplication ?? item.owningApplication)?.bundleIdentifier
            ?? (RebrabSectionController.isOwnerless(item) ? item.tag.namespace.bundleIdentifier : nil)
    }

    /// What `list-items` lists (#390): listing's items as every item list gives them (`DisplayedItemInventory.listedItems`),
    /// labelled with the section Layout lists them in.
    static func launcherItems(
        fromListing listing: MenuBarItemCache,
        unlocked: ([MenuBarItem]) -> [MenuBarItem]
    ) -> [LauncherURIPayload.Item] {
        DisplayedItemInventory.listedItems(in: listing, unlocked: unlocked).map { launcherItem($0.item, section: $0.section) }
    }

    private static func listProfilesResponse(environment: LauncherEnvironment, requestId: String) -> [String: Any] {
        LauncherURIResponse.success(
            LauncherURIPayload.ProfileList(
                profiles: environment.profiles(),
                activeProfileID: environment.activeProfileID()
            ),
            operation: .listProfiles,
            requestId: requestId
        )
    }

    private static func activateItemResponse(
        identifier: String,
        environment: LauncherEnvironment,
        deputy: DeputyAdmission?,
        requestId: String
    ) async -> [String: Any] {
        // During Zen only an item on show opens, for every sender; checked again when the press fails (MB-REV-016b).
        var outcome = MenuBarItemActivationOutcome.zenModeOn
        if !environment.zenRefuses(identifier) {
            outcome = if let activateWithDeputy = environment.activateItemWithDeputy {
                await activateWithDeputy(identifier, deputy)
            } else {
                await environment.activateItem(identifier)
            }
            if outcome == .activationFailed, environment.zenRefuses(identifier) { outcome = .zenModeOn }
        }
        if outcome == .zenModeOn { environment.showZenRefusal() }
        diagLog.info("Launcher URI: route=activate-item outcome=\(activationOutcomeToken(outcome))")
        return LauncherURIResponse.activation(itemId: identifier, outcome: outcome, requestId: requestId)
    }

    private static func moveItemResponse(
        _ move: Result<LayoutBatchMove, LayoutBatchMoveError>?,
        environment: LauncherEnvironment,
        requestId: String
    ) async -> [String: Any] {
        // A move reads the bar through Accessibility: say it's missing, as list-items does, rather than fail later (ONB-016).
        guard environment.hasAccessibilityPermission() else {
            diagLog.warning("Launcher URI move-item: refused, Accessibility is off")
            return LauncherURIResponse.failure(
                LauncherURIResponse.permissionMissing,
                details: "Accessibility permission is not granted",
                operation: .moveItem,
                requestId: requestId
            )
        }
        let command = try? move?.get()
        let outcome: LayoutBatchMoveOutcome = switch move {
        case let .success(command)?: await environment.moveItems(command)
        case let .failure(error)?: .refused(error)
        case nil: .refused(.missingItem)
        }
        if case let .refused(error) = outcome {
            diagLog.warning("Launcher URI: route=move-item reason=\(error.code)")
        } else if case .notApplied = outcome {
            diagLog.warning("Launcher URI: route=move-item outcome=not-applied")
        } else {
            diagLog.info("Launcher URI: route=move-item count=\(command?.itemIDs.count ?? 0) section=\(command?.section.rawValue ?? "unknown") outcome=\(moveOutcomeToken(outcome))")
        }
        return LauncherURIResponse.itemMove(outcome, command: command, requestId: requestId)
    }

    /// Same split as rebrab://get: the full response goes only to the callback;
    /// a broadcast, which any process can hear, gets an acknowledgement.
    private static func deliverLauncherResponse(
        _ response: [String: Any],
        for request: LauncherURIRequest,
        requestId: String,
        recipient: SettingsURISender
    ) {
        if let callback = request.callback {
            _ = sendCallbackResponse(response: response, callback: callback, recipient: recipient)
        } else if request.broadcast {
            _ = sendBroadcastResponse(response: [
                "requestId": requestId,
                "operation": request.operation.rawValue,
                "status": "ack",
                "message": "Use callback URL to receive the full response",
            ])
        }
    }
}

// MARK: - Live Environment

extension SettingsURIHandler.LauncherEnvironment {
    /// Tests: the trust read the live environment uses instead of the system's, so a test tells a live read from a
    /// constant whatever this host's grant is.
    @TaskLocal static var trustOverride: Bool?

    /// A launcher move isn't a reveal: it asks once when it takes something out of a locked section, and run runs under a
    /// capability for exactly these items and this section, which unlocks nothing else and ends with it (MB-SEC-056).
    /// Not authorized, nothing runs.
    static func authorizedMove(
        _ move: LayoutBatchMove,
        gate: RevealGate,
        _ run: @MainActor (LayoutBatchMove) async -> LayoutBatchMoveOutcome
    ) async -> LayoutBatchMoveOutcome {
        // Refused before anything is asked while the saved layout is held (#474), with the held text, and no HUD.
        if let hold = gate.menuBarManager?.layoutHold { return .refused(.layoutUnreadable(newer: hold.newerVersion)) }
        let targets = Dictionary(move.itemIDs.map { ($0, move.section) }) { first, _ in first }
        return await gate.withMoveAuthorization(moving: targets) { await run(move) } ?? .refused(.moveRefused)
    }

    /// The app's environment; sender keys the Zen refusal HUD (`ZenRefusalHUD`).
    init(appState: AppState, sender: SettingsURISender? = nil) {
        self.init(
            // Read live (prompt-free), never the value cached at launch (ONB-016).
            hasAccessibilityPermission: { Self.trustOverride ?? AXHelpers.isProcessTrusted() },
            items: {
                // Layout's items, order and sections (#390); a locked section's items aren't listed (MB-SEC-056).
                let gate = appState.menuBarManager.revealGate
                return SettingsURIHandler.launcherItems(fromListing: DisplayedItemInventory.cache(appState: appState)) {
                    gate.unlockedItems($0)
                }
            },
            appearance: {
                let configuration = appState.appearanceManager.effectiveConfiguration
                return SharedAppearance(
                    configuration: configuration.current,
                    shapeKind: configuration.shapeKind,
                    hasRoundedShape: configuration.hasRoundedShape,
                    isDark: SystemAppearance.current == .dark
                )
            },
            profiles: { appState.profileManager.profiles },
            activeProfileID: { appState.profileManager.activeProfileID },
            profilesOn: { ProfilesFeature.isOnInDefaults },
            activateItem: { await appState.itemManager.activateItem(withIdentifier: $0) },
            activateItemWithDeputy: { await appState.itemManager.activateItem(withIdentifier: $0, deputy: $1) },
            applyProfile: { profileID, origin, retryCompleted in
                let manager = appState.profileManager
                let applied = try await manager.applyExternalProfileAwaitingLayout(
                    id: profileID,
                    to: appState,
                    origin: origin,
                    onReadableRetryCompletion: retryCompleted.map { reply in
                        { reply(manager.currentTriggerReply($0)) }
                    }
                )
                return manager.currentTriggerReply(applied.result)
            },
            moveItems: { move in
                await Self.authorizedMove(move, gate: appState.menuBarManager.revealGate) {
                    await LayoutBatchMoveExecutor(appState: appState, verifiesBar: true).run($0)
                }
            },
            isHostQuitting: { appState.moduleHost.isHostQuitting },
            zenRefuses: { appState.menuBarManager.zenRefusesOpen($0) },
            showZenRefusal: { ZenRefusalHUD.shared.show(for: sender) }
        )
    }
}
