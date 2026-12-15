//
//  PrivacyApprovalsCoordinator.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Observation

/// Owns the pending request and last confirmed approvals for the Privacy pane.
@MainActor
@Observable
final class PrivacyApprovalsCoordinator {
    typealias Link = ApprovalsSettingsLink

    enum Phase: Equatable {
        case idle
        case loading
        case editing
        case refreshing
    }

    private(set) var phase: Phase = .idle
    private(set) var unconfirmed: [Unconfirmed] = []
    private(set) var unavailable = false
    var errorMessage: String? { requestError ?? refusalMessage }
    private(set) var activeRequestRevision: UInt64 = 0
    private(set) var banner: Banner?
    /// The action being sent, for its own progress label; nil while only reading.
    private(set) var pendingEdit: Link.Edit?

    private var requestError: String?
    private var refusalMessage: String?
    /// Whether the action being sent is a Remove of a row the pane didn't list when it was sent (#416).
    private var sentForUnlistedRow = false
    private var hasSnapshot: Bool
    private var needsRefresh = false
    // Notices coalesce until the next snapshot starts. Later notices require another snapshot.
    private var snapshotIsDirty = false
    private var sessionStarted = false
    private var paneVisible = false
    /// Counts the pane's appearances, so a reply to an action from an earlier one shows no banner.
    private var appearance: UInt64 = 0
    @ObservationIgnored private var request: Task<Void, Never>?
    @ObservationIgnored private let isDetached: Bool
    @ObservationIgnored private let patience: Duration
    @ObservationIgnored private let remote: () -> SettingsRemote?
    @ObservationIgnored private let install: (Link.Snapshot) -> Void
    @ObservationIgnored private let editInApp: @MainActor (Link.Edit) throws -> Link.Outcome
    @ObservationIgnored private let readInApp: @MainActor () -> Link.Snapshot
    @ObservationIgnored private let isListed: @MainActor (Data) -> Bool

    init(
        isDetached: Bool,
        patience: Duration = SettingsRequestError.patience,
        remote: @escaping () -> SettingsRemote? = { .current },
        editInApp: @escaping @MainActor (Link.Edit) throws -> Link.Outcome = { try Link.editInApp($0) },
        readInApp: @escaping @MainActor () -> Link.Snapshot = { Link.appSnapshot() },
        isListed: @escaping @MainActor (Data) -> Bool = { _ in true },
        install: @escaping (Link.Snapshot) -> Void
    ) {
        self.isDetached = isDetached
        self.patience = patience
        self.remote = remote
        self.editInApp = editInApp
        self.readInApp = readInApp
        self.install = install
        self.isListed = isListed
        hasSnapshot = !isDetached
    }

    var canEdit: Bool { phase == .idle && hasSnapshot && !needsRefresh && !snapshotIsDirty && !unavailable }

    var canRefresh: Bool { canStartRefresh && !snapshotIsDirty }

    /// End needs only the live app and no edit already being sent: not a snapshot, a confirmed switch or rows (#415).
    var canEnd: Bool { phase != .editing && (!isDetached || sessionStarted) && !unavailable }

    /// Whether any action's result is still unconfirmed, for Refresh and the recovery line outside the list.
    var hasAnyUnconfirmed: Bool { !unconfirmed.isEmpty }

    private var canStartRefresh: Bool { phase == .idle && (!isDetached || sessionStarted) && !unavailable }

    func sessionDidStart() {
        sessionStarted = true
        loadIfNeeded()
    }

    func paneDidAppear() {
        paneVisible = true
        appearance += 1
        loadIfNeeded()
    }

    func paneDidDisappear() {
        paneVisible = false
        banner = nil
        guard phase == .loading || phase == .refreshing else { return }
        snapshotIsDirty = true
        activeRequestRevision += 1
        request?.cancel()
        phase = .idle
    }

    private func loadIfNeeded() {
        guard isDetached, paneVisible, canStartRefresh, !hasSnapshot || snapshotIsDirty else { return }
        beginSnapshot()
    }

    func reload() {
        guard isDetached else { return }
        snapshotIsDirty = true
        loadIfNeeded()
    }

    func refresh() {
        guard canRefresh else { return }
        refusalMessage = nil
        if isDetached {
            beginSnapshot()
        } else {
            adopt(readInApp())
            needsRefresh = false
            requestError = nil
        }
    }

    private func beginSnapshot() {
        begin(hasSnapshot ? .refreshing : .loading, edit: nil)
        snapshotIsDirty = false
    }

    @discardableResult
    func submit(_ edit: Link.Edit) -> Bool {
        guard canEdit else { return false }
        return send(edit)
    }

    /// Ends Menu Bar Access. A detached read in flight is cancelled first, and read again once End has settled.
    @discardableResult
    func end() -> Bool {
        guard canEnd else { return false }
        if isDetached, phase == .loading || phase == .refreshing {
            snapshotIsDirty = true
            request?.cancel()
        }
        return send(.endAccess)
    }

