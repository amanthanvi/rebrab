//
//  ModuleHost+Tracking.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

extension ModuleHost {
    // MARK: Refresh & Frozen Active-Slot Projection (Amendment 5)

    private struct RefreshCandidate {
        let url: URL
        let manifest: ModuleManifest?
        let verdict: ModuleLaunchVerdict
        let effectiveID: String?
        let priority: Int
    }

    /// Discovers bundles, updates `installed` without displacing any active non-idle slot,
    /// triggers stop/handover only when an active `launching`/`running` bundle departs disk,
    /// and rebuilds the derived `modules` projection.
    func applyRefresh() {
        let ownTeamID = environment.ownTeamID()
        let rawURLs = environment.listBundles()
            .sorted { Self.rawFilePath(of: $0) < Self.rawFilePath(of: $1) }
        let activeOwnerByPath = activeSlotOwnersByPath()
        var nextWithheld: Set<String> = []
        let candidates = rawURLs.compactMap { url in
            classifyRefreshCandidate(
                url: url,
                ownTeamID: ownTeamID,
                activeOwnerByPath: activeOwnerByPath,
                withheld: &nextWithheld
            )
        }
        withheldPaths = nextWithheld
        let previousInstalled = installed
        commitRefreshCatalog(from: candidates)
        advanceGenerationsForMovedIdleBundles(previous: previousInstalled)
        loadEnabledIfNeeded()

        let listedPaths = Set(rawURLs.map(Self.rawFilePath(of:)))
        for identifier in Set(slots.keys).union(installed.keys).sorted() {
            reconcileSlotAfterRefresh(identifier: identifier, listedPaths: listedPaths)
        }
        syncDerivedState()
    }

    func refreshIfPathWithheld(_ frozenURL: URL) {
        guard hostPhase == .active, withheldPaths.contains(Self.rawFilePath(of: frozenURL)) else { return }
        applyRefresh()
    }

    private func activeSlotOwnersByPath() -> [String: String] {
        var owners: [String: String] = [:]
        for (identifier, record) in slots {
            if let frozenURL = record.slot.activeCanonicalURL {
                owners[Self.rawFilePath(of: frozenURL)] = identifier
            }
        }
        return owners
    }

    private func classifyRefreshCandidate(
        url: URL,
        ownTeamID: String?,
        activeOwnerByPath: [String: String],
        withheld: inout Set<String>
    ) -> RefreshCandidate? {
        let manifest = environment.readInfo(url).flatMap(ModuleManifest.init(infoDictionary:))
        let verdict = ModuleLaunchRules.verdict(
            manifest: manifest,
            moduleTeamID: environment.teamID(url),
            ownTeamID: ownTeamID
        )
        let path = Self.rawFilePath(of: url)
        if let activeID = activeOwnerByPath[path] {
            // Amendment 5: active non-idle slot owns this path. Never admit an in-place manifest
            // change at `U` as another role `Y`; only keep priority 3 when unchanged & launchable.
            if verdict == .launch, manifest?.identifier == activeID {
                return RefreshCandidate(url: url, manifest: manifest, verdict: .launch, effectiveID: activeID, priority: 3)
            }
            if manifest?.identifier == activeID {
                return RefreshCandidate(url: url, manifest: manifest, verdict: verdict, effectiveID: activeID, priority: 0)
            }
            withheld.insert(path)
            return nil
        }
        let effectiveID = manifest?.identifier
        let existingURL = effectiveID.flatMap { installed[$0]?.canonicalURL }
        let priority: Int = if verdict == .launch, let existingURL, Self.sameCanonicalPlace(existingURL, url) {
            2
        } else if verdict == .launch {
            1
        } else {
            0
        }
        return RefreshCandidate(url: url, manifest: manifest, verdict: verdict, effectiveID: effectiveID, priority: priority)
    }

