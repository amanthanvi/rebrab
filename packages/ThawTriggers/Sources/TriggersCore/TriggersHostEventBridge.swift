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

    private var client: ModuleEventClient?
    public private(set) var isHostQuitting = false
    private var quittingIncarnation: HostIncarnation?
    private var lastRevision: UInt64?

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
    }

    public func send(_ event: ModuleClientEvent) {
        client?.send(event)
    }

    public func handleConnected(incarnation: HostIncarnation) {
        lastRevision = nil
        if incarnation != quittingIncarnation {
            isHostQuitting = false
            onHostReconnected(incarnation)
        }
    }

    public func handle(_ event: ModuleHostEvent, from incarnation: HostIncarnation) {
        switch event {
        case let .activeProfileChanged(_, revision, activeProfileID, _, _, origin):
            if origin != .snapshot, let lastRevision, revision <= lastRevision {
                return
            }
            lastRevision = revision
            onActiveProfileChanged(activeProfileID, origin)
        case .hostQuitting:
            guard !isHostQuitting else { return }
            isHostQuitting = true
            quittingIncarnation = incarnation
            onHostQuitting(incarnation)
        case .profileSwitch, .applyReceipt:
            break
        }
    }

    public func handleDisconnected(incarnation _: HostIncarnation, didHearHostQuitting: Bool) {
        lastRevision = nil
        if !didHearHostQuitting {
            onDisconnectedWithoutQuit()
        }
    }
}
