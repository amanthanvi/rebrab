//
//  AppleVisibilityTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@_spi(Testing) @testable import MenuBarControl
@testable import MenuBarControlCore

@Suite("Apple menu bar visibility")
struct AppleVisibilityTests {
    private let controlCenter = PreferenceContainer.controlCenter(home: "/nonexistent")
    private let input = PreferenceContainer.textInputMenu(home: "/nonexistent")
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private func controller(_ preferences: any PreferenceStore, grants: Bool = false) -> MenuBarController {
        MenuBarController(
            stateDirectory: directory,
            preferences: preferences,
            home: "/nonexistent",
            lock: .at(directory.appendingPathComponent("lock")),
            requiresGrants: grants
        )
    }

    @Test func switchesAreIndependentAndUseSeparateDomains() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let initial = ["showWeather", "showTimeMachine", "showSpotlight", "showSiri", "showVPN"]
        let switches = Dictionary(uniqueKeysWithValues: initial.map { ($0, PlistValue.bool(true)) })
        let prefs = InMemoryPreferences([controlCenter: switches, input: ["visible": .bool(true)]])
        let control = controller(prefs)
        let all = Set(AppleMenuSwitch.allCases)
        #expect(try control.reconcileAppleItems(hiding: all).hidden == all)
        for key in initial { #expect(prefs.externalRead(key, in: controlCenter) == .bool(false)) }
        #expect(prefs.externalRead("visible", in: input) == .bool(false))
        #expect(prefs.externalRead("visible", in: controlCenter) == nil)
        #expect(try control.journal.load().tracked.isEmpty)
        #expect(try control.reconcileAppleItems(hiding: [.timeMachine]).hidden == [.timeMachine])
        #expect(prefs.externalRead("showTimeMachine", in: controlCenter) == .bool(false))
        #expect(prefs.externalRead("showVPN", in: controlCenter) == .bool(true))
        #expect(prefs.externalRead("visible", in: input) == .bool(true))
        #expect(control.restore(scope: .trackedOnly, only: ["app"]).failures.isEmpty)
        #expect(try control.journal.load().appleHides.count == 1)
        #expect(control.restore(scope: .trackedOnly).failures.isEmpty)
        #expect(prefs.externalRead("showTimeMachine", in: controlCenter) == .bool(true))
        #expect(try control.journal.load().isEmpty)
    }