    private func commitRefreshCatalog(from candidates: [RefreshCandidate]) {
        var chosenByID: [String: RefreshCandidate] = [:]
        var nameless: [URL: Module] = [:]
        for candidate in candidates {
            if let id = candidate.effectiveID {
                if let current = chosenByID[id], current.priority >= candidate.priority { continue }
                chosenByID[id] = candidate
            } else {
                let state: State = candidate.verdict == .launch ? .idle : .refused(candidate.verdict)
                nameless[candidate.url] = Module(manifest: nil, verdict: candidate.verdict, state: state)
            }
        }
        var nextInstalled: [String: InstalledBundle] = [:]
        for (id, candidate) in chosenByID {
            if let manifest = candidate.manifest, manifest.identifier == id {
                let revision: UInt64 = if let previous = installed[id],
                                          Self.sameCanonicalPlace(previous.canonicalURL, candidate.url),
                                          previous.manifest == manifest,
                                          previous.verdict == candidate.verdict
                {
                    previous.revision
                } else {
                    nextCatalogRevision()
                }
                nextInstalled[id] = InstalledBundle(
                    canonicalURL: candidate.url,
                    manifest: manifest,
                    verdict: candidate.verdict,
                    revision: revision
                )
            } else {
                let state: State = candidate.verdict == .launch ? .idle : .refused(candidate.verdict)
                nameless[candidate.url] = Module(manifest: candidate.manifest, verdict: candidate.verdict, state: state)
            }
        }
        installed = nextInstalled
        unidentifiedBundles = nameless
    }

    private func reconcileSlotAfterRefresh(identifier: String, listedPaths: Set<String>) {
        let diskBundle = installed[identifier]
        guard var record = slots[identifier] else {
            if let diskBundle {
                let outcome: IdleOutcome = diskBundle.verdict == .launch ? .initial : .refused(diskBundle.verdict)
                slots[identifier] = SlotRecord(slot: .idle(outcome: outcome, restartTask: nil, notice: nil), roleGeneration: nextGeneration(), crashes: [])
            }
            return
        }
        switch record.slot {
        case let .idle(outcome, restartTask, notice):
            reconcileIdleSlot(identifier: identifier, record: &record, outcome: outcome, restartTask: restartTask, notice: notice, diskBundle: diskBundle)
        case var .launching(attempt):
            attempt.diskChanged = hasDiskBundleChanged(for: identifier, frozenURL: attempt.canonicalURL, frozenManifest: attempt.manifest)
            record.slot = .launching(attempt)
            slots[identifier] = record
            if !listedPaths.contains(Self.rawFilePath(of: attempt.canonicalURL)) {
                transition(identifier, on: .stopRequested(reason: diskBundle?.verdict == .launch ? .bundleReplaced : .bundleRemoved))
            }
        case var .running(running):
            if !listedPaths.contains(Self.rawFilePath(of: running.instance.canonicalURL)) {
                transition(identifier, on: .stopRequested(reason: diskBundle?.verdict == .launch ? .bundleReplaced : .bundleRemoved))
                return
            }
            running.diskChanged = hasDiskBundleChanged(for: identifier, frozenURL: running.instance.canonicalURL, frozenManifest: running.instance.manifest)
            if !running.diskChanged, case .reopenRefused = running.notice { running.notice = nil }
            record.slot = .running(running)
            slots[identifier] = record
        case var .stopping(stopping):
            stopping.diskChanged = hasDiskBundleChanged(for: identifier, frozenURL: stopping.instance.canonicalURL, frozenManifest: stopping.instance.manifest)
            record.slot = .stopping(stopping)
            slots[identifier] = record
        case var .stopUnresolved(unresolved):
            unresolved.diskChanged = hasDiskBundleChanged(for: identifier, frozenURL: unresolved.instance.canonicalURL, frozenManifest: unresolved.instance.manifest)
            record.slot = .stopUnresolved(unresolved)
            slots[identifier] = record
        }
    }

