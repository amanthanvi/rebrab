//
//  ProfileApplyEpisodeTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

struct ProfileApplyEpisodeTests {
    private let key = ProfileApplyEpisode.Key(profileID: UUID(), source: .focus, conditionGeneration: UUID())

    @Test("A trigger generation belongs to one request ID and does not replay after a newer condition")
    @MainActor
    func triggerReplaysMustMatchTheirRequest() {
        let episodes = ProfileApplyEpisodes()
        let key = ProfileApplyEpisode.Key(profileID: UUID(), source: .trigger, conditionGeneration: UUID())
        let next = ProfileApplyEpisode.Key(profileID: UUID(), source: .trigger, conditionGeneration: UUID())
        #expect(episodes.register(key, triggerRequestID: "first"))
        #expect(episodes.register(key, triggerRequestID: "first"))
        #expect(!episodes.register(key, triggerRequestID: "different"))
        #expect(episodes.register(next, triggerRequestID: "new"))
        #expect(!episodes.register(key, triggerRequestID: "first"))
    }

    @Test("An unreadable bar permits only one retry at the next readable settle")
    func unreadableBackupGetsOneReadableRetry() {
        var episode = ProfileApplyEpisode(key: key)
        let first = UUID(), retry = UUID()
        let started = episode.begin(first, from: .condition)
        let finished = episode.finish(result(first, .refused(.barUnreadableBeforeBackup)))
        #expect(started && finished)
        #expect(episode.state == .waitingForReadableSettle)
        let repeatedCondition = episode.begin(UUID(), from: .condition)
        let queuedRetry = episode.begin(retry, from: .readableSettle)
        let duplicateRetry = episode.begin(UUID(), from: .readableSettle)
        #expect(!repeatedCondition && queuedRetry && !duplicateRetry)
        let retryFinished = episode.finish(result(retry, .refused(.barUnreadableBeforeBackup)))
        let laterSettle = episode.begin(UUID(), from: .readableSettle)
        #expect(retryFinished && !laterSettle)
    }

    @Test("A failed save or a loss after settings applied closes the episode")
    func onlyUnreadablePreflightCanWaitForSettle() {
        let saveFailure = result(UUID(), .refused(.backupUnavailable))
        let afterSettings = result(UUID(), .refused(.barUnreadableBeforeBackup), settings: .applied(notchWarnings: []))
        for refusal in [saveFailure, afterSettings] {
            var episode = ProfileApplyEpisode(key: key)
            let started = episode.begin(refusal.attemptID, from: .condition)
            let finished = episode.finish(refusal)
            #expect(started && finished)
            #expect(episode.state == .finished(refusal))
            let queuedRetry = episode.begin(UUID(), from: .readableSettle)
            #expect(!queuedRetry)
        }
    }

    @Test("An attempt from an earlier condition cannot change this episode")
    func rejectsStaleAndMismatchedReplies() {
        var episode = ProfileApplyEpisode(key: key)
        let attempt = UUID()
        let started = episode.begin(attempt, from: .condition)
        #expect(started)
        let older = ProfileApplyEpisode.Key(profileID: key.profileID, source: key.source, conditionGeneration: UUID())
        let reply = ProfileApplyResult(
            attemptID: attempt, profileID: key.profileID, origin: .automatic(older),
            settings: .untouched, layout: .refused(.barUnreadableBeforeBackup), backupURL: nil
        )
        let wrongEpisode = episode.finish(reply)
        let wrongAttempt = episode.finish(result(UUID(), .applied(limits: [])))
        #expect(!wrongEpisode && !wrongAttempt)
        #expect(episode.state == .running(attemptID: attempt, isRetry: false))
        let finished = episode.finish(result(attempt, .applied(limits: [])))
        #expect(finished)
    }

    @Test("An unverified or refused layout cannot mark a profile fully applied")
    func onlyConfirmedLayoutsCanBecomeActive() {
        let settings = ProfileApplyResult.Settings.applied(notchWarnings: [])
        #expect(!result(UUID(), .unverified(limits: [.manualVisible]), settings: settings).fullyApplied)
        #expect(!result(UUID(), .refused(.layoutRefused), settings: settings).fullyApplied)
        #expect(!result(UUID(), .applied(limits: [])).fullyApplied)
        #expect(result(UUID(), .notRequested, settings: settings).fullyApplied)
        #expect(result(UUID(), .applied(limits: [.macOSOverflow]), settings: settings).fullyApplied)
    }

    @MainActor
    @Test("A repeated signal keeps a terminal episode closed until its condition changes")
    func sourceKeepsItsGenerationUntilTheConditionChanges() {
        let episodes = ProfileApplyEpisodes()
        let profileID = UUID()
        let key = episodes.key(for: profileID, source: .focus, condition: "Reading")
        let first = ProfileApplyRequest(attemptID: UUID(), profileID: profileID, origin: .automatic(key))
        #expect(episodes.begin(first, from: .condition))
        #expect(episodes.finish(first.result(layout: .refused(.backupUnavailable))))

        let repeated = episodes.key(for: profileID, source: .focus, condition: "Reading")
        #expect(repeated == key)
        let duplicate = ProfileApplyRequest(attemptID: UUID(), profileID: profileID, origin: .automatic(repeated))
        #expect(!episodes.begin(duplicate, from: .condition))
        let otherSource = episodes.key(for: profileID, source: .display, condition: "Reading")
        #expect(otherSource != key)

        episodes.end(.focus)
        let next = episodes.key(for: profileID, source: .focus, condition: "Reading")
        #expect(next != key)
        let restart = ProfileApplyRequest(attemptID: UUID(), profileID: profileID, origin: .automatic(next))
        #expect(episodes.begin(restart, from: .condition))
        #expect(!episodes.finish(first.result(layout: .refused(.barUnreadableBeforeBackup))))
        #expect(!episodes.isWaitingForReadableSettle(next))
    }

    private func result(
        _ attempt: UUID, _ verdict: ProfileApplyResult.LayoutVerdict, settings: ProfileApplyResult.Settings = .untouched
    ) -> ProfileApplyResult {
        ProfileApplyResult(attemptID: attempt, profileID: key.profileID, origin: .automatic(key), settings: settings, layout: verdict, backupURL: nil)
    }
}
