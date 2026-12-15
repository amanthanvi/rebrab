//
//  ProfileSwitchRunner.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

/// Runs the scripts for each authenticated profile switch: the global pair wraps the profile pair,
/// after-switch scripts wait for before-switch ones still running, a newer `.willApply` cancels
/// only the pre-hooks of a superseded switch whose `.didApply` never arrived, and `.didApply` runs
/// only for a prior accepted `.willApply` with the same `switchID`.
@MainActor
public final class ProfileSwitchRunner {
    public typealias Run = @MainActor (HookScript?, HookRunner.Context) async -> Void

    static let maxTrackedSwitchIDs = 64

    private let configuration: @MainActor () -> HookConfiguration
    private let run: Run
    /// Pre-hook tasks of the switch currently awaiting `.didApply`; cancelled when a newer
    /// `.willApply` supersedes it before `.didApply` arrives. Once `.didApply` is accepted, both
    /// the switch's pre-hook and post-hook are retained uncancelled so every accepted pair runs
    /// in order even during a burst of matched pairs (Sol B4 / Opus B-2).
    private var cancellablePreTasks: [Task<Void, Never>] = []
    private var currentSwitchPreTask: Task<Void, Never>?
    private var lastAcceptedPostTask: Task<Void, Never>?
    /// Bounded LRU of accepted `.willApply` switchIDs (oldest first).
    private var acceptedSwitchIDs: [UUID] = []
    /// Bounded LRU of `.didApply` switchIDs already executed (oldest first).
    private var completedDidApplySwitchIDs: [UUID] = []
    /// The switchID currently in flight; superseded switches ignore late `.didApply`.
    private var activeSwitchID: UUID?
    private var triggerHooks: [UUID: Task<Void, Never>] = [:]

    /// A trigger's queued or running hooks expire with its epoch. A manual switch may be in the
    /// same serial task chain and must be allowed to continue.
    public func cancelTriggerHooks() {
        for task in triggerHooks.values { task.cancel() }
        triggerHooks.removeAll()
    }

    public init(configuration: @escaping @MainActor () -> HookConfiguration, run: @escaping Run) {
        self.configuration = configuration
        self.run = run
    }

    /// Starts the scripts for one authenticated event and returns their task.
    /// Duplicate phases, orphan `.didApply`, and superseded `.didApply` are ignored safely.
    @discardableResult
    public func handle(_ phase: ProfileSwitch.Phase, _ event: ProfileSwitch) -> Task<Void, Never> {
        guard let predecessor = acceptPhase(phase, event: event) else {
            return Task {}
        }
        let queued = configuration()
        let scopes: [HookScope] = phase == .willApply ? [.global, .profile] : [.profile, .global]
        let hookPhase: HookPhase = phase == .willApply ? .pre : .post
        let run = run
        let configuration = configuration
        let job = UUID()
        let task = Task { @MainActor [weak self] in
            defer { self?.triggerHooks[job] = nil }
            await predecessor?.value
            for scope in scopes {
                guard !Task.isCancelled else { return }
                // A queued hook needs permission both when the event arrives and just before it spawns.
                guard
                    let scheduled = Self.hook(in: queued, phase: hookPhase, scope: scope, profileID: event.profileID),
                    scheduled.isEnabled,
                    let hook = Self.hook(in: configuration(), phase: hookPhase, scope: scope, profileID: event.profileID),
                    hook.isEnabled, hook.path == scheduled.path, hook.selection == scheduled.selection
                else {
                    continue
                }
                await run(hook, HookRunner.Context(
                    phase: hookPhase,
                    scope: scope,
                    profileID: event.profileID,
                    profileName: event.profileName,
                    previousProfileID: event.previousProfileID,
                    previousProfileName: event.previousProfileName
                ))
            }
        }
        if event.triggerEpoch != nil { triggerHooks[job] = task }
        if phase == .willApply {
            cancellablePreTasks.append(task)
            currentSwitchPreTask = task
        } else {
            lastAcceptedPostTask = task
        }
        return task
    }

    private func acceptPhase(_ phase: ProfileSwitch.Phase, event: ProfileSwitch) -> Task<Void, Never>?? {
        switch phase {
        case .willApply:
            guard !acceptedSwitchIDs.contains(event.switchID) else { return nil }
            record(&acceptedSwitchIDs, id: event.switchID)
            activeSwitchID = event.switchID
            cancellablePreTasks.forEach { $0.cancel() }
            cancellablePreTasks = []
            currentSwitchPreTask = nil
            return .some(lastAcceptedPostTask)
        case .didApply:
            guard activeSwitchID == event.switchID,
                  acceptedSwitchIDs.contains(event.switchID),
                  !completedDidApplySwitchIDs.contains(event.switchID)
            else { return nil }
            record(&completedDidApplySwitchIDs, id: event.switchID)
            // Opus B-2: once `.didApply` is accepted, this switch is complete so its pre-hook must not be cancelled by a later `.willApply`.
            cancellablePreTasks = []
            return .some(currentSwitchPreTask ?? lastAcceptedPostTask)
        }
    }

    private func record(_ list: inout [UUID], id: UUID) {
        list.append(id)
        if list.count > Self.maxTrackedSwitchIDs {
            list.removeFirst(list.count - Self.maxTrackedSwitchIDs)
        }
    }

    private static func hook(in configuration: HookConfiguration, phase: HookPhase, scope: HookScope, profileID: UUID) -> HookScript? {
        switch (phase, scope) {
        case (.pre, .global): configuration.globalPreHook
        case (.post, .global): configuration.globalPostHook
        case (.pre, .profile): configuration.profileHooks[profileID]?.preHook
        case (.post, .profile): configuration.profileHooks[profileID]?.postHook
        }
    }
}
