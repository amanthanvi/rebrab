//
//  ProfileApplyCoordinator.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Observation
import ThawModuleKit

nonisolated struct ProfileApplyRequest: Equatable, Sendable {
    let attemptID: UUID
    let profileID: UUID
    let origin: ProfileApplyOrigin

    func result(
        settings: ProfileApplyResult.Settings = .untouched,
        layout: ProfileApplyResult.LayoutVerdict,
        backupURL: URL? = nil
    ) -> ProfileApplyResult {
        ProfileApplyResult(attemptID: attemptID, profileID: profileID, origin: origin, settings: settings, layout: layout, backupURL: backupURL)
    }
}

/// Owns the lifetime of profile attempts. An attempt doing preflight leaves the running apply
/// alone until admission succeeds. A newer admitted attempt can supersede it.
@MainActor
@Observable
final class ProfileApplyCoordinator {
    /// The notice remains available after its caller or the HUD has gone away.
    struct Notice: Codable, Equatable, Sendable {
        let attemptID: UUID
        let profileID: UUID
        let profileName: String
        let message: String
        let canApplyAgain: Bool
    }

    private(set) var notice: Notice?
    @ObservationIgnored private var releaseNoticeBackup: (@MainActor () async -> Void)?

    let episodes = ProfileApplyEpisodes()
    var settingsOwnership: ProfileSettingsOwnership?
    private struct ReadableRetry {
        let key: ProfileApplyEpisode.Key
        let result: ProfileApplyResult
        /// How many attempts had been admitted when it was queued (B1).
        let admissions: UInt64
        let start: () -> Bool
        let discard: () -> Void
        let expiry: Task<Void, Never>?
    }

    /// An automatic admission made while a retry waited, for the rule a retry checks before it starts (B1).
    private struct Admission {
        let sequence: UInt64
        let profileID: UUID
    }

    @ObservationIgnored private var retries: [ReadableRetry] = []
    @ObservationIgnored private var admissions: UInt64 = 0
    @ObservationIgnored private var admittedWhileWaiting: [Admission] = []
    /// How long a trigger's retry waits: the window Triggers itself waits for its answer (B-1).
    @ObservationIgnored var triggerRetryWindow: Duration = .seconds(TriggerProfileWindow.seconds)

    func pendingRetry(for key: ProfileApplyEpisode.Key) -> ProfileApplyResult? {
        retries.first { $0.key == key }?.result
    }

    func retryAfterNextReadableSettle(
        _ key: ProfileApplyEpisode.Key, result: ProfileApplyResult, start: @escaping () -> Bool, discard: @escaping () -> Void
    ) {
        discardReadableRetries { $0.source == key.source }
        // Triggers stops waiting for this request after its window, so the retry goes then too, with its superseded reply.
        let expiry: Task<Void, Never>? = key.source == .trigger ? Task { [weak self, window = triggerRetryWindow] in
            try? await Task.sleep(for: window)
            guard !Task.isCancelled else { return }
            self?.discardReadableRetries { $0 == key }
        } : nil
        retries.append(ReadableRetry(key: key, result: result, admissions: admissions, start: start, discard: discard, expiry: expiry))
    }

    /// Consume before starting so another settle cannot enqueue the same retry. One that a newer admission overrides
    /// goes as if discarded (B1).
    @discardableResult
    func retryAtReadableSettle() -> Bool {
        guard task == nil else { return false }
        defer { forgetAdmissionsNoRetryNeeds() }
        while !retries.isEmpty {
            let retry = retries.removeFirst()
            retry.expiry?.cancel()
            if !isOverridden(retry), episodes.isWaitingForReadableSettle(retry.key), retry.start() { return true }
            if episodes.state(for: retry.key) != nil { episodes.end(retry.key.source) }
            dropPromise(of: retry)
            retry.discard()
        }
        return false
    }

    func discardReadableRetries(replying: Bool = true, where matches: (ProfileApplyEpisode.Key) -> Bool = { _ in true }) {
        let discarded = retries.filter { matches($0.key) }
        retries.removeAll { matches($0.key) }
        forgetAdmissionsNoRetryNeeds()
        for retry in discarded {
            retry.expiry?.cancel()
            if episodes.state(for: retry.key) != nil { episodes.end(retry.key.source) }
            dropPromise(of: retry)
            if replying { retry.discard() }
        }
    }

    /// Whether another profile admitted since the retry was queued overrides it (B1): it does for a retry whose
    /// condition doesn't end when another profile takes over. A Focus's or a trigger's retry keeps its own condition
    /// (A-B1); a Space's or a display's ends with its place. A manual pick has already discarded every retry.
    private func isOverridden(_ retry: ReadableRetry) -> Bool {
        Self.yieldsToAnotherProfile(retry.key.source) && admittedWhileWaiting.contains { admission in
            admission.sequence > retry.admissions && admission.profileID != retry.key.profileID
        }
    }

    static func yieldsToAnotherProfile(_ source: ProfileApplyEpisode.Source) -> Bool {
        switch source {
        case .settle, .spacing, .startup, .focusRestore: true
        case .focus, .trigger, .space, .display: false
        }
    }

    private func forgetAdmissionsNoRetryNeeds() {
        guard let oldest = retries.map(\.admissions).min() else { return admittedWhileWaiting.removeAll() }
        admittedWhileWaiting.removeAll { $0.sequence <= oldest }
    }

    /// A retry that won't come takes its promise out of the notice it left (N3).
    private func dropPromise(of retry: ReadableRetry) {
        var result = retry.result
        guard result.retryPending else { return }
        result.retryPending = false
        if let message = result.notice { reviseNotice(for: result.attemptID, message: message) }
    }