    @Test func standardReleasesOnlyItsVerifiedChangesEvenAfterRelaunch() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let prefs = InMemoryPreferences([controlCenter: ["showTimeMachine": .bool(true), "showVPN": .bool(true), "showSiri": .bool(false)]])
        let control = controller(prefs)
        let keys: Set<AppleMenuSwitch> = [.timeMachine, .weather, .siri]
        _ = try control.reconcileAppleItems(hiding: [.vpn])
        let stale = try control.reconcileAppleItems(hiding: keys, only: keys, standard: true)
        #expect(stale.hidden.isEmpty)
        let hidden = try control.reconcileAppleItems(hiding: keys, observed: keys, only: keys, standard: true)
        #expect(hidden.hidden == [.timeMachine, .weather])
        let loaded = try controller(prefs).journal.load()
        #expect(loaded.appleHides[.timeMachine]?.standard == true)
        #expect(loaded.appleHides[.weather]?.original == nil)
        #expect(loaded.appleHides[.vpn]?.standard == nil)
        let release = try controller(prefs).reconcileAppleItems(hiding: [], only: [], restoringStandard: Set(AppleMenuSwitch.allCases))
        #expect(release.failures.isEmpty)
        #expect(prefs.externalRead("showTimeMachine", in: controlCenter) == .bool(true))
        #expect(prefs.externalRead("showWeather", in: controlCenter) == nil)
        #expect(prefs.externalRead("showSiri", in: controlCenter) == .bool(false))
        #expect(prefs.externalRead("showVPN", in: controlCenter) == .bool(false))
        #expect(try Set(control.journal.load().appleHides.keys) == [.vpn])
    }

    @Test func handoffTransfersOwnershipWithoutRewritingThePreference() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let prefs = InMemoryPreferences([controlCenter: ["showSiri": .bool(true)]])
        let control = controller(prefs)
        _ = try control.reconcileAppleItems(hiding: [.siri])
        _ = try control.reconcileAppleItems(hiding: [.siri], standard: true)
        #expect(try control.journal.load().appleHides[.siri]?.standard == true)
        _ = try control.reconcileAppleItems(hiding: [.siri])
        _ = try control.reconcileAppleItems(hiding: [], only: [], restoringStandard: [.siri])
        #expect(try control.journal.load().appleHides[.siri]?.standard == nil)
        #expect(prefs.writeCount == 1)
        #expect(prefs.externalRead("showSiri", in: controlCenter) == .bool(false))
    }

    @Test func missingValuesNeedEvidenceAndAreRestoredByRemoval() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let prefs = InMemoryPreferences([controlCenter: ["showSiri": .bool(false), "showVPN": .integer(1)]])
        let control = controller(prefs)
        let first = try control.reconcileAppleItems(hiding: [.weather, .siri, .vpn], observed: [.siri])
        #expect(first.hidden.isEmpty && first.failures.count == 1)
        #expect(prefs.writeCount == 0)
        let second = try control.reconcileAppleItems(hiding: [.weather], observed: [.weather])
        #expect(second.hidden == [.weather])
        #expect(try control.journal.load().appleHides[.weather]?.original == nil)
        #expect(control.restore().failures.isEmpty)
        #expect(prefs.externalRead("showWeather", in: controlCenter) == nil)
        #expect(prefs.externalRead("showSiri", in: controlCenter) == .bool(false))
        #expect(prefs.externalRead("showVPN", in: controlCenter) == .integer(1))
    }

    @Test func userChangesAreRespectedAndTheRestoreFlagLeavesThemAlone() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let prefs = InMemoryPreferences([controlCenter: ["showWeather": .bool(true)]])
        let control = controller(prefs)
        _ = try control.reconcileAppleItems(hiding: [.weather])
        prefs.externalWrite(.bool(true), forKey: "showWeather", in: controlCenter)
        let result = try control.reconcileAppleItems(hiding: [.weather])
        #expect(result.leftAlone == [.weather] && result.hidden.isEmpty)
        #expect(control.restore().failures.isEmpty)
        #expect(prefs.writeCount == 1)
        #expect(try control.journal.load().isEmpty)
    }

    @Test func refusalBeforeTheSetterCannotClaimALaterUserChange() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let prefs = InMemoryPreferences([controlCenter: ["showSiri": .bool(true)]])
        let control = controller(prefs)
        let result = try control.reconcileAppleItems(hiding: [.siri]) {
            guard control.journal.peek()?.appleHides[.siri] == nil else { throw CancellationError() }
        }
        #expect(result.hidden.isEmpty && result.failures.count == 1)
        #expect(prefs.writeCount == 0)
        #expect(try control.journal.load().isEmpty)
        prefs.externalWrite(.bool(false), forKey: "showSiri", in: controlCenter)
        let later = try controller(prefs).reconcileAppleItems(hiding: [.siri])
        #expect(later.hidden.isEmpty)
        #expect(control.restore().failures.isEmpty)
        #expect(prefs.writeCount == 0)
        #expect(prefs.externalRead("showSiri", in: controlCenter) == .bool(false))
        #expect(try control.journal.load().isEmpty)
    }

    @Test func failedSecondReadBeforeTheSetterRemovesOnlyTheNewIntent() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = controlCenter
        let prefs = InMemoryPreferences([container: ["showWeather": .bool(true), "showSiri": .bool(true)]])
        let control = controller(prefs)
        _ = try control.reconcileAppleItems(hiding: [.weather])
        prefs.afterRead = { store, key in
            if key == "showSiri" { store.externalWrite(.integer(1), forKey: key, in: container) }
        }
        let result = try control.reconcileAppleItems(hiding: [.siri, .weather])
        #expect(result.hidden == [.weather] && result.failures.count == 1)
        #expect(prefs.writeCount == 1)
        #expect(try Set(control.journal.load().appleHides.keys) == [.weather])
    }

    @Test func authorizationWithdrawnAfterSetterKeepsTheUnconfirmedOriginalRecoverable() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = controlCenter
        let prefs = InMemoryPreferences([container: ["showSiri": .bool(true)]])
        let control = controller(prefs)
        let result = try control.reconcileAppleItems(hiding: [.siri]) {
            if prefs.externalRead("showSiri", in: container) == .bool(false) { throw CancellationError() }
        }
        #expect(result.hidden.isEmpty && result.failures.count == 1)
        #expect(prefs.writeCount == 1)
        #expect(try control.journal.load().appleHides[.siri]?.confirmed == false)
        #expect(controller(prefs).restore().restoredAppleItems == [.siri])
        #expect(prefs.externalRead("showSiri", in: container) == .bool(true))
        #expect(try control.journal.load().isEmpty)
    }

    @Test func failureAfterTheWriteKeepsTheOriginalForRecovery() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let prefs = InMemoryPreferences([input: ["visible": .bool(true)]])
        let control = controller(FailedWrite(base: prefs))
        let result = try control.reconcileAppleItems(hiding: [.textInput])
        #expect(result.hidden.isEmpty && result.failures.count == 1)
        #expect(prefs.externalRead("visible", in: input) == .bool(false))
        #expect(try control.journal.load().appleHides[.textInput]?.confirmed == false)
        #expect(controller(prefs).restore(scope: .trackedOnly).failures.isEmpty)
        #expect(prefs.externalRead("visible", in: input) == .bool(true))
        #expect(try control.journal.load().isEmpty)
    }

    @Test func missingGrantPreventsEverySwitchEvenWithAReadableFile() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let prefs = InMemoryPreferences([input: ["visible": .bool(true)]])
        let control = controller(prefs, grants: true).withGrantSimulation(activate: { _ in .missing }, reactivate: { _ in .missing })
        #expect(throws: ControlError.self) { try control.reconcileAppleItems(hiding: [.textInput]) }
        #expect(prefs.writeCount == 0)
    }

    @Test func selectiveRestoreKeepsUnselectedAppleEntriesAndDoesNotTouchTheAppList() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let prefs = InMemoryPreferences([controlCenter: ["showSiri": .bool(true), "showWeather": .bool(true)]])
        let control = controller(prefs)
        _ = try control.reconcileAppleItems(hiding: [.siri, .weather])
        let report = control.restore(scope: .trackedOnly, only: [], onlyAppleItems: [.siri])
        #expect(report.failures.isEmpty && report.restoredAppleItems == [.siri])
        #expect(prefs.externalRead("showSiri", in: controlCenter) == .bool(true))
        #expect(prefs.externalRead("showWeather", in: controlCenter) == .bool(false))
        #expect(prefs.writeCount == 3)
        #expect(try Set(control.journal.load().appleHides.keys) == [.weather])
    }

    @Test func missingReadbackAfterHideOrRestoreIsNeverCountedAsSuccess() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let prefs = InMemoryPreferences([controlCenter: ["showSpotlight": .bool(true)]])
        let refused = controller(IgnoredWrite(base: prefs))
        let attempted = try refused.reconcileAppleItems(hiding: [.spotlight])
        #expect(attempted.hidden.isEmpty && attempted.failures.count == 1)
        #expect(try refused.journal.load().appleHides[.spotlight]?.confirmed == false)
        let retry = try controller(prefs).reconcileAppleItems(hiding: [.spotlight])
        #expect(retry.hidden == [.spotlight])
        let report = refused.restore(scope: .trackedOnly)
        #expect(!report.failures.isEmpty && report.restoredAppleItems.isEmpty)
        #expect(try refused.journal.load().appleHides[.spotlight]?.confirmed == true)
        #expect(controller(prefs).restore(scope: .trackedOnly).restoredAppleItems == [.spotlight])
        #expect(try refused.journal.load().isEmpty)
    }

    @Test func aRaceAtTheWriteBoundaryDoesNotAdoptAnotherWritersSetting() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = controlCenter
        let prefs = InMemoryPreferences([container: ["showVPN": .bool(true)]])
        let control = controller(prefs)
        prefs.afterRead = { store, key in
            store.externalWrite(.bool(false), forKey: key, in: container)
        }
        let result = try control.reconcileAppleItems(hiding: [.vpn])
        #expect(result.hidden.isEmpty && result.failures.count == 1)
        #expect(prefs.writeCount == 0)
        #expect(try control.journal.load().appleHides.isEmpty)
        #expect(control.restore().failures.isEmpty)
        #expect(prefs.externalRead("showVPN", in: controlCenter) == .bool(false))
    }

    @Test func disappearingExplicitOriginalRemainsPendingUntilAnOnValueCanBeVerified() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let prefs = InMemoryPreferences([controlCenter: ["showSiri": .bool(true)]])
        let control = controller(prefs)
        _ = try control.reconcileAppleItems(hiding: [.siri])
        prefs.externalWrite(nil, forKey: "showSiri", in: controlCenter)
        let uncertain = control.restore(scope: .trackedOnly)
        #expect(uncertain.failures.count == 1 && uncertain.restoredAppleItems.isEmpty)
        #expect(try control.journal.load().appleHides[.siri]?.original == true)
        prefs.externalWrite(.bool(true), forKey: "showSiri", in: controlCenter)
        let observed = control.restore(scope: .trackedOnly)
        #expect(observed.failures.isEmpty && observed.restoredAppleItems == [.siri])
        #expect(prefs.writeCount == 1)
    }

    @Test func inputUsesOnlyTheRegularUserDomain() {
        #expect(input.plistPath == "/nonexistent/Library/Preferences/com.apple.TextInputMenu.plist")
        #expect(ContainerPreferences.pathDomain(input) as String == "com.apple.TextInputMenu")
        #expect(ContainerPreferences.usesPublicPath(input))
        #expect(!ContainerPreferences.usesPublicPath(controlCenter))
    }

    private struct IgnoredWrite: PreferenceStore {
        let base: InMemoryPreferences
        func read(_ key: String, in container: PreferenceContainer) throws -> PlistValue? {
            try base.read(key, in: container)
        }

        func write(_: PlistValue?, forKey _: String, in _: PreferenceContainer) throws {}
    }

    private struct FailedWrite: PreferenceStore {
        let base: InMemoryPreferences
        func read(_ key: String, in container: PreferenceContainer) throws -> PlistValue? {
            try base.read(key, in: container)
        }

        func write(_ value: PlistValue?, forKey key: String, in container: PreferenceContainer) throws {
            try base.write(value, forKey: key, in: container)
            throw PreferenceError.synchronizeFailed(domain: container.domain)
        }
    }
}
