//
//  ProfileSync.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Observation

nonisolated enum ProfileSyncAction: Codable {
    case connect(SyncFolder)
    case disconnect
    case automatic(Bool)
    case check
    case share(review: UUID)
    case receive(review: UUID, author: UUID)
    case restore(UUID)
}

/// Only this summary crosses the Settings link. A decision references the exact comparison the app made.
nonisolated struct ProfileSyncStatus: Codable, Equatable {
    enum State: String, Codable {
        case off, ready, checking, current, review, conflict, restored
        case offline, invalid, duplicate, changed, backup, partial, busy
    }

    struct Choice: Codable, Equatable, Identifiable {
        let id: UUID
        let date: Date
        let additions: [String]
        let updates: [String]
        let preferencesChanged: Bool
    }

    var state = State.off
    var folder: String?
    var automatic = false
    var review: UUID?
    var localNames = [String]()
    var choices = [Choice]()
    var recovery: UUID?
    var lastChecked: Date?
}

@MainActor
@Observable
final class ProfileSync {
    private struct Enrollment: Codable {
        let folder: SyncFolder
        var author = UUID()
        var automatic = false
        var accepted: Data?
        var acceptedSetup: Data?
        var counters: [String: Int] = [:]
    }

    private struct Review {
        let id = UUID()
        let local: ProfileSyncSetup
        let peers: [SyncRevision]
    }

    private let local: ProfileSyncLocal
    private let defaults: UserDefaults
    private let key = Defaults.Key.profileSync.rawValue
    private let recoveryKey = Defaults.Key.profileSyncRecovery.rawValue
    @ObservationIgnored private var enrollment: Enrollment?
    @ObservationIgnored private var review: Review?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var operationID: UUID?
    private(set) var status = ProfileSyncStatus()

    init(manager: ProfileManager, settings: AppSettings, defaults: UserDefaults = Defaults.store) {
        local = ProfileSyncLocal(manager: manager, settings: settings)
        self.defaults = defaults
    }

    deinit {
        loop?.cancel()
        operation?.cancel()
    }

    /// Only the host starts the worker. An unconfigured Mac neither polls nor resolves a folder bookmark.
    func start() {
        status.recovery = defaults.string(forKey: recoveryKey).flatMap(UUID.init(uuidString:))
        guard let data = defaults.data(forKey: key), let saved = try? JSONDecoder().decode(Enrollment.self, from: data) else { return }
        enrollment = saved
        status.folder = saved.folder.name
        status.automatic = saved.automatic
        status.state = .ready
        schedule()
    }

    func mirror(_ value: ProfileSyncStatus) {
        status = value
    }

