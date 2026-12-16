//
//  ProfileApplyRecoveryTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

@MainActor
@Suite("Profile apply recovery", .serialized, .scratchDefaults, .barReadable, .timeLimit(.minutes(1)))
struct ProfileApplyRecoveryTests {
    private static let original = "com.example.before:Before"
    private static let proposed = "com.example.after:After"
    private static let table = ["status:Example::Before": 90.0, "status:Example::After": 45.0]

    @Test("Only a continuous chain of confirmed writes explains an order-table change")
    func receipts() {
        let key = ItemKey("status:Example::Before")
        let first = PositionChange(key: key, from: 90, to: 20)
        let next = PositionChange(key: key, from: 20, to: 10)
        let confirmed = OrderWriteOutcome(disposition: .committed, committed: [first], possiblyTouched: [first])
        let more = OrderWriteOutcome(disposition: .committed, committed: [next], possiblyTouched: [next])
        let attempt = OrderWriteOutcome(disposition: .unconfirmed, possiblyTouched: [first])
        let retried = OrderWriteOutcome(disposition: .committed, committed: [next], possiblyTouched: [first, next])
        let expected = ProfileApplication.Recovery.expectedPositions
        #expect(expected(Self.table, [confirmed, more])?[key.rawValue] == 10)
        #expect(expected(Self.table, [.init(disposition: .refused, planned: [first])]) == Self.table)
        #expect(expected(Self.table, [more]) == nil)
        #expect(expected(Self.table, [attempt]) == nil)
        #expect(expected(Self.table, [confirmed, retried]) == nil)
        #expect(expected([:], []) == nil)
    }