    /// Triggers disconnected or was stopped: its waiting retries go without a reply, since the reply is a URL that would
    /// open the module again (B-1). Its own wait for them ends at the same window.
    func discardTriggerRetriesSilently() {
        discardReadableRetries(replying: false) { $0.source == .trigger }
    }

    /// An attempt still in its checks stops. One already admitted runs to completion and reports its real outcome, as
    /// an apply did before PRF-019, so a condition ending mid-apply never leaves a silent mixed state (A-S2).
    func endCondition(_ source: ProfileApplyEpisode.Source) {
        episodes.end(source)
        discardReadableRetries { $0.source == source }
        if case let .automatic(key)? = checking?.request.origin, key.source == source { checking?.task.cancel() }
    }

    func task(for origin: ProfileApplyOrigin) -> Task<ProfileApplyResult, Never>? {
        [checking, admitted].compactMap { $0 }.first { $0.request.origin == origin }?.task
    }

    private struct Attempt {
        let request: ProfileApplyRequest
        let sequence: UInt64
        let task: Task<ProfileApplyResult, Never>
    }

    private var checking: Attempt?
    private var admitted: Attempt?
    private var nextSequence: UInt64 = 0
    private var noticeSequence: UInt64 = 0

    /// A startup fallback must yield even to an attempt that finished while the Focus read was pending.
    var hasStarted: Bool { nextSequence > 0 }

    var task: Task<ProfileApplyResult, Never>? { checking?.task ?? admitted?.task }
    var pendingProfileID: UUID? { (checking ?? admitted)?.request.profileID }
    var admittedProfileID: UUID? { admitted?.request.profileID }

    func start(
        for request: ProfileApplyRequest,
        perform: @escaping @MainActor (ProfileApplyRequest) async -> ProfileApplyResult
    ) -> Task<ProfileApplyResult, Never> {
        checking?.task.cancel()
        let task = Task { [weak self] in
            let result = await perform(request)
            self?.finish(request)
            return result
        }
        nextSequence += 1
        checking = Attempt(request: request, sequence: nextSequence, task: task)
        return task
    }

    /// Call after every admission check, including the before-apply backup, has passed.
    func admit(_ request: ProfileApplyRequest) -> Bool {
        guard !Task.isCancelled, checking?.request == request else { return false }
        admitted?.task.cancel()
        admitted = checking
        checking = nil
        noteAdmission(request)
        return true
    }

    /// A manual pick ends every waiting retry now, each with its superseded reply (B1). An automatic admission is kept
    /// for the retries it may override, which check it when they would start.
    private func noteAdmission(_ request: ProfileApplyRequest) {
        admissions += 1
        guard case .automatic = request.origin else { return discardReadableRetries() }
        guard !retries.isEmpty else { return }
        admittedWhileWaiting.append(Admission(sequence: admissions, profileID: request.profileID))
    }

    /// A commit can reach Triggers just before the original switch finishes publishing its
    /// notice. It may then be undone, but a newer preflight or admission takes precedence.
    func allowsRestore(_ owner: TriggerProfileOwner?) -> Bool {
        guard let owner else { return true }
        guard checking == nil else { return false }
        guard let admitted else { return true }
        return episodes.triggerTag(for: admitted.request.origin) == owner.request.uuidString
    }

    func ownsEffects(_ request: ProfileApplyRequest) -> Bool {
        admitted?.request == request
    }

    /// An automatic recovery yields even to a newer pick of the same profile, including one still in preflight.
    func mayRecover(_ request: ProfileApplyRequest) -> Bool {
        !Task.isCancelled && ownsEffects(request) && admitted?.sequence == nextSequence
    }

    func ownsPreflight(_ request: ProfileApplyRequest) -> Bool {
        checking?.request == request
    }

    /// Transfers the lease before suspending. An older result can release only the lease it brought.
    func updateNotice(
        for attemptID: UUID, notice next: Notice?, releaseBackup: (@MainActor () async -> Void)? = nil
    ) async {
        guard let attempt = [checking, admitted].compactMap({ $0 }).first(where: { $0.request.attemptID == attemptID }),
              !Task.isCancelled, attempt.sequence >= noticeSequence
        else {
            await releaseBackup?()
            return
        }
        noticeSequence = attempt.sequence
        let releasePrevious = releaseNoticeBackup
        notice = next
        releaseNoticeBackup = next == nil ? nil : releaseBackup
        await releasePrevious?()
        if next == nil { await releaseBackup?() }
    }

    /// Rewrites attemptID's notice, keeping the lease it holds (a promised retry that won't come after all).
    func reviseNotice(for attemptID: UUID, message: String) {
        guard let current = notice, current.attemptID == attemptID, current.message != message else { return }
        notice = Notice(
            attemptID: current.attemptID,
            profileID: current.profileID,
            profileName: current.profileName,
            message: message,
            canApplyAgain: current.canApplyAgain
        )
    }

    /// The Settings process displays the app's notice without taking ownership of its lease.
    func mirrorNotice(_ notice: Notice?) {
        self.notice = notice
    }

    /// The matching notice owns the lease, even after the task that produced it finished.
    func dismissNotice(for attemptID: UUID) async {
        guard notice?.attemptID == attemptID else { return }
        let release = releaseNoticeBackup
        releaseNoticeBackup = nil
        notice = nil
        await release?()
    }

    /// Repair stops work from both a pending and an admitted attempt before entering its own lane. Returns whether it
    /// stopped one that wasn't stopped already (#473).
    @discardableResult
    func cancel() -> Bool {
        let running = [checking, admitted].contains { $0.map { !$0.task.isCancelled } ?? false }
        checking?.task.cancel()
        admitted?.task.cancel()
        return running
    }

    private func finish(_ request: ProfileApplyRequest) {
        if checking?.request == request { checking = nil }
        if admitted?.request == request { admitted = nil }
    }
}