    private func schedule() {
        loop?.cancel()
        loop = nil
        guard status.automatic else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(120)) } catch { return }
                guard let self, self.status.automatic else { return }
                if ProfilesFeature.isOnInDefaults, self.status.review == nil {
                    await self.perform(.check)
                }
            }
        }
    }

    /// Reset Settings and Disconnect immediately invalidate outstanding reads, even when a provider stalls.
    func disconnect() {
        operation?.cancel()
        operationID = nil
        operation = nil
        defaults.removeObject(forKey: key)
        enrollment = nil
        review = nil
        status = ProfileSyncStatus(recovery: status.recovery)
        schedule()
    }

    func perform(_ action: ProfileSyncAction) async {
        if case .disconnect = action {
            disconnect()
            return
        }
        guard operation == nil, !Task.isCancelled else { return }
        let id = UUID()
        operationID = id
        let task = Task { await execute(action, id: id) }
        operation = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func execute(_ action: ProfileSyncAction, id: UUID) async {
        defer { finish(id) }
        do {
            try Task.checkCancellation()
            switch action {
            case .disconnect: return
            case let .connect(folder):
                try await connect(folder)
            case let .automatic(enabled):
                try setAutomatic(enabled)
            case .check:
                try await check()
            case let .share(token):
                try await decide(token, use: nil)
            case let .receive(token, author):
                try await decide(token, use: author)
            case let .restore(id):
                try restore(id)
            }
        } catch {
            guard !Task.isCancelled else { return }
            reset(failure(error))
        }
    }

    private func finish(_ id: UUID) {
        guard id == operationID else { return }
        operation = nil
        operationID = nil
        if Task.isCancelled { reset(enrollment == nil ? .off : .ready) }
    }

    private func connect(_ folder: SyncFolder) async throws {
        guard enrollment == nil, folder.bookmark.count <= 256 * 1024 else { throw SyncFailure.invalid }
        try save(Enrollment(folder: folder))
        try await check()
    }

    private func setAutomatic(_ enabled: Bool) throws {
        guard var connection = enrollment else { return }
        connection.automatic = enabled
        try save(connection)
        schedule()
    }

    private func save(_ connection: Enrollment) throws {
        let data = try JSONEncoder().encode(connection)
        defaults.set(data, forKey: key)
        enrollment = connection
        status.folder = connection.folder.name
        status.automatic = connection.automatic
    }

    private func check() async throws {
        guard let connection = enrollment else { return }
        reset(.checking)
        let peers = try await connection.folder.revisions()
        try Task.checkCancellation()
        let snapshot = try local.snapshot()
        let heads = SyncRevision.current(in: peers)
        // A missing provider file is not permission to republish stale local data.
        guard connection.counters.isEmpty || heads.contains(where: { $0.includes(connection.counters) }) else {
            throw SyncFailure.offline
        }
        if heads.count == 1, let head = heads.first {
            if head.setup == snapshot {
                try accept(head, on: connection)
                return
            }
            if connection.automatic, try head.fingerprint() == connection.accepted {
                try await publish(snapshot, after: peers, on: connection)
                return
            }
        }
        try present(snapshot, peers: peers, connection: connection)
    }

    private func present(_ setup: ProfileSyncSetup, peers: [SyncRevision], connection: Enrollment) throws {
        let heads = SyncRevision.current(in: peers)
        let current = Dictionary(uniqueKeysWithValues: setup.profiles.map { ($0.name, $0) })
        let compared = Review(local: setup, peers: peers)
        let divergence = try connection.accepted != nil && heads.first?.fingerprint() != connection.accepted
            && setup.fingerprint() != connection.acceptedSetup
        reset(heads.count > 1 || divergence ? .conflict : .review)
        review = compared
        status.review = compared.id
        status.localNames = setup.profiles.map(\.name)
        status.lastChecked = Date()
        status.choices = heads.map { head in
            ProfileSyncStatus.Choice(
                id: head.author,
                date: head.date,
                additions: head.setup.profiles.filter { current[$0.name] == nil }.map(\.name),
                updates: head.setup.profiles.filter { current[$0.name] != nil && current[$0.name] != $0 }.map(\.name),
                preferencesChanged: setup.settings != head.setup.settings
            )
        }
    }

    private func decide(_ token: UUID, use author: UUID?) async throws {
        guard let connection = enrollment, let reviewed = review, reviewed.id == token,
              try local.snapshot() == reviewed.local else { throw SyncFailure.changed }
        reset(.checking)
        guard let author else {
            try await publish(reviewed.local, after: reviewed.peers, on: connection)
            return
        }
        let peers = try await connection.folder.revisions(expecting: reviewed.peers)
        try Task.checkCancellation()
        let heads = SyncRevision.current(in: peers)
        guard let chosen = heads.first(where: { $0.author == author }),
              try local.snapshot() == reviewed.local else { throw SyncFailure.changed }
        try apply(chosen.setup, over: reviewed.local)
        let merged = try local.snapshot()
        if heads.count == 1, merged == chosen.setup {
            try accept(chosen, on: connection)
        } else {
            // Keep local-only profiles. Sharing them or resolving two remote branches is a separate choice.
            try present(merged, peers: peers, connection: connection)
        }
    }

    private func publish(_ snapshot: ProfileSyncSetup, after peers: [SyncRevision], on connection: Enrollment) async throws {
        let revision = try SyncRevision.next(author: connection.author, setup: snapshot, after: peers)
        let updated = try await connection.folder.revisions(publishing: revision, expecting: peers)
        try Task.checkCancellation()
        let current = try local.snapshot()
        guard current == snapshot, SyncRevision.current(in: updated) == [revision] else {
            try present(current, peers: updated, connection: connection)
            return
        }
        try accept(revision, on: connection)
    }

    private func accept(_ revision: SyncRevision, on connection: Enrollment) throws {
        var saved = connection
        saved.accepted = try revision.fingerprint()
        saved.acceptedSetup = try revision.setup.fingerprint()
        saved.counters = revision.counters
        try save(saved)
        reset(.current)
        status.lastChecked = Date()
    }
}

private extension ProfileSync {
    func apply(_ setup: ProfileSyncSetup, over snapshot: ProfileSyncSetup, restoring: Bool = false) throws {
        let previous = status.recovery
        do {
            try local.apply(setup, over: snapshot) {
                let recovery = try local.saveRecovery(snapshot)
                if restoring { try setAutomatic(false) }
                useRecovery(recovery.author)
            }
        } catch {
            // An import can still fail before the first atomic write. Keep the old handle only if nothing
            // changed. After a partial write or an unreadable result we need the fresh, verified preimage.
            if status.recovery != previous, (try? local.snapshot()) == snapshot {
                useRecovery(previous)
                if error as? SyncFailure == .partial { throw SyncFailure.offline }
            }
            throw error
        }
    }

    func useRecovery(_ id: UUID?) {
        defaults.set(id?.uuidString, forKey: recoveryKey)
        status.recovery = id
    }

    func restore(_ id: UUID) throws {
        guard status.recovery == id else { throw SyncFailure.changed }
        let saved = try local.restorePoint(id)
        try apply(saved.setup, over: local.snapshot(), restoring: true)
        reset(.restored)
    }

    func reset(_ state: ProfileSyncStatus.State) {
        status.state = state
        review = nil
        status.review = nil
        status.localNames = []
        status.choices = []
    }

    func failure(_ error: Error) -> ProfileSyncStatus.State {
        switch error as? SyncFailure {
        case .invalid: .invalid
        case .duplicate: .duplicate
        case .changed: .changed
        case .backup: .backup
        case .busy: .busy
        case .partial: .partial
        case .offline, nil: .offline
        }
    }
}
