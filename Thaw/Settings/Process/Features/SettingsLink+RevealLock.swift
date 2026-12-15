//
//  SettingsLink+RevealLock.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// The reveal lock's share of the link (MB-SEC-056). The Privacy pane runs in the settings process, but the app owns
/// the one prompt coordinator and the bar, so a switch is changed there: turning a lock on ends the app's grants and
/// closes what it shows at once, and turning one off asks through the app's dialog.
@MainActor
enum RevealLockSettingsLink {
    /// Asked of the app: turn a lock on, or off after asking. Answers whether the switch changed.
    static let set = "revealLock.set"
    /// Asked of the app: put up the one dialog for a preview's Unlock, granting nothing in the app. Answers whether the
    /// person confirmed.
    static let confirm = "revealLock.confirm"
    /// Sent synchronously from app to Settings child over the ordered link whenever app-side
    /// revocation state changes (relock, screen lock, sleep, lock-on, or Zen start).
    static let revoked = "revealLock.revoked"
    /// Sent the same way at every benign relock in the app, with the sections it kept: the settings process ends its
    /// presentations' grants for the rest, as the app's own relock ends them there (06#8).
    static let relocked = "revealLock.relocked"
    /// The app's gate as the settings process follows it (`LinkState`), sent now and at each screening change.
    static let state = "revealLock.state"
    /// A turn-off waits for the person to answer the dialog.
    static let patience: Duration = .seconds(120)

    struct Change: Codable, Equatable {
        var section: MenuBarSectionName
        var on: Bool
    }

    /// The `state` payload. It never grants: the first is a baseline, and a later one only relocks or screens again.
    struct LinkState: Codable, Equatable {
        var epoch: Int
        var securityGeneration: Int
        var screeningRevision: Int

        init(_ gate: RevealGate) {
            // The revision is the observed read: a switch, a grant, a relock and a commit behind a lock all move it.
            screeningRevision = gate.screeningRevision
            epoch = gate.settings.epoch
            securityGeneration = gate.securityGeneration
        }
    }

    static func app(_ appState: AppState) -> SettingsAppFeature {
        let sendRevocation: @MainActor () -> Void = { [weak appState] in
            appState?.settingsProcessHost.send(status: revoked, payload: Data())
        }
        let sendRelock: @MainActor ([MenuBarSectionName]) -> Void = { [weak appState] kept in
            appState?.settingsProcessHost.send(status: relocked, payload: SettingsLinkPayload.encode(kept) ?? Data())
        }
        return app(
            gate: { [weak appState] in appState?.menuBarManager.revealGate },
            sendRevocation: sendRevocation,
            sendRelock: sendRelock
        )
    }

    static func app(
        gate: @escaping @MainActor () -> RevealGate?,
        sendRevocation: (@MainActor () -> Void)? = nil,
        sendRelock: (@MainActor ([MenuBarSectionName]) -> Void)? = nil
    ) -> SettingsAppFeature {
        // Both go out on the one ordered link, so the settings process sees relocks and revocations in the app's order.
        func hook(_ current: RevealGate?) {
            if let sendRevocation { current?.onRevocation = sendRevocation }
            if let sendRelock { current?.onRelock = sendRelock }
        }
        hook(gate())
        return SettingsAppFeature(statuses: [
            state: { gate().flatMap { SettingsLinkPayload.encode(LinkState($0)) } },
        ], requests: [
            confirm: { _ in
                guard let current = gate() else { throw SettingsRequestError.unreadable }
                hook(current)
                return SettingsLinkPayload.encode(await current.confirmUnlockDetails()) ?? Data()
            },
            set: { payload in
                guard let change = SettingsLinkPayload.decode(Change.self, from: payload), let current = gate() else {
                    throw SettingsRequestError.unreadable
                }
                hook(current)
                let changed = await current.change(change.on, change.section)
                return SettingsLinkPayload.encode(changed) ?? Data()
            },
        ])
    }

    static func child(_ appState: AppState) -> SettingsChildFeature {
        child(gate: { [weak appState] in appState?.menuBarManager.revealGate })
    }

    static func child(gate: @escaping @MainActor () -> RevealGate?) -> SettingsChildFeature {
        let follower = RevealLockLinkStateFollower()
        return SettingsChildFeature(
            statuses: [
                state: { payload in
                    guard let current = gate(), let state = SettingsLinkPayload.decode(LinkState.self, from: payload) else { return }
                    follower.follow(state, gate: current)
                },
                revoked: { _ in
                    gate()?.noteAppRevocation()
                },
                // A list it can't read keeps nothing: every preview's Unlock ends.
                relocked: { payload in
                    gate()?.noteAppRelock(keeping: SettingsLinkPayload.decode([MenuBarSectionName].self, from: payload) ?? [])
                },
            ],
            // No app, no word on its relocks: every grant here ends, and an answer still on its way grants nothing (06#8).
            linkClosed: { gate()?.relockAndHide(because: "settings link disconnected") }
        )
    }

    /// From the settings process: has the app's coordinator ask for a preview's Unlock and
    /// return its absolute deadline and revocation identity.
    static func confirmUnlock(remote: SettingsRemote) async -> RevealGate.UnlockConfirmation {
        (try? await remote.request(confirm, true, patience: patience)) ?? .denied
    }

    /// Changes a switch: in the app directly, or from the settings process through the app. This process's lists read
    /// the switches again after.
    static func change(_ on: Bool, _ section: MenuBarSectionName, gate: RevealGate, remote: SettingsRemote? = .current) async -> Bool {
        guard let remote else { return await gate.change(on, section) }
        let changed: Bool = (try? await remote.request(set, Change(section: section, on: on), patience: patience)) ?? false
        gate.noteSettingsChanged()
        return changed
    }
}

extension RevealGate {
    /// Turns a lock on, or off after asking through the one dialog. Answers whether the switch changed.
    func change(_ on: Bool, _ section: MenuBarSectionName) async -> Bool {
        if on {
            guard evaluator.canAuthenticate() else { return false }
            setLock(true, section)
            return true
        }
        guard await mayTurnOff() else { return false }
        setLock(false, section)
        return true
    }
}

/// The settings process's side of `RevealLockSettingsLink.state` (06#1, 06#3). Its own lists read the saved layout record,
/// which the app writes before it tells anyone, so the app's word that screening changed is what makes them read again.
@MainActor
final class RevealLockLinkStateFollower {
    private var baseline: RevealLockSettingsLink.LinkState?

    /// The first state is the baseline and only has the lists read again. A later one whose lock epoch or security
    /// generation moved relocks this process; one whose revision alone moved has its lists read again. None grants.
    func follow(_ state: RevealLockSettingsLink.LinkState, gate: RevealGate) {
        defer { baseline = state }
        if let last = baseline, state.epoch != last.epoch || state.securityGeneration != last.securityGeneration {
            gate.relockAndHide(because: "the app's reveal lock changed")
        } else if state.screeningRevision != baseline?.screeningRevision {
            gate.noteSettingsChanged()
        }
    }
}