    private func reconcileIdleSlot(
        identifier: String,
        record: inout SlotRecord,
        outcome: IdleOutcome,
        restartTask: Task<Void, Never>?,
        notice: SlotNotice?,
        diskBundle: InstalledBundle?
    ) {
        guard let diskBundle else {
            restartTask?.cancel()
            slots.removeValue(forKey: identifier)
            return
        }
        if diskBundle.verdict == .launch {
            if case .refused = outcome {
                record.slot = .idle(outcome: .initial, restartTask: nil, notice: nil)
            } else {
                record.slot = .idle(outcome: outcome, restartTask: restartTask, notice: notice)
            }
        } else {
            restartTask?.cancel()
            record.slot = .idle(outcome: .refused(diskBundle.verdict), restartTask: nil, notice: nil)
        }
        slots[identifier] = record
    }

    func hasDiskBundleChanged(for identifier: String, frozenURL: URL, frozenManifest: ModuleManifest) -> Bool {
        guard let disk = installed[identifier] else { return true }
        return !Self.sameCanonicalPlace(disk.canonicalURL, frozenURL)
            || disk.verdict != .launch
            || disk.manifest != frozenManifest
    }

    /// Recomputes `modules` strictly from `slots` + `installed` + `unidentifiedBundles`, syncs Scripts backlog,
    /// and publishes the peer enrollment snapshot (frozen once host quit draining begins).
    func syncDerivedState() {
        var nextModules: [URL: Module] = unidentifiedBundles
        for identifier in Set(slots.keys).union(installed.keys) {
            guard let projected = projectedModuleEntry(for: identifier) else { continue }
            nextModules[projected.url] = projected.module
        }
        updateModulesCache(nextModules)
        updateScriptsBacklog()
        syncEnrollmentSnapshot()
    }

    private func projectedModuleEntry(for identifier: String) -> (url: URL, module: Module)? {
        let disk = installed[identifier]
        guard let record = slots[identifier] else {
            guard let disk else { return nil }
            let state: State = disk.verdict == .launch ? .idle : .refused(disk.verdict)
            return (disk.canonicalURL, Module(manifest: disk.manifest, verdict: disk.verdict, state: state))
        }
        let verdict = disk?.verdict ?? .launch
        switch record.slot {
        case let .idle(outcome, _, notice):
            guard let disk else { return nil }
            return (disk.canonicalURL, Module(manifest: disk.manifest, verdict: disk.verdict, state: stateForIdleOutcome(outcome), notice: notice))
        case let .launching(attempt):
            let state: State = attempt.timedOutForCallers ? .idle : (attempt.cancelRequested ? stateForIdleOutcome(attempt.cancelOutcome) : .idle)
            let notice: SlotNotice? = attempt.timedOutForCallers ? .stillStarting : nil
            return (attempt.canonicalURL, Module(manifest: attempt.manifest, verdict: verdict, state: state, notice: notice, diskBundleChanged: attempt.diskChanged))
        case let .running(running):
            return (running.instance.canonicalURL, Module(manifest: running.instance.manifest, verdict: verdict, state: .running(running.instance.identity.pid), notice: running.notice, diskBundleChanged: running.diskChanged))
        case let .stopping(stopping):
            let state: State = stopping.showUnresolvedWhileStopping ? .stopUnresolved(stopping.instance.identity) : stateForIdleOutcome(stopping.exitOutcome)
            return (stopping.instance.canonicalURL, Module(manifest: stopping.instance.manifest, verdict: verdict, state: state, notice: nil, diskBundleChanged: stopping.diskChanged))
        case let .stopUnresolved(unresolved):
            return (unresolved.instance.canonicalURL, Module(manifest: unresolved.instance.manifest, verdict: verdict, state: .stopUnresolved(unresolved.instance.identity), notice: nil, diskBundleChanged: unresolved.diskChanged))
        }
    }

    private func stateForIdleOutcome(_ outcome: IdleOutcome) -> State {
        switch outcome {
        case .initial: .idle
        case .stopped: .stopped
        case .restarting: .restarting
        case let .refused(verdict): .refused(verdict)
        case .gaveUp: .gaveUp
        case .launchFailed: .launchFailed
        }
    }

