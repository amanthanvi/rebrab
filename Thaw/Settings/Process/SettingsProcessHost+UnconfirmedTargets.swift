//
//  SettingsProcessHost+UnconfirmedTargets.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation

extension SettingsProcessHost {
    /// A settings process ended: a current one drains before it is let go, and every generation settles its
    /// pending targets by its exit status.
    func ended(generation ended: Int, status: Int32) {
        let wasUnconfirmed = unconfirmedGenerations.removeValue(forKey: ended)
        if ended == generation, child != nil {
            diagLog.info("The settings process ended with status \(Int(status))")
            beginRetire(generation: ended)
        }
        handleGenerationEnd(wasUnconfirmed: wasUnconfirmed, status: status)
    }

    /// Routes a message by the endpoint and generation it came on. Only the current live link confirms its
    /// generation; a retired or replaced generation's frame never resolves another generation's pending targets.
    func receive(_ message: SettingsLinkMessage, from endpoint: SettingsLinkEndpoint, generation from: Int) {
        if from == retiringGeneration, endpoint === retiringLink {
            receiveDraining(message)
            return
        }
        guard isCurrentLiveLink(endpoint, generation: from) else { return }
        confirmGeneration(from, from: message)
        if !endpoint.acceptsRequests {
            receiveDraining(message)
            return
        }
        receiveActive(message, from: endpoint, generation: from)
    }

    /// Settles a settings child generation when it exits.
    ///
    /// A refusal (`EX_NOPERM`) opens the generation's pending targets in the app; any other exit status drops them.
    /// Nothing moves to another generation.
    ///
    /// Known limits:
    /// - A double display can happen when two overlapping generations receive the same target and
    ///   the older generation's exit 77 is handled before the newer one confirms that pane.
    /// - A transient parent-authentication refusal keeps Settings in the app for the rest of the launch.
    /// - An older generation's pending target is not carried to a newer child; the latest request wins.
    func handleGenerationEnd(
        wasUnconfirmed: [String]?,
        status: Int32
    ) {
        guard status == EX_NOPERM else { return }
        childAuthRefusedThisLaunch = true
        if let wasUnconfirmed {
            openInAppResolving(wasUnconfirmed)
        }
    }

    /// Confirms the current generation upon its first received message and resolves any named pane
    /// across every generation's pending list so a late exit 77 from an older generation does not
    /// reopen a pane a newer child already shows.
    func confirmGeneration(_ sourceGeneration: Int, from message: SettingsLinkMessage) {
        unconfirmedGenerations.removeValue(forKey: sourceGeneration)
        switch message {
        case let .pageChanged(pane), let .openInApp(pane, _, _):
            resolveTarget(pane)
        default:
            break
        }
    }

    func recordPendingTarget(_ target: String, for targetGeneration: Int) {
        guard unconfirmedGenerations[targetGeneration]?.contains(target) != true else { return }
        unconfirmedGenerations[targetGeneration, default: []].append(target)
    }

    func resolveTarget(_ target: String) {
        for key in unconfirmedGenerations.keys {
            unconfirmedGenerations[key]?.removeAll { $0 == target }
        }
    }

    func openInAppResolving(_ targets: [String]) {
        guard !targets.isEmpty else { return }
        for target in targets { resolveTarget(target) }
        diagLog.warning("Settings child refused parent authentication; opening in app")
        for target in targets { app.openInApp(target) }
    }
}
