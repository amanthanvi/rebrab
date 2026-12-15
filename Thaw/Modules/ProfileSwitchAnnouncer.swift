//
//  ProfileSwitchAnnouncer.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

/// Delivers profile switches, active-profile updates, and host-quitting notices to Rebrab's
/// bundled modules exclusively over the authenticated per-host local socket (`ModuleEventServer`).
/// Zero public `DistributedNotificationCenter` posts or observers are used.
@MainActor
enum ProfileSwitchAnnouncer {
    struct ActiveProfileSnapshot: Equatable, Sendable {
        let id: UUID?
        let name: String?
    }

    private static var backlog = ProfileSwitchBacklog()
    private static var eventServer: ModuleEventServer?
    private static weak var configuredModuleHost: ModuleHost?
    private static var readActiveProfile: (@MainActor () -> ActiveProfileSnapshot)?
    private static var activeRevision: UInt64 = 0
    private static var activeOwnershipToken = UUID()

    /// Runs when the Triggers module disconnects from the socket or is stopped, so a trigger's profile retry waiting for a
    /// readable settle goes with it (PRF-019 B-1).
    static var triggersGone: (@MainActor () -> Void)?

    /// Test seam replacing live socket dispatch (`nil` role broadcasts `hostQuitting`).
    static var deliverEvent: (@MainActor (ModuleIdentifier?, ModuleHostEvent) -> Void)?

    /// Wires the live `ModuleHost` enrollment callback and active-profile reader before `startEventServer()`.
    static func configureHost(
        moduleHost: ModuleHost,
        activeProfile: @escaping @MainActor () -> ActiveProfileSnapshot
    ) {
        configuredModuleHost = moduleHost
        readActiveProfile = activeProfile
    }

    #if DEBUG
    struct TestingEventServerSnapshot {
        let server: ModuleEventServer?
        let host: ModuleHost?
        /// What configureHost and AppState.startModuleEventChannel set, so a test that wires a channel puts them back.
        var readActiveProfile: (@MainActor () -> ActiveProfileSnapshot)?
        var triggersGone: (@MainActor () -> Void)?
    }

    /// Test seam installing a real `ModuleEventServer` so hosted tests exercise live `announceQuit` ordering (Opus S-2).
    /// Returns the prior values so tests restore them cleanly instead of wiping them to `nil` (Opus N-5).
    @discardableResult
    static func installEventServerForTesting(
        _ server: ModuleEventServer?,
        host: ModuleHost?
    ) -> TestingEventServerSnapshot {
        let previous = TestingEventServerSnapshot(
            server: eventServer,
            host: configuredModuleHost,
            readActiveProfile: readActiveProfile,
            triggersGone: triggersGone
        )
        eventServer = server
        configuredModuleHost = host
        return previous
    }

    static func restoreEventServerForTesting(_ snapshot: TestingEventServerSnapshot) {
        eventServer = snapshot.server
        configuredModuleHost = snapshot.host
        readActiveProfile = snapshot.readActiveProfile
        triggersGone = snapshot.triggersGone
    }
    #endif

    /// Starts the authenticated local socket server once (in the main app process only, never under tests).
    static func startEventServer() {
        guard eventServer == nil,
              !TestHosting.isActive(environment: ProcessInfo.processInfo.environment),
              let hostBundleID = Bundle.main.bundleIdentifier
        else {
            return
        }
        let host = configuredModuleHost
        let config = ModuleEventServer.Configuration(
            hostBundleIdentifier: hostBundleID,
            currentEnrollmentStatus: { [weak host] role in
                host?.currentEnrollmentStatus(for: role) ?? .unavailable
            },
            authenticator: ModuleEventServer.Configuration.liveAuthenticator(
                hostBundleIdentifier: hostBundleID,
                resolveEnrollment: { role in
                    guard let host = await MainActor.run(body: { configuredModuleHost }) else {
                        return HostPeerEnrollment(isEnabled: false, trackedProcess: nil, bundledModuleURL: nil)
                    }
                    return await host.resolvePeerEnrollment(for: role)
                }
            )
        )
        let server = ModuleEventServer(
            configuration: config,
            onPeerReady: { role, _, _ in
                peerDidBecomeReady(role)
            },
            onPeerDisconnected: { role, _ in
                peerDidDisconnect(role)
            }
        )
        // Always retain the server so its bounded bind-retry schedule and ensureEventSocketIntact()
        // can recover from a transient launch-time bind failure (Opus S3).
        // Start asynchronously on ioQueue so @MainActor never waits on filesystem I/O (Sol N6).
        eventServer = server
        server.startAsync()
    }

    static func hostSocketPath() -> String? {
        eventServer?.socketPath
    }

    @discardableResult
    static func ensureEventSocketIntact() async -> Bool {
        guard let eventServer else { return false }
        return await eventServer.ensureSocketIntact()
    }

    static func disconnect(module role: ModuleIdentifier) {
        eventServer?.disconnect(module: role)
        if role == .scripts {
            backlog.moduleStopped()
        }
        if role == .triggers { triggersGone?() }
    }

