//
//  ScriptsHostEventBridge.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

/// Bridges authenticated host socket events to `ProfileSwitchRunner` with zero public distributed
/// notification observers.
@MainActor
public final class ScriptsHostEventBridge {
    private let runner: ProfileSwitchRunner
    private let onWillApply: @MainActor () -> Void
    private let onHostQuitting: @MainActor () -> Void
    private var client: ModuleEventClient?
    public private(set) var isHostQuitting = false
    private var quittingIncarnation: HostIncarnation?

    public init(
        runner: ProfileSwitchRunner,
        onWillApply: @escaping @MainActor () -> Void = {},
        onHostQuitting: @escaping @MainActor () -> Void = {}
    ) {
        self.runner = runner
        self.onWillApply = onWillApply
        self.onHostQuitting = onHostQuitting
    }

    /// Starts the authenticated socket client for the Scripts module.
    public func start(configuration: ModuleEventClient.Configuration) {
        stop()
        let client = ModuleEventClient(
            configuration: configuration,
            onConnected: { [weak self] incarnation in
                self?.handleConnected(incarnation: incarnation)
            },
            onEvent: { [weak self] event, incarnation in
                self?.handle(event, from: incarnation)
            },
            onDisconnected: { [weak self] _, _ in
                self?.runner.cancelTriggerHooks()
            }
        )
        self.client = client
        client.start()
    }

    public func stop() {
        runner.cancelTriggerHooks()
        client?.stop()
        client = nil
    }

    public func handleConnected(incarnation: HostIncarnation) {
        if incarnation != quittingIncarnation {
            isHostQuitting = false
        }
    }

    /// Processes a single authenticated host event from the socket channel.
    @discardableResult
    public func handle(_ event: ModuleHostEvent, from incarnation: HostIncarnation) -> Task<Void, Never>? {
        switch event {
        case let .profileSwitch(_, switchID, phase, payload):
            guard !isHostQuitting else { return nil }
            let bound = ProfileSwitch(
                switchID: switchID,
                profileID: payload.profileID,
                profileName: payload.profileName,
                previousProfileID: payload.previousProfileID,
                previousProfileName: payload.previousProfileName,
                triggerEpoch: payload.triggerEpoch
            )
            if phase == .willApply {
                onWillApply()
            }
            return runner.handle(phase, bound)
        case .invalidateTriggerHooks:
            runner.cancelTriggerHooks()
            return nil
        case .hostQuitting:
            runner.cancelTriggerHooks()
            guard !isHostQuitting else { return nil }
            isHostQuitting = true
            quittingIncarnation = incarnation
            onHostQuitting()
            return nil
        case .activeProfileChanged, .applyReceipt:
            return nil
        }
    }
}
