//
//  ProfileApplyEpisode.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// A single automatic condition. Its one readable-settle retry is consumed before the retry is enqueued.
nonisolated struct ProfileApplyEpisode: Equatable, Sendable {
    enum Source: String, Codable, Sendable {
        case focus
        case focusRestore
        case space
        case display
        case trigger
        case startup
        case settle
        case spacing
    }

    struct Key: Hashable, Codable, Sendable {
        let profileID: UUID
        let source: Source
        let conditionGeneration: UUID
    }

    enum Start: Equatable, Sendable {
        case condition
        case readableSettle
    }

    enum State: Equatable, Sendable {
        case ready
        case running(attemptID: UUID, isRetry: Bool)
        case waitingForReadableSettle
        case finished(ProfileApplyResult)
    }

    let key: Key
    private(set) var state: State = .ready

    /// An automatic attempt the bar refused as unreadable waits for one readable settle: before its backup, when it
    /// changed nothing, or in the lane, where the drawn check asks no app and only a bar known to be hidden refuses (B2).
    static func waitsForReadableSettle(_ result: ProfileApplyResult) -> Bool {
        switch result.layout {
        case .refused(.barUnreadableBeforeBackup): !result.settings.wereApplied
        case .refused(.barUnreadableInLane): true
        default: false
        }
    }

    mutating func begin(_ attemptID: UUID, from start: Start) -> Bool {
        switch (state, start) {
        case (.ready, .condition): state = .running(attemptID: attemptID, isRetry: false)
        case (.waitingForReadableSettle, .readableSettle): state = .running(attemptID: attemptID, isRetry: true)
        default: return false
        }
        return true
    }

    /// A superseded task may answer its waiter, but it cannot settle another request or condition.
    @discardableResult
    mutating func finish(_ result: ProfileApplyResult) -> Bool {
        guard result.profileID == key.profileID, result.origin == .automatic(key),
              case let .running(attemptID, isRetry) = state, result.attemptID == attemptID
        else { return false }
        if !isRetry, Self.waitsForReadableSettle(result) {
            state = .waitingForReadableSettle
        } else {
            state = .finished(result)
        }
        return true
    }
}

/// Remembers the condition each automatic source last announced. Repeated signals for the
/// same condition reuse the generation until the source explicitly ends or changes it.
@MainActor
final class ProfileApplyEpisodes {
    private struct Current {
        let condition: String
        var episode: ProfileApplyEpisode
    }

    private var current: [ProfileApplyEpisode.Source: Current] = [:]
    private var triggerRequests: [(key: ProfileApplyEpisode.Key, requestID: String)] = []

    func key(
        for profileID: UUID, source: ProfileApplyEpisode.Source, condition: String, generation: UUID? = nil
    ) -> ProfileApplyEpisode.Key {
        if let previous = current[source], previous.condition == condition, previous.episode.key.profileID == profileID,
           generation == nil || previous.episode.key.conditionGeneration == generation
        {
            return previous.episode.key
        }
        let key = ProfileApplyEpisode.Key(profileID: profileID, source: source, conditionGeneration: generation ?? UUID())
        current[source] = Current(condition: condition, episode: ProfileApplyEpisode(key: key))
        return key
    }

    @discardableResult
    func register(_ key: ProfileApplyEpisode.Key, triggerRequestID: String? = nil) -> Bool {
        let sameCondition = current[key.source]?.episode.key == key
        if let triggerRequestID, key.source == .trigger {
            if let previous = triggerRequests.first(where: { $0.key.conditionGeneration == key.conditionGeneration }) {
                return sameCondition && previous.key == key && previous.requestID == triggerRequestID
            }
            triggerRequests.append((key, triggerRequestID))
            if triggerRequests.count > 64 { triggerRequests.removeFirst() }
        }
        if !sameCondition {
            current[key.source] = Current(condition: key.source.rawValue, episode: ProfileApplyEpisode(key: key))
        }
        return true
    }

    /// The tag for an attempt's committed active-profile event: the trigger request that registered its episode. Never nil
    /// for a trigger's attempt, since Triggers reads an untagged commit as a change you made; nil for any other.
    func triggerTag(for origin: ProfileApplyOrigin) -> String? {
        guard case let .automatic(key) = origin, key.source == .trigger else { return nil }
        return triggerRequests.last { $0.key == key }?.requestID ?? key.conditionGeneration.uuidString
    }

    func begin(_ request: ProfileApplyRequest, from start: ProfileApplyEpisode.Start) -> Bool {
        guard case let .automatic(key) = request.origin, current[key.source]?.episode.key == key else { return false }
        return current[key.source]?.episode.begin(request.attemptID, from: start) == true
    }

    @discardableResult
    func finish(_ result: ProfileApplyResult) -> Bool {
        guard case let .automatic(key) = result.origin, current[key.source]?.episode.key == key else { return false }
        return current[key.source]?.episode.finish(result) == true
    }

    func state(for key: ProfileApplyEpisode.Key) -> ProfileApplyEpisode.State? {
        guard let episode = current[key.source]?.episode, episode.key == key else { return nil }
        return episode.state
    }

    func condition(from source: ProfileApplyEpisode.Source) -> (profileID: UUID, condition: String)? {
        current[source].map { ($0.episode.key.profileID, $0.condition) }
    }

    func hasCondition(from source: ProfileApplyEpisode.Source) -> Bool {
        current[source] != nil
    }

    func isWaitingForReadableSettle(_ key: ProfileApplyEpisode.Key) -> Bool {
        guard let episode = current[key.source]?.episode, episode.key == key else { return false }
        return episode.state == .waitingForReadableSettle
    }

    func end(_ source: ProfileApplyEpisode.Source) {
        current[source] = nil
    }
}