    /// Snapshot mirrored to the Settings process (one entry per identifier, frozen manifest on active slots).
    var mirroredModules: [URL: Module] { modules }

    // MARK: Scripts Readiness & Backlog (Ruling 10)

    func applyScriptsBacklog(_ enabled: Bool) {
        guard lastScriptsBacklogEnabled != enabled else { return }
        lastScriptsBacklogEnabled = enabled
        environment.setScriptsEnabled(enabled)
    }

    /// Keeps Scripts backlog and readiness gate aligned with the single slot:
    /// enabled-only buffering works at startup, while readiness/draining require verified `.running` (Sol B6, Carbon 3).
    /// The verified instance's `ready` can't arrive earlier: authentication waits for its launch to settle.
    func updateScriptsBacklog() {
        applyScriptsBacklog(desiredScriptsBacklogEnabled())
        let running = isVerifiedScriptsRunning()
        if lastScriptsRunning != running {
            lastScriptsRunning = running
            environment.setScriptsRunning(running)
        }
    }

    private func isVerifiedScriptsRunning() -> Bool {
        guard hostPhase == .active else { return false }
        let scriptsID = ModuleIdentifier.scripts.rawValue
        guard isEnabled(scriptsID), case .running = slots[scriptsID]?.slot else { return false }
        return true
    }

    private func desiredScriptsBacklogEnabled() -> Bool {
        if hostPhase != .active { return false }
        let scriptsID = ModuleIdentifier.scripts.rawValue
        if case .running = slots[scriptsID]?.slot {
            return isEnabled(scriptsID)
        }
        guard let disk = installed[scriptsID], disk.verdict == .launch else { return false }
        if case .stopUnresolved = slots[scriptsID]?.slot { return false }
        if case .idle(.refused, _, _) = slots[scriptsID]?.slot { return false }
        return isEnabled(scriptsID)
    }

    // MARK: Identity & Lookup Helpers

    /// Resolves `identifier` against active slots' frozen URL first (Amendment 5), then installed/mirrored catalog.
    func url(ofModule identifier: String) -> URL? {
        if let activeURL = slots[identifier]?.slot.activeCanonicalURL { return activeURL }
        if let diskURL = installed[identifier]?.canonicalURL { return diskURL }
        if remote() != nil {
            return modules.first { $0.value.manifest?.identifier == identifier }?.key
        }
        return nil
    }

    /// Resolves the frozen identifier for `url` (active slot's canonicalURL first, then installed catalog).
    func resolveIdentifier(for url: URL) -> String? {
        let targetPath = Self.rawFilePath(of: url)
        for (identifier, record) in slots {
            if let frozen = record.slot.activeCanonicalURL, Self.rawFilePath(of: frozen) == targetPath {
                return identifier
            }
        }
        if let match = installed.first(where: { Self.rawFilePath(of: $0.value.canonicalURL) == targetPath }) {
            return match.key
        }
        return modules[url]?.manifest?.identifier
    }

    /// Returns the identifier of ANY slot currently holding `identity` across launching/running/stopping/stopUnresolved.
    func ownsIdentityInAnySlot(_ identity: ProcessIdentity) -> String? {
        for (identifier, record) in slots where record.slot.activeInstance?.identity == identity {
            return identifier
        }
        return nil
    }

    func slotIdentifier(owning identity: ProcessIdentity) -> String? {
        ownsIdentityInAnySlot(identity)
    }

    func allOwnedIdentities() -> Set<ProcessIdentity> {
        Set(slots.values.compactMap { $0.slot.activeInstance?.identity })
    }

    func runningInstance(for identifier: String) -> OwnedInstance? {
        guard case let .running(running) = slots[identifier]?.slot else { return nil }
        return running.instance
    }

    func runningInstance(at url: URL) -> OwnedInstance? {
        guard let identifier = resolveIdentifier(for: url) else { return nil }
        return runningInstance(for: identifier)
    }
}
