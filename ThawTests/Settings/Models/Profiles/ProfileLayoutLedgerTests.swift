//
//  ProfileLayoutLedgerTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

/// PRF-019 Stage 1 (#413), the second review round: the writer's refusals reach the verdict through the ledger, with or
/// without a read (A-S3); the verifier expects only what the apply commits (A-S5); and each limit on what it compares.
@MainActor
@Suite("Profile layout: the write ledger and the verifier's limits", .serialized, .scratchDefaults, .barReadable)
struct ProfileLayoutLedgerTests {
    private static let tableContainer = PreferenceContainer.menuBar(home: "/nonexistent")
    private static let key = ItemKey("status:com.example.a::A")

    // MARK: The writer's refusals (A-S3)

    @Test("A write refused because the table can't be written names the keys it was asked for, and the ledger proves it")
    func tableNotWritableIsProved() throws {
        let (store, preferences, directory) = makeStore(trusted: TrustBox(false))
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(!store.mechanism.canWriteTable)
        let report = LayoutApplyReport()
        let written = LayoutApplyReport.$current.withValue(report) {
            store.write(.orderItems(count: 2), requested: [Self.key]) { _ in
                Issue.record("A refused write plans nothing")
                return []
            }
        }
        #expect(written.isEmpty && preferences.writeCount == 0)
        let outcome = try #require(report.orderOutcomes.last)
        #expect(outcome.disposition == .refused && outcome.requested == [Self.key] && outcome.planned.isEmpty)
        #expect(report.refusedRequiredOrder(in: nil))
        // With a read, only a planned change counts: where a key the write planned nothing for is, the read shows (N1).
        #expect(!report.refusedRequiredOrder(in: [Self.key]))

        let controls = LayoutApplyReport()
        LayoutApplyReport.$current.withValue(controls) {
            _ = store.write(.orderControlItems, requested: [Self.key]) { _ in [] }
        }
        #expect(!controls.refusedRequiredOrder(in: nil), "Rebrab's own controls aren't an order the profile asked for")
    }

    @Test("A write the live-trust guard refuses under the lock is proved the same way")
    func trustGuardRefusalIsProved() throws {
        let trusted = TrustBox(true)
        let (store, preferences, directory) = makeStore(trusted: trusted)
        defer { try? FileManager.default.removeItem(at: directory) }
        // Accessibility goes after canWriteTable passed, as the writer reads the table under the lock (#434).
        preferences.afterRead = { _, _ in trusted.set(false) }
        let report = LayoutApplyReport()
        // An explicit edit, as a profile's layout is, so the writer may move another app's key at all.
        let written = LayoutApplyReport.$current.withValue(report) {
            PositionWriteHold.$current.withValue(PositionWriteHold(label: "test") { true }) {
                ExplicitLayoutEdit.$isActive.withValue(true) {
                    HiddenBarGate.$barDrawn.withValue({ true }) {
                        store.write(.orderItems(count: 2), requested: [Self.key]) { current in
                            [PositionChange(key: Self.key, from: current[Self.key], to: 300)]
                        }
                    }
                }
            }
        }
        #expect(written.isEmpty && preferences.writeCount == 0)
        let outcome = try #require(report.orderOutcomes.last)
        #expect(outcome.disposition == .refused, "disposition \(outcome.disposition)")
        #expect(outcome.requested == [Self.key])
        #expect(report.refusedRequiredOrder(in: nil))
    }

    @Test("With no usable read the verdict still fails on a proved refusal, and stays unknown without one")
    func verdictConsultsTheLedgerWithoutARead() async throws {
        let (store, _, directory) = makeStore(trusted: TrustBox(false))
        defer { try? FileManager.default.removeItem(at: directory) }
        let refused = LayoutApplyReport()
        LayoutApplyReport.$current.withValue(refused) {
            _ = store.write(.orderItems(count: 2), requested: [Self.key]) { _ in [] }
        }
        let world = try World()
        defer { world.cleanUp() }
        let verifier = try world.verifier(itemOrder: ["visible": ["com.example.a:A"]])
        // A hosted test has no live bar to read (BarObservation.liveSource), so neither read is usable.
        #expect(await verifier.verdict(report: refused) == .failed(.requiredWriteRefused, limits: []))
        #expect(await verifier.verdict(report: LayoutApplyReport()) == .unverified(limits: []))
    }

    // MARK: What the verifier expects (A-S5)

    @Test("A profile with only savedSectionOrder expects no order and no sections, since its apply commits none")
    func savedSectionOrderAloneExpectsNothing() throws {
        let world = try World()
        defer { world.cleanUp() }
        let id = "com.example.a:A"
        let legacy = try world.verifier(itemOrder: nil, savedSectionOrder: ["hidden": [id]], itemSectionMap: [id: "hidden"])
        #expect(legacy.sections.isEmpty)
        #expect(legacy.order.values.allSatisfy { $0.isEmpty })
        let current = try world.verifier(itemOrder: ["hidden": [id]], itemSectionMap: [id: "hidden"])
        #expect(!current.sections.isEmpty, "itemOrder is what the apply commits")
    }

