//
//  TriggerProfileRestore.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

/// A single switch back while the module's authenticated connection is still open.
public struct TriggerQuitRestore: Sendable {
    public let url: URL
    public let wire: TriggerPauseWire
}

public extension TriggersManager {
    /// Only maintenance on the confirmed session's own profile preserves it. A snapshot, a
    /// manual pick of that same profile, or another profile's maintenance cannot create an owner.
    func profileReapplied(_ id: UUID?, attempted: UUID) {
        guard let engine, engine.pause?.session != nil, !engine.awaitingProfileReport,
              var held = engine.profile, !held.overridden, held.applied == attempted,
              id == nil || id == attempted, engine.hasRestoreAuthority else {
            profileDidChange(to: id, attempted: attempted)
            return
        }
        engine.currentProfileID = id
        held.settingsOnly = id == nil
        engine.profile = held
        engine.onChange?()
    }

    /// Freeze all sources and outstanding work. Retain only a fully confirmed, still-active
    /// switch, bound to the original socket and the host's latest selection. Never reload it.
    func stopForQuit(on bridge: TriggersHostEventBridge) -> TriggerQuitRestore? {
        defer { stop(restoringProfile: false) }
        guard !bridge.isHostQuitting, let wire = currentWire, let engine, engine.canAct, engine.pause?.acknowledged == true,
              !engine.awaitingProfileReport, engine.hasRestoreAuthority, let held = engine.profile, held.restores,
              let back = held.restoreTo, back != held.applied, engine.profileOverrideOwner == held.owner,
              engine.hasKnownCondition(held.owner), engine.currentProfileID == held.applied,
              let proof = bridge.profileOwner, proof.activeID == held.applied, held.confirmingRequest == proof.request
        else { return nil }
        guard let url = actionURL(ThawCommands.restoreOnQuit(back, owner: proof.request, request: UUID())) else { return nil }
        return TriggerQuitRestore(url: url, wire: wire)
    }
}
