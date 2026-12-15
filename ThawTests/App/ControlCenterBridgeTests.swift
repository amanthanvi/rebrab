//
//  ControlCenterBridgeTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import Testing
@testable import Thaw

/// Both ends of the Control Center bridge, against a scratch suite in place of the app group
/// and a recorder in place of Control Center. The app state is never set up.
@MainActor
@Suite("Control Center bridge", .serialized, .scratchDefaults)
struct ControlCenterBridgeTests {
    private final class Reloads {
        var kinds: [String] = []
    }

    private func withPublisher(_ body: (ControlStatePublisher, UserDefaults, Reloads) throws -> Void) throws {
        let name = ScratchDefaults.name("ControlState")
        defer { ScratchDefaults.remove(name) }
        let suite = try #require(UserDefaults(suiteName: name))
        let reloads = Reloads()
        let publisher = ControlStatePublisher(defaults: suite) { reloads.kinds.append($0) }
        try body(publisher, suite, reloads)
    }

    private func stored(in suite: UserDefaults) throws -> ControlStatePublisher.Snapshot? {
        try suite.data(forKey: ControlStatePublisher.stateKey).map {
            try JSONDecoder().decode(ControlStatePublisher.Snapshot.self, from: $0)
        }
    }

    @Test("The snapshot is stored under its short keys")
    func snapshotKeys() throws {
        let data = try JSONEncoder().encode(ControlStatePublisher.Snapshot(isHiddenSectionRevealed: true, isZenModeActive: false))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Bool])
        #expect(object == ["hiddenRevealed": true, "zenActive": false])
    }

    @Test("Without an app state both controls read off")
    func missingAppState() {
        #expect(ControlStatePublisher.snapshot(for: nil) == .init(isHiddenSectionRevealed: false, isZenModeActive: false))
    }

    @Test("Setup publishes the current state once and reloads both controls")
    func setupPublishes() throws {
        try withPublisher { publisher, suite, reloads in
            let appState = AppState()
            publisher.performSetup(with: appState)
            publisher.performSetup(with: appState)

            let snapshot = try stored(in: suite)
            #expect(snapshot == ControlStatePublisher.snapshot(for: appState))
            #expect(reloads.kinds == ControlStatePublisher.controlKinds, "a second setup changes nothing")
        }
    }

    @Test("A clean quit erases the snapshot and reloads the controls")
    func terminationErases() throws {
        try withPublisher { publisher, suite, reloads in
            let appState = AppState()
            publisher.performSetup(with: appState)
            reloads.kinds.removeAll()

            publisher.handleTermination()

            let snapshot = try stored(in: suite)
            #expect(snapshot == nil)
            #expect(reloads.kinds == ControlStatePublisher.controlKinds)
        }
    }

    @Test("The app's quit notification erases the snapshot synchronously")
    func quitNotificationErases() throws {
        let name = ScratchDefaults.name("ControlState")
        defer { ScratchDefaults.remove(name) }
        let suite = try #require(UserDefaults(suiteName: name))
        let center = NotificationCenter()
        let publisher = ControlStatePublisher(defaults: suite, reloadControl: { _ in }, terminationCenter: center)
        publisher.performSetup(with: AppState())
        #expect(try stored(in: suite) != nil)

        center.post(name: NSApplication.willTerminateNotification, object: nil)
        #expect(try stored(in: suite) == nil, "erased synchronously before NotificationCenter.post returns")
    }

    @Test("After termination, later state changes never republish and repeated termination is idempotent")
    func terminationStopsFurtherPublication() async throws {
        let name = ScratchDefaults.name("ControlState")
        defer { ScratchDefaults.remove(name) }
        let suite = try #require(UserDefaults(suiteName: name))
        let reloads = Reloads()
        let publisher = ControlStatePublisher(defaults: suite) { reloads.kinds.append($0) }
        let appState = AppState()
        publisher.performSetup(with: appState)
        reloads.kinds.removeAll()

        publisher.handleTermination()
        #expect(try stored(in: suite) == nil)
        #expect(reloads.kinds == ControlStatePublisher.controlKinds)

        // Mutating observed state after termination must not write the snapshot back.
        appState.menuBarManager.toggleZenMode()
        await mainActorQueueDrained()
        #expect(try stored(in: suite) == nil)

        // A second termination call (such as notification after delegate callback) does nothing extra.
        reloads.kinds.removeAll()
        publisher.handleTermination()
        #expect(reloads.kinds.isEmpty)
    }

    @Test("AppState.prepareForTermination clears Control Center state and AppDelegate.applicationWillTerminate delegates to it")
    func appDelegateCallsPrepareForTermination() throws {
        try withPublisher { publisher, suite, reloads in
            let appState = AppState()
            appState.controlStatePublisher = publisher
            publisher.performSetup(with: appState)
            let before = try stored(in: suite)
            #expect(before != nil)
            reloads.kinds.removeAll()

            appState.prepareForTermination()

            let after = try stored(in: suite)
            #expect(after == nil, "prepareForTermination must synchronously clear Control Center state")
            #expect(reloads.kinds == ControlStatePublisher.controlKinds)
        }

        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let delegateSource = try String(contentsOf: root.appendingPathComponent("Thaw/App/AppDelegate+Quit.swift"), encoding: .utf8)
        let signature = try #require(delegateSource.range(of: "func applicationWillTerminate("))
        let tail = delegateSource[signature.lowerBound...]
        let closeBrace = try #require(tail.firstIndex(of: "}"))
        let willTerminateBody = tail[..<closeBrace]
        #expect(willTerminateBody.contains("appState.prepareForTermination()"))
    }

    @Test("A publisher that never set up publishing leaves existing Control Center state untouched on termination")
    func unstartedPublisherTerminationPreservesSharedSnapshot() throws {
        try withPublisher { publisher, suite, reloads in
            let existing = ControlStatePublisher.Snapshot(isHiddenSectionRevealed: true, isZenModeActive: true)
            suite.set(try JSONEncoder().encode(existing), forKey: ControlStatePublisher.stateKey)

            publisher.handleTermination()

            let snapshot = try stored(in: suite)
            #expect(snapshot == existing, "a hosted test or preview run must not erase a live app's snapshot")
            #expect(reloads.kinds.isEmpty)
        }
    }

    @Test("Direct publish calls after termination are refused by the hasTerminated guard alone")
    func publishAfterTerminationIsRefusedDirectly() throws {
        try withPublisher { publisher, suite, reloads in
            let appState = AppState()
            publisher.performSetup(with: appState)
            publisher.handleTermination()
            reloads.kinds.removeAll()

            publisher.publish(.init(isHiddenSectionRevealed: true, isZenModeActive: true))

            let snapshot = try stored(in: suite)
            #expect(snapshot == nil, "hasTerminated must block direct publish calls after quit")
            #expect(reloads.kinds.isEmpty)
        }
    }

    @Test("Without the app group nothing is written or reloaded")
    func missingGroup() {
        var reloads = 0
        let publisher = ControlStatePublisher(defaults: nil) { _ in reloads += 1 }
        publisher.performSetup(with: AppState())
        publisher.handleTermination()
        #expect(reloads == ControlStatePublisher.controlKinds.count, "only the quit asks for reloads")
    }

    @Test("Each control command maps to its hotkey action")
    func commandActions() {
        #expect(ControlCommandObserver.Command.toggleHidden.action == .toggleHiddenSection)
        #expect(ControlCommandObserver.Command.toggleZen.action == .toggleZenMode)
        #expect(Set(ControlCommandObserver.Command.allCases.map(\.notificationName)) == [
            "\(Constants.bundleIdentifier).control.toggle-hidden",
            "\(Constants.bundleIdentifier).control.toggle-zen",
        ])
    }

    @Test("Hidden-section toggle confirms only when the state actually changed")
    func commandConfirmations() {
        #expect(ControlCommandObserver.Command.toggleHiddenConfirmation(wasHidden: true, isHiddenNow: false)?.symbol == "eye")
        #expect(ControlCommandObserver.Command.toggleHiddenConfirmation(wasHidden: false, isHiddenNow: true)?.symbol == "eye.slash")
        #expect(ControlCommandObserver.Command.toggleHiddenConfirmation(wasHidden: true, isHiddenNow: true) == nil)
        #expect(ControlCommandObserver.Command.toggleHiddenConfirmation(wasHidden: false, isHiddenNow: false) == nil)
    }
}
