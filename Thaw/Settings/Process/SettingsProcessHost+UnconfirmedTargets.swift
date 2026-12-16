//
//  SettingsProcessHost+UnconfirmedTargets.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation

extension SettingsProcessHost {
    struct UnconfirmedGeneration {
        var targets: [String]
    }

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

    /// Notes that the host app presented `pane` directly, resolving any pending handoff for it.
    func didPresentInApp(pane: String) {
        resolveTarget(pane)
    }

    /// Settles a settings child generation when it exits.
    ///
    /// A refusal (`EX_NOPERM`) always sets `childAuthRefusedThisLaunch` on exit status alone and
    /// opens every target still in that generation's pending list in the app at once. Any other
    /// exit status drops that generation's pending list without latching or reopening. No target,
    /// refusal, or pending list moves between generations, and nothing is forwarded to a newer
    /// child on an older generation's behalf.
    ///
    /// Known limits:
    /// - A double display can happen when two overlapping generations receive the same target and
    ///   the older generation's exit 77 is handled before the newer one confirms that pane.
    /// - A transient parent-authentication refusal keeps Settings in the app for the rest of the launch.
    /// - An older generation's pending target is not carried to a newer child; the latest request wins.
    func handleGenerationEnd(
        wasUnconfirmed: UnconfirmedGeneration?,
        status: Int32
    ) {
        guard status == EX_NOPERM else { return }
        childAuthRefusedThisLaunch = true
        if let wasUnconfirmed {
            openInAppResolving(wasUnconfirmed.targets)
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
        var entry = unconfirmedGenerations[targetGeneration] ?? UnconfirmedGeneration(targets: [])
        if !entry.targets.contains(target) {
            entry.targets.append(target)
        }
        unconfirmedGenerations[targetGeneration] = entry
    }

    func resolveTarget(_ target: String) {
        for key in unconfirmedGenerations.keys {
            unconfirmedGenerations[key]?.targets.removeAll { $0 == target }
        }
    }

    func openInAppResolving(_ targets: [String]) {
        let unique = Self.orderedUnique(targets)
        guard !unique.isEmpty else { return }
        for target in unique { resolveTarget(target) }
        diagLog.warning("Settings child refused parent authentication; opening in app")
        for target in unique { app.openInApp(target) }
    }

    static func orderedUnique(_ targets: [String]) -> [String] {
        var seen = Set<String>()
        return targets.filter { seen.insert($0).inserted }
    }
}
