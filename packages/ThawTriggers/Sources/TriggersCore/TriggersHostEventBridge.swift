//
//  TriggersHostEventBridge.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

/// Bridges authenticated host socket events (`activeProfileChanged`, `hostQuitting`, and bare EOF)
/// into `TriggersManager` with zero public distributed notification observers.
@MainActor
public final class TriggersHostEventBridge {
    private let onActiveProfileChanged: @MainActor (UUID?, ActiveProfileOrigin) -> Void
    private let onHostQuitting: @MainActor (HostIncarnation) -> Void
    private let onDisconnectedWithoutQuit: @MainActor () -> Void
    private let onHostReconnected: @MainActor (HostIncarnation) -> Void

    public var onPause: (@MainActor @Sendable (ModuleEventClient.PauseEvent) -> Void)?
    private var client: ModuleEventClient?
    public private(set) var isHostQuitting = false
    private var quittingIncarnation: HostIncarnation?
    private var lastRevision: UInt64?
    /// Only an authenticated commit establishes the ownership proof used by an orderly quit.
    private(set) var profileOwner: TriggerProfileOwner?

    public init(
        onActiveProfileChanged: @escaping @MainActor (UUID?, ActiveProfileOrigin) -> Void,
        onHostQuitting: @escaping @MainActor (HostIncarnation) -> Void,
        onDisconnectedWithoutQuit: @escaping @MainActor () -> Void = {},
        onHostReconnected: @escaping @MainActor (HostIncarnation) -> Void = { _ in }
    ) {
        self.onActiveProfileChanged = onActiveProfileChanged
        self.onHostQuitting = onHostQuitting
        self.onDisconnectedWithoutQuit = onDisconnectedWithoutQuit
        self.onHostReconnected = onHostReconnected
    }

    public func start(configuration: ModuleEventClient.Configuration) {
        stop()
        let client = ModuleEventClient(
            configuration: configuration,
            onPause: onPause,
            onConnected: { [weak self] incarnation in
                self?.handleConnected(incarnation: incarnation)
            },
            onEvent: { [weak self] event, incarnation in
                self?.handle(event, from: incarnation)
            },
            onDisconnected: { [weak self] incarnation, didHearHostQuitting in
                self?.handleDisconnected(incarnation: incarnation, didHearHostQuitting: didHearHostQuitting)
            }
        )
        self.client = client
        client.start()
    }

    public func stop() {
        client?.stop()
        client = nil
        profileOwner = nil
    }

    public func synchronize(_ wire: TriggerPauseWire, desired: Data, eligibility: Data) {
        client?.sendSync(wire, desired: desired, eligibility: eligibility)
    }

    public func sendControls(_ wire: TriggerPauseWire, _ controls: TriggerControlState) {
        client?.sendControls(controls, on: wire)
    }

    public func isCurrent(_ wire: TriggerPauseWire) -> Bool {
        client?.isCurrent(wire) == true
    }

    public func send(_ event: ModuleClientEvent) {
        client?.send(event)
    }

    public func handleConnected(incarnation: HostIncarnation) {
        lastRevision = nil
        profileOwner = nil
        if incarnation != quittingIncarnation {
            isHostQuitting = false
            onHostReconnected(incarnation)
        }
    }

    public func handle(_ event: ModuleHostEvent, from incarnation: HostIncarnation) {
        switch event {
        case let .activeProfileChanged(_, revision, activeProfileID, _, token, origin):
            if origin != .snapshot, let lastRevision, revision <= lastRevision {
                return
            }
            lastRevision = revision
            profileOwner = TriggerProfileOwner(previous: profileOwner, activeID: activeProfileID, token: token, origin: origin)
            onActiveProfileChanged(activeProfileID, origin)
        case .hostQuitting:
            guard !isHostQuitting else { return }
            isHostQuitting = true
            profileOwner = nil
            quittingIncarnation = incarnation
            onHostQuitting(incarnation)
        case .profileSwitch, .applyReceipt, .invalidateTriggerHooks:
            break
        }
    }

    public func handleDisconnected(incarnation _: HostIncarnation, didHearHostQuitting: Bool) {
        lastRevision = nil
        profileOwner = nil
        if !didHearHostQuitting {
            onDisconnectedWithoutQuit()
        }
    }
}