    // MARK: The limits on the comparison (S7)

    @Test("Each item the order can't be compared on is a named limit, and the rest still compare", arguments: Case.allCases)
    func comparisonLimits(_ limitCase: Case) throws {
        let world = try World()
        defer { world.cleanUp() }
        let a = LayoutEditorWorld.item("A"), b = LayoutEditorWorld.item("B")
        let anchor = LayoutEditorWorld.item(MenuBarItemTag(namespace: .menuBarAgent, title: "BentoBox-0", instanceIndex: 0))
        let ungoverned = LayoutEditorWorld.item(MenuBarItemTag(namespace: .string("sideloadly-daemon"), title: "U", instanceIndex: 0))
        let closed = LayoutEditorWorld.item("Closed")
        var listed = [a, b]
        var section = MenuBarSectionName.hidden
        var paired = Set([a, b].map(\.canonicalIdentifier))
        var expectedRows: [[String]] = [[Self.tableKey(a), Self.tableKey(b)]]
        switch limitCase {
        case .comparable: break
        case .closedOrUnpairable: listed.append(closed)
        case .tooFewComparableItems:
            listed = [a]
            expectedRows = []
        case .anchoredOrUnlistedAppleItem: listed.append(anchor)
        case .ungovernedOrSwitchedOff: listed.append(ungoverned)
        case .manualVisible:
            section = .visible
            world.app.itemManager.appState = world.app
            world.app.settings.layout.menuBarArrangementMode = .manual
            expectedRows = []
        }
        paired.formUnion([anchor, ungoverned].map(\.canonicalIdentifier))
        var verifier = try world.verifier(itemOrder: [:])
        verifier.order = [section: listed.map(\.canonicalIdentifier)]
        let items = Dictionary(uniqueKeysWithValues: [a, b, anchor, ungoverned].map { ($0.canonicalIdentifier, $0) })
        let keys = Dictionary(uniqueKeysWithValues: [a, b, anchor, ungoverned]
            .filter { paired.contains($0.canonicalIdentifier) }
            .map { ($0.canonicalIdentifier, ItemKey(Self.tableKey($0))) })
        let bar = ItemResolver.resolve(MenuBarSnapshot(agentPID: 1, barFrame: nil, items: []), table: PositionTable(raw: [:]))
        var limits = Set<ProfileApplyResult.Limit>()
        let rows = verifier.comparableOrder(
            items: items, paired: keys, drawn: bar, controller: world.controller, report: LayoutApplyReport(), limits: &limits
        )
        #expect(limits == limitCase.limits)
        #expect(rows.table == expectedRows)
    }

    @Test("An owner Per-app hiding doesn't govern is a limit on the hiding check, not an expected hide")
    func perAppExclusionIsALimit() throws {
        let item = LayoutEditorWorld.item("Untracked")
        let owner = try #require(item.tag.namespace.bundleIdentifier)
        for untracked in [false, true] {
            let world = try World(perAppUntracked: untracked ? [owner] : [])
            defer { world.cleanUp() }
            var verifier = try world.verifier(itemOrder: [:])
            verifier.sections = [item.canonicalIdentifier: .hidden]
            var limits = Set<ProfileApplyResult.Limit>()
            let hiding = verifier.hidingExpected(
                from: [item.canonicalIdentifier: item], plan: HidingPlan(), controller: world.controller, overflowedOwners: [], limits: &limits
            )
            #expect(hiding == (untracked ? [:] : [owner: true]))
            #expect(limits == (untracked ? [.perAppExclusion] : []))
        }
    }

