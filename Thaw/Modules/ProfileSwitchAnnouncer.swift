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
    static weak var triggerMenuBar: MenuBarManager?
    private static var triggers: TriggerPauseHost?
    private static let triggerControls = TriggerControlHost()

    static var triggerActions: [TriggerRunChoice] {
        let choices = triggerControls.choices
        guard let triggers, acceptsTrigger(triggers.wire.epoch) else { return [] }
        return choices
    }

    /// Dispatch only a row still offered by the authenticated module. The module
    /// independently checks its current settings and the age of the command.
    static func runTrigger(_ choice: TriggerRunChoice) -> Bool {
        guard triggerMenuBar?.isZenModeActive == false, !ScreenLock.isLocked else { return false }
        return triggers?.run(choice) == true
    }

    private static var eventServer: ModuleEventServer?
    private static weak var configuredModuleHost: ModuleHost?
    private static var readActiveProfile: (@MainActor () -> ActiveProfileSnapshot)?
    private static var activeRevision: UInt64 = 0
    private static var activeOwnershipToken = UUID()
    private static var triggerOwner: TriggerProfileOwner?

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
            },
            triggerChannel: .init(
                ready: { connectTriggers($0) },
                receive: { peer, line in
                    guard triggers?.wire.connectionID == peer.connectionID else { return }
                    triggers?.receive(line)
                }
            )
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
        if role == .triggers { closeTriggers() }
    }

    static func stopEventServer() {
        if triggers != nil { closeTriggers() }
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
        if role == .triggers { closeTriggers() }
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
    static func postCommittedActive(_ event: ProfileSwitch?, attempted: UUID? = nil, triggerRequestID: String? = nil, maintenance: Bool = false) {
        let origin: ActiveProfileOrigin
        if maintenance, triggerRequestID == nil, let attempted {
            origin = .maintenance(attemptedProfileID: attempted)
        } else if event == nil {
            origin = .clearedMixed(requestID: triggerRequestID, attemptedProfileID: attempted)
        } else {
            origin = .profileApply(requestID: triggerRequestID)
        }
        postSelection(.init(id: event?.profileID, name: event?.profileName), origin: origin)
    }

    /// Creation, deletion, undo and launch adoption can change the selection without an apply.
    static func postSelection(_ profile: ActiveProfileSnapshot, origin: ActiveProfileOrigin) {
        activeRevision += 1
        activeOwnershipToken = UUID()
        triggerOwner = TriggerProfileOwner(previous: triggerOwner, activeID: profile.id, token: activeOwnershipToken, origin: origin)
        let rev = activeRevision
        let token = activeOwnershipToken
        sendTo(.triggers) { sequence in
            .activeProfileChanged(
                sequence: sequence,
                revision: rev,
                activeProfileID: profile.id,
                activeProfileName: profile.name,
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
        if let epoch = event.triggerEpoch, !acceptsTrigger(epoch) { return }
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

extension ProfileSwitchAnnouncer {
    private static var triggersBundle: String? {
        Bundle.main.bundleIdentifier.map { $0 + ModuleLaunchEnvironment.moduleBundleSeparator + ModuleIdentifier.triggers.rawValue }
    }

    private static func connectTriggers(_ peer: ModuleEventServer.TriggerPeer?) {
        if triggers != nil { closeTriggers() }
        guard let peer, let eventServer, eventServer.isCurrentTrigger(peer), let sender = triggersBundle,
              let host = AnchoredTeam.ownHostIncarnation(), let triggerMenuBar,
              let wire = TriggerPauseWire(role: .triggers, incarnation: peer.incarnation, host: host, connectionID: peer.connectionID, epoch: UUID())
        else { return }
        triggers = TriggerPauseHost(
            sender: sender,
            pid: peer.pid,
            wire: wire,
            zen: triggerMenuBar.isZenModeActive,
            isCurrent: { [weak eventServer] in eventServer?.isCurrentTrigger(peer) == true },
            send: { [weak eventServer] in eventServer?.sendPause(to: peer, encode: $0) },
            controls: triggerControls,
            disconnect: { [weak eventServer] in eventServer?.disconnectTrigger(peer) }
        )
    }

    private static func closeTriggers() {
        triggerOwner = nil
        if let triggers {
            triggers.close()
            invalidateTriggerHooks()
        }
        triggers = nil
        triggersGone?()
    }

    private static func invalidateTriggerHooks() {
        sendTo(.scripts) { .invalidateTriggerHooks(sequence: $0) }
    }

    static func zenChanged(in manager: MenuBarManager) {
        guard manager === triggerMenuBar, let triggers else { return }
        triggers.setZen(manager.isZenModeActive)
        if manager.isZenModeActive {
            triggersGone?()
            invalidateTriggerHooks()
        }
    }

    static func acceptsTrigger(_ epoch: UUID) -> Bool {
        triggerMenuBar?.isZenModeActive == false && triggers?.accepts(epoch) == true
    }

    /// The previous request identifies a committed switch. The returned token binds this
    /// admission to one selection, even when the user picks the same profile during preflight.
    static func restoreOwner(for request: UUID) -> TriggerProfileOwner? {
        guard let triggerOwner, triggerOwner.request == request,
              let snapshot = readActiveProfile?(), snapshot.id == triggerOwner.activeID else { return nil }
        return triggerOwner
    }

    static var triggerConnectionID: UUID? { triggers?.wire.connectionID }

    /// This is an additional check after the existing sender approval. A missing or malformed
    /// stamp from Triggers must never fall through to a manual action.
    static func triggerAdmission(_ route: SettingsURIRoute, url: URL, sender: SettingsURISender) -> TriggerPauseHost.Admission? {
        guard sender.bundleIdentifier == triggersBundle else { return .init() }
        switch route {
        case .revealItem, .releaseItem, .revealSection, .releaseSection, .launcher(.applyProfile, _):
            guard triggerMenuBar?.isZenModeActive == false, SettingsURIHandler.isBuiltInTrustedSender(sender) else { return nil }
            return triggers?.admit(route, url: url, process: sender.replyAddress.processIdentifier)
        default: return .init()
        }
    }

    static func didDispatchTrigger(_ admission: TriggerPauseHost.Admission) {
        if admission.hold != nil { triggers?.didDispatch(admission) }
    }
}