    private func send(_ edit: Link.Edit) -> Bool {
        sentForUnlistedRow = if case let .remove(bundleID) = edit { !isListed(Data(bundleID.utf8)) } else { false }
        refusalMessage = nil
        requestError = nil
        banner = nil
        if isDetached {
            begin(.editing, edit: edit)
            return true
        }
        let seen = appearance
        do {
            return accept(try editInApp(edit), edit: edit, appearance: seen)
        } catch is Link.UncertainEdit {
            // The app acted on part of it: the same uncertainty a lost detached reply gets.
            markUnconfirmed(edit)
            return false
        } catch Link.EditError.notListed {
            // Thrown in the app; the settings process gets it as a refusal. Both settle the same way.
            return accept(.refused(.notListed), edit: edit, appearance: seen)
        } catch {
            requestError = error.localizedDescription
            return false
        }
    }

    func showError(_ message: String) {
        refusalMessage = nil
        requestError = message
    }

    private func begin(_ phase: Phase, edit: Link.Edit?) {
        let previous = request
        activeRequestRevision += 1
        let revision = activeRequestRevision
        let seen = appearance
        self.phase = phase
        pendingEdit = edit
        requestError = nil
        request = Task { [weak self] in
            // The slot is free only once the request before it has retired.
            await previous?.value
            guard let self, self.ownsRequest(revision), !Task.isCancelled else { return }
            await self.run(edit, revision: revision, appearance: seen)
        }
    }

    /// The same fence protects publishing a reply and releasing its request slot.
    func ownsRequest(_ revision: UInt64) -> Bool {
        activeRequestRevision == revision
    }

    private func run(_ edit: Link.Edit?, revision: UInt64, appearance seen: UInt64) async {
        defer {
            if ownsRequest(revision) {
                phase = .idle
                pendingEdit = nil
                request = nil
                if snapshotIsDirty { loadIfNeeded() }
            }
        }
        do {
            guard let remote = remote() else { throw SettingsRequestError.disconnected }
            if let edit {
                let outcome = try await Link.requestEdit(edit, through: remote, patience: patience)
                guard ownsRequest(revision), !Task.isCancelled else { return }
                _ = accept(outcome, edit: edit, appearance: seen)
            } else {
                let snapshot: Link.Snapshot = try await remote.request(Link.snapshot, Link.SnapshotRequest(), patience: patience)
                guard ownsRequest(revision), !Task.isCancelled else { return }
                adopt(snapshot)
                hasSnapshot = true
                needsRefresh = false
                requestError = nil
            }
        } catch {
            guard ownsRequest(revision), !Task.isCancelled else { return }
            if let edit {
                markUnconfirmed(edit)
            } else {
                // Block edits until reconciliation. Keep a pending notice separate from this failure.
                needsRefresh = true
            }
            unavailable = (error as? SettingsRequestError) == .disconnected
            requestError = error.localizedDescription
        }
    }

    private func accept(_ outcome: Link.Outcome, edit: Link.Edit, appearance seen: UInt64) -> Bool {
        switch outcome {
        case let .committed(snapshot):
            adopt(snapshot)
            let target = Unconfirmed(edit).target
            unconfirmed.removeAll { $0.target == target }
            requestError = nil
            // The banner belongs to the appearance that sent the action.
            if paneVisible, seen == appearance {
                switch edit {
                case .setSwitch(on: false): banner = .switchedOff
                case .endAccess: banner = .accessEnded
                // The app took away what was left without a row to remove: its grant or orphan pins (#425).
                case .remove where sentForUnlistedRow: banner = .unlistedAccessEnded
                case .add, .remove, .setSwitch(on: true): break
                }
            }
            return true
        case let .refused(reason):
            requestError = nil
            refusalMessage = reason.localizedDescription
            // The app refused a Remove because its row is gone and nothing of its family is left: that is the Remove's end
            // state, so the row is settled and the list is read again (#416). The refusal line stays.
            if reason == .notListed, case .remove = edit {
                let target = Unconfirmed(edit).target
                unconfirmed.removeAll { $0.target == target }
                if isDetached {
                    snapshotIsDirty = true
                } else {
                    adopt(readInApp())
                    needsRefresh = false
                }
            }
            return false
        case .unconfirmed:
            markUnconfirmed(edit)
            return false
        }
    }

    /// Installs the app's projection. One that shows the switch on ends an Off banner.
    private func adopt(_ snapshot: Link.Snapshot) {
        install(snapshot)
        if snapshot.isEnabled, banner == .switchedOff { banner = nil }
    }

    private func markUnconfirmed(_ edit: Link.Edit) {
        let status = Unconfirmed(edit)
        unconfirmed.removeAll { $0.target == status.target }
        unconfirmed.append(status)
        needsRefresh = true
        requestError = nil
    }
}