    @Test("A failed apply restores its previous order, pins and section switch once, leaving settings and Repair intact",
          arguments: [ProfileApplyResult.Failure.requiredWriteRefused, .arrangementMismatch])
    func recovers(reason: ProfileApplyResult.Failure) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let failed = ProfileApplyResult.LayoutVerdict.failed(reason, limits: [])
        let result = await fixture.run { step in step == 1 ? failed : .applied(limits: []) }
        #expect(result.layout == failed && result.recovery == .restored)
        #expect(result.settings.wereApplied && !result.fullyApplied && !result.retryPending)
        #expect(fixture.manager.activeProfileID == nil)
        #expect(fixture.controller.sectionItemOrder == [.visible: [Self.original]])
        #expect(fixture.world.appState.itemManager.pinnedHiddenBundleIDs.isEmpty)
        #expect(fixture.world.appState.settings.layout.enableAlwaysHiddenSection == fixture.sectionSwitch)
        #expect(fixture.world.appState.settings.visibility.showOnHover == fixture.profile.generalSettings.showOnHover)
        #expect(fixture.captures == 1 && fixture.waves == 1 && fixture.verifications == 2)
        #expect(fixture.controller.commitScopes.count == 2)
        #expect(result.notice?.contains("restored the previous menu bar arrangement") == true)
        #expect(result.notice?.contains("available in Repair") == true)
        let url = try #require(result.backupURL)
        #expect(LayoutBackups.load(url, in: fixture.folder)?.itemOrder == ["visible": [Self.original]])
    }

    @Test("A pins-only commit is also recoverable without another profile request")
    func withoutOrder() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        fixture.profile.menuBarLayout.itemOrder = [:]
        fixture.profile.menuBarLayout.itemSectionMap = [:]
        let result = await fixture.run { step in
            if step == 1 {
                #expect(fixture.world.appState.itemManager.pinnedHiddenBundleIDs == ["com.example.pinned"])
                return .failed(.arrangementMismatch, limits: [])
            }
            return .applied(limits: [])
        }
        #expect(result.recovery == .restored)
        #expect(fixture.verifications == 2 && fixture.waves == 1)
        #expect(fixture.world.appState.itemManager.pinnedHiddenBundleIDs.isEmpty)
    }

    @Test("An uncertain receipt on either pass cannot establish a verified recovery", arguments: [1, 2])
    func uncertainWrite(pass: Int) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let result = await fixture.run { step in
            if step == pass { LayoutApplyReport.current?.noteOutcome(.init(disposition: .unconfirmed)) }
            return step == 1 ? .failed(.requiredWriteRefused, limits: []) : .applied(limits: [])
        }
        #expect(result.recovery == (pass == 1 ? .skipped : .incomplete))
        #expect(fixture.verifications == pass)
    }

    enum Interference: CaseIterable {
        case positions, pins, record, controller, grant, preflight, unknown
    }

    @Test("A new edit, permission loss, missing evidence or newer request prevents recovery", arguments: Interference.allCases)
    func interveningChange(_ change: Interference) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let result = await fixture.run { _ in
            switch change {
            case .positions: fixture.positions["status:Example::Before"] = 35
            case .pins: fixture.world.appState.itemManager.pinnedHiddenBundleIDs = ["com.example.user"]
            case .record: fixture.controller.sectionItemOrder = [.visible: ["com.example.user:User"]]
            case .controller: fixture.world.appState.menuBarManager.sectionController = RecordingSectionController(order: fixture.controller.sectionItemOrder)
            case .grant: fixture.refusal = .missingGrant
            case .unknown: fixture.positions = [:]
            case .preflight:
                let next = ProfileApplyRequest(attemptID: UUID(), profileID: fixture.profile.id, origin: .manual(.profilesPage))
                fixture.newer = fixture.manager.applyCoordinator.start(for: next) { $0.result(layout: .refused(.missingGrant)) }
            }
            return .failed(.arrangementMismatch, limits: [])
        }
        _ = await fixture.newer?.value
        #expect(result.recovery == .skipped)
        #expect(result.backupURL != nil && result.notice?.contains("available in Repair") == true)
        #expect(fixture.verifications == 1 && fixture.controller.commitScopes.count == 1)
        if change == .pins { #expect(fixture.world.appState.itemManager.pinnedHiddenBundleIDs == ["com.example.user"]) }
        if change == .record { #expect(fixture.controller.sectionItemOrder == [.visible: ["com.example.user:User"]]) }
    }

    @Test("A failed, limited or unverified recovery never tries again or claims success", arguments: [
        ProfileApplyResult.LayoutVerdict.failed(.requiredWriteRefused, limits: []),
        .unverified(limits: []), .applied(limits: [.closedOrUnpairable]),
    ])
    func incomplete(_ second: ProfileApplyResult.LayoutVerdict) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let result = await fixture.run { $0 == 1 ? .failed(.arrangementMismatch, limits: []) : second }
        #expect(result.layout == .failed(.arrangementMismatch, limits: []))
        #expect(result.recovery == .incomplete && result.backupURL != nil)
        #expect(fixture.captures == 1 && fixture.waves == 1 && fixture.verifications == 2)
        #expect(result.notice?.contains("couldn't verify all of it") == true)
        #expect(fixture.controller.commitScopes.count == 2)
    }

    @Test("An inconclusive read never starts recovery")
    func inconclusive() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let result = await fixture.run { _ in .unverified(limits: []) }
        #expect(result.recovery == .none && result.backupURL != nil)
        #expect(fixture.verifications == 1 && fixture.controller.commitScopes.count == 1)
    }

    @MainActor
    private final class Fixture {
        let folder: URL
        let world = LayoutEditorWorld()
        let manager: ProfileManager
        var profile: Profile
        let controller = RecordingSectionController(order: [.visible: [original]])
        let sectionSwitch: Bool
        var positions = table
        var refusal: ProfileApplyResult.Refusal?
        var newer: Task<ProfileApplyResult, Never>?
        var captures = 0, waves = 0, verifications = 0

        init() throws {
            folder = try ProfileTestDirectory.make(seeding: [])
            manager = ProfileManager(profilesDirectory: folder)
            manager.place = { ("space", "display") }
            let app = world.appState
            app.itemManager.appState = app
            app.menuBarManager.sectionController = controller
            let id = try manager.saveProfile(name: "Work", from: app)
            var target = try manager.loadProfile(id: id)
            target.menuBarLayout.itemOrder = ["visible": [proposed]]
            target.menuBarLayout.itemSectionMap = [proposed: "visible"]
            target.menuBarLayout.pinnedHiddenBundleIDs = ["com.example.pinned"]
            sectionSwitch = app.settings.layout.enableAlwaysHiddenSection
            target.advancedSettings.enableAlwaysHiddenSection = !sectionSwitch
            target.generalSettings.showOnHover = !app.settings.visibility.showOnHover
            profile = target
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: folder)
        }

        func run(_ verdict: @escaping (Int) -> ProfileApplyResult.LayoutVerdict) async -> ProfileApplyResult {
            var seed = ProfileApplication.TestInput.seed
            seed.table = table
            seed.drawn = [original]
            let input = ProfileApplication.TestInput(preflight: { self.refusal }, backupFolder: folder, seed: seed, beforeBackup: {
                self.captures += 1
            }, verify: {
                self.verifications += 1
                return verdict(self.verifications)
            }, readPositions: { self.positions })
            let registry = LayoutBackups.PreimageWatchRegistry()
            let result = await LayoutBackups.PreimageWatch.$registry.withValue(registry) {
                await ProfileApplication.$testInput.withValue(input) {
                    await ProfileManager.$spacingApplyForTesting.withValue({
                        self.waves += 1
                        return .init(didRelaunch: false, recoveredBundleIDs: [], failedAppNames: [])
                    }) {
                        await manager.applyProfile(profile, to: world.appState, relaunchesApps: false, confirms: false, origin: .manual(.profilesPage)).value
                    }
                }
            }
            #expect(registry.subscribed == 0)
            await manager.applyCoordinator.dismissNotice(for: result.attemptID)
            return result
        }
    }
}