    static func stopEventServer() {
        eventServer?.stop()
        eventServer = nil
        backlog.moduleStopped()
    }

    static var isScriptsListening: Bool {
        backlog.isListening
    }

    static func setScriptsEnabled(_ enabled: Bool) {
        backlog.setEnabled(enabled)
    }

    /// Gates readiness and draining on the verified `.running` Scripts slot (#422 Sol B6, Carbon 3).
    static func setScriptsRunning(_ running: Bool) {
        backlog.setModuleRunning(running)
    }

    /// Handles an authenticated module sending its initial `ready` frame.
    static func peerDidBecomeReady(_ role: ModuleIdentifier, at now: ContinuousClock.Instant = .now) {
        switch role {
        case .scripts:
            scriptsListening(at: now)
        case .triggers:
            let snapshot = readActiveProfile?() ?? ActiveProfileSnapshot(id: nil, name: nil)
            let rev = activeRevision
            let token = activeOwnershipToken
            sendTo(.triggers) { sequence in
                .activeProfileChanged(
                    sequence: sequence,
                    revision: rev,
                    activeProfileID: snapshot.id,
                    activeProfileName: snapshot.name,
                    ownershipToken: token,
                    origin: .snapshot
                )
            }
        case .widgets:
            break
        }
    }

    static func peerDidDisconnect(_ role: ModuleIdentifier) {
        if role == .scripts {
            backlog.moduleStopped()
        }
        if role == .triggers { triggersGone?() }
    }

    /// The Scripts module is connected and ready: drains the held switch atomically once. Ignored unless the
    /// verified Scripts slot is `.running`.
    static func scriptsListening(at now: ContinuousClock.Instant = .now) {
        for (phase, event) in backlog.moduleListening(at: now) {
            sendProfileSwitch(phase, event)
        }
    }

    /// A module quit. Switches made while the Scripts module is gone wait for it to reconnect and send `ready`.
    static func moduleQuit(bundleIdentifier: String) {
        guard let host = Bundle.main.bundleIdentifier, bundleIdentifier == SavedScripts.domain(hostBundleIdentifier: host)
        else {
            return
        }
        backlog.moduleStopped()
    }

    #if DEBUG
        @TaskLocal static var observePhase: (@MainActor @Sendable (ProfileSwitch.Phase) -> Void)?
    #endif

    /// Announces one phase of a switch over the authenticated socket, or holds it while Scripts isn't ready.
    /// The active profile goes to Triggers separately, only for a committed apply (postCommittedActive).
    static func post(_ phase: ProfileSwitch.Phase, _ event: ProfileSwitch) {
        #if DEBUG
            observePhase?(phase)
        #endif
        if backlog.shouldSend(phase, event, at: .now) {
            sendProfileSwitch(phase, event)
        }
    }

    /// Publishes the committed active profile to Triggers, independently of the script hook: the profile when the
    /// apply fully applied, none when only its settings did. A trigger's own apply carries its request ID, so Triggers
    /// tells it from a change you made and takes the correlated reply instead (PRF-019).
    /// attempted names the profile applied, which Triggers needs when only its settings applied (event nil, B-2).
    static func postCommittedActive(_ event: ProfileSwitch?, attempted: UUID? = nil, triggerRequestID: String? = nil) {
        activeRevision += 1
        activeOwnershipToken = UUID()
        let rev = activeRevision
        let token = activeOwnershipToken
        let origin: ActiveProfileOrigin = event == nil
            ? .clearedMixed(requestID: triggerRequestID, attemptedProfileID: attempted)
            : .profileApply(requestID: triggerRequestID)
        sendTo(.triggers) { sequence in
            .activeProfileChanged(
                sequence: sequence,
                revision: rev,
                activeProfileID: event?.profileID,
                activeProfileName: event?.profileName,
                ownershipToken: token,
                origin: origin
            )
        }
    }

    /// Tells every authenticated connected module that Rebrab is quitting, non-blockingly, before `stopAll()`,
    /// publishing the empty enrollment map only after the quit broadcast has been queued (Sol 3 / Opus N-3).
    static func announceQuit() {
        let host = configuredModuleHost
        if let deliverEvent {
            deliverEvent(nil, .hostQuitting(sequence: 0))
            host?.clearEnrollmentAfterQuitBroadcast()
            return
        }
        guard let eventServer else {
            host?.clearEnrollmentAfterQuitBroadcast()
            return
        }
        eventServer.broadcastHostQuitting(onBroadcastQueued: { [weak host] in
            host?.clearEnrollmentAfterQuitBroadcast()
        })
    }

    private static func sendProfileSwitch(_ phase: ProfileSwitch.Phase, _ event: ProfileSwitch) {
        sendTo(.scripts) { sequence in
            .profileSwitch(sequence: sequence, switchID: event.switchID, phase: phase, event: event)
        }
    }

    private static func sendTo(
        _ role: ModuleIdentifier,
        _ makeEvent: @escaping @Sendable (UInt64) -> ModuleHostEvent
    ) {
        if let deliverEvent {
            deliverEvent(role, makeEvent(0))
            return
        }
        eventServer?.send(to: role, makeEvent)
    }
}