    @Test("An owner macOS shows only in its overflow is left out of the hiding check when the verifier reads the bar")
    func overflowOnlyOwnerIsALimitInTheRead() throws {
        let world = try World()
        defer { world.cleanUp() }
        let only = LayoutEditorWorld.item("Only"), shown = LayoutEditorWorld.item("Shown")
        world.layout.seat([only, shown])
        var verifier = try world.verifier(itemOrder: [:])
        verifier.order = [:]
        verifier.sections = [only.canonicalIdentifier: .hidden, shown.canonicalIdentifier: .hidden]
        let snapshot = MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: [
            DrawnItem(kind: .statusItem, frame: CGRect(x: 900, y: 0, width: 30, height: 33), ownerPID: 21, bundleID: "com.example.Only", childIndex: 0),
            DrawnItem(kind: .overflowIndicator, frame: CGRect(x: 995, y: 1, width: 18, height: 30), ownerPID: 1,
                      identifier: ItemResolver.overflowIndicatorIdentifier, childIndex: 1),
            DrawnItem(kind: .statusItem, frame: CGRect(x: 1200, y: 0, width: 30, height: 33), ownerPID: 22, bundleID: "com.example.Shown", childIndex: 2),
            DrawnItem(kind: .systemItem, frame: CGRect(x: 1548, y: 0, width: 160, height: 33), ownerPID: 1,
                      identifier: "com.apple.menuextra.clock", childIndex: 3),
        ])
        let table = PositionTable(raw: [ItemKey.clock.rawValue: .real(0)])
        let observed = HiddenBarGate.$barDrawn.withValue({ true }) {
            verifier.observations(from: (snapshot, table), display: 1, controller: world.controller, report: LayoutApplyReport())
        }
        let expected = try #require(observed?.0)
        #expect(expected.hiddenOwners["com.example.Only"] == nil)
        #expect(expected.limits.contains(.macOSOverflow))
        #expect(expected.hiddenOwners["com.example.Shown"] == true, "a painted owner is still evidence")
    }

    // MARK: Support

    enum Case: CaseIterable, Sendable {
        case comparable, closedOrUnpairable, tooFewComparableItems, anchoredOrUnlistedAppleItem, ungovernedOrSwitchedOff, manualVisible

        var limits: Set<ProfileApplyResult.Limit> {
            switch self {
            case .comparable: []
            case .closedOrUnpairable: [.closedOrUnpairable]
            case .tooFewComparableItems: [.tooFewComparableItems]
            case .anchoredOrUnlistedAppleItem: [.anchoredOrUnlistedAppleItem]
            case .ungovernedOrSwitchedOff: [.ungovernedOrSwitchedOff]
            case .manualVisible: [.manualVisible]
            }
        }
    }

    /// A key for the item; the comparison takes the pairing it's given, so any distinct key does.
    private static func tableKey(_ item: MenuBarItem) -> String {
        "status:\(item.canonicalIdentifier)"
    }

    /// An app with a section controller, and a profile manager to load profiles from.
    @MainActor
    final class World {
        let layout: LayoutEditorWorld
        let fixture: ListingFixture
        let controller: RebrabSectionController
        let folder: URL
        let manager: ProfileManager
        var app: AppState { layout.appState }

        init(perAppUntracked: Set<String> = []) throws {
            let layout = LayoutEditorWorld()
            let fixture = ListingFixture(prefix: "ProfileLayoutLedger")
            let hider = ListingHider()
            hider.isPerApp = !perAppUntracked.isEmpty
            hider.perAppUntracked = perAppUntracked
            let controller = try RebrabSectionController(context: ListingContext(), hider: hider, defaults: fixture.defaults(), ownBundleIDs: [])
            layout.appState.menuBarManager.sectionController = controller
            layout.appState.profileManager.place = { ("space", "display") }
            self.layout = layout
            self.fixture = fixture
            self.controller = controller
            folder = try ProfileTestDirectory.make(seeding: [])
            manager = ProfileManager(profilesDirectory: folder)
        }

        func verifier(
            itemOrder: [String: [String]]?, savedSectionOrder: [String: [String]] = [:], itemSectionMap: [String: String]? = nil
        ) throws -> ProfileLayoutLiveVerification {
            let id = try manager.saveProfile(name: "Work \(UUID().uuidString.prefix(4))", from: app)
            var profile = try manager.loadProfile(id: id)
            profile.menuBarLayout.itemOrder = itemOrder
            profile.menuBarLayout.savedSectionOrder = savedSectionOrder
            profile.menuBarLayout.itemSectionMap = itemSectionMap
            return ProfileLayoutLiveVerification(appState: app, profile: profile, expectedPlace: ("space", "display"))
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func makeStore(trusted: TrustBox) -> (MechanismPositionStore, InMemoryPreferences, URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "profile-ledger-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let table: [String: PlistValue] = [
            "module:Clock": .real(0),
            "module:BentoBox-0": .real(151),
            Self.key.rawValue: .real(200),
            "status:com.example.b::B": .real(260),
        ]
        let preferences = InMemoryPreferences([Self.tableContainer: [PositionTable.preferenceKey: .dictionary(table)]])
        let control = MenuBarController(
            stateDirectory: directory,
            preferences: preferences,
            home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")),
            reader: DrawnReader(),
            requiresGrants: false,
            confirmTimeout: 0.1
        )
        let mechanism = MenuBarMechanism(testing: control, isAccessibilityTrusted: { trusted.get() })
        return (MechanismPositionStore(mechanism: mechanism), preferences, directory)
    }
}

private final class TrustBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(_ value: Bool) { self.value = value }
    func get() -> Bool { lock.withLock { value } }
    func set(_ newValue: Bool) { lock.withLock { value = newValue } }
}

private struct DrawnReader: BarReading {
    func snapshot() throws -> MenuBarSnapshot {
        MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1512, height: 24), items: [
            DrawnItem(kind: .systemItem, frame: CGRect(x: 1400, y: 0, width: 80, height: 24), ownerPID: 1, identifier: "Clock", label: "Clock", childIndex: 0),
        ])
    }

    func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot { try snapshot() }
}
