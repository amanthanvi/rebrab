//
//  ConcealmentFixtures.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
import ThawModuleKit
@testable import Thaw

/// Scratch registrations for the concealment suites (#416): real item holds, a real section hold and a real Spaces
/// reporter, each recording what it shows, hides and posts. Nothing reaches the app's own.
@MainActor
final class ScratchRegistrations {
    static let host = "com.example.rebrab.test"

    var itemsShown: [String] = []
    var itemsHidden: [String] = []
    var sectionRevealed = false
    var sectionShows = 0
    var sectionConceals = 0
    var posted = 0
    /// Senders Rebrab treats as its own here.
    var builtIns: Set<String> = []

    lazy var items = HeldItemReveals(reveal: { self.itemsShown.append($0) }, conceal: { self.itemsHidden.append($0) })
    lazy var section = HeldSectionReveals(
        isRevealed: { self.sectionRevealed },
        reveal: { self.sectionRevealed = true; self.sectionShows += 1 },
        conceal: { self.sectionRevealed = false; self.sectionConceals += 1 }
    )
    lazy var spaces = SpaceReporter(
        hostBundleIdentifier: Self.host,
        snapshot: { ActiveSpaceReport(displays: []) },
        deliver: { _, _ in self.posted += 1 }
    )

    var registrations: PrivacyRegistrations {
        PrivacyRegistrations(
            items: { self.items },
            section: { self.section },
            spaces: { self.spaces },
            isBuiltIn: { self.builtIns.contains($0) }
        )
    }

    /// sender holds an item, the hidden section and a Spaces watch, as its three registering routes leave them.
    func registerAll(_ sender: String, item: String) {
        items.hold(item, for: sender)
        section.hold(for: sender)
        spaces.watch(sender: sender)
    }

    func holdsAnything(_ sender: String) -> Bool {
        items.senders.contains(sender) || section.senders.contains(sender) || spaces.watchers.contains(sender)
    }
}

/// What closes an inline Always Hidden on its own.
enum AlwaysHiddenCloseCause: String, CaseIterable, Sendable {
    /// The automatic rehide (#482).
    case rehide
    /// Always Hidden's unlock runs out (`expire`, #485).
    case lapse
    /// Every grant ends: the screen locks, the Mac or its displays sleep, a user switch, a lock turned on
    /// (`relockAndHide`, #485).
    case relock
}

struct HeldHiddenSetup {
    let world: HeldHiddenWorld
    let gate: RevealGate
    let clock: RevealLockClock
    let script: RevealLockScript
    let holds: HeldSectionReveals
}

/// The suites where Always Hidden opens inline over a held Hidden and closes again.
@MainActor
protocol HeldHiddenScenario {}

extension HeldHiddenScenario {
    typealias Cause = AlwaysHiddenCloseCause
    typealias Setup = HeldHiddenSetup

    /// A world whose bar follows the controller's shows and closes, with Always Hidden turned on.
    func world() -> HeldHiddenWorld {
        let world = HeldHiddenWorld()
        world.appState.settings.layout.enableAlwaysHiddenSection = true
        world.controller.onShow = { [unowned world] in world.publish($0) }
        world.controller.onHideRevealedSections = { [unowned world] in world.publish(nil) }
        return world
    }

    /// That world, a gate locking sections (unlocked now) attached to the manager, and the holds' real show.
    func setUp(locking sections: [MenuBarSectionName] = [.alwaysHidden]) async throws -> Setup {
        let world = world()
        let script = RevealLockScript()
        let clock = RevealLockClock()
        let gate = RevealLockFixture.gate(script, clock, try RevealLockFixture.defaults(), locking: sections)
        world.manager.revealGate = gate
        gate.attach(world.manager)
        #expect(await gate.unlock(sections))
        let holds = HeldSectionReveals.make(for: world.manager)
        holds.makeCurrent()
        return Setup(world: world, gate: gate, clock: clock, script: script, holds: holds)
    }

    /// The person opens a section on the bar. Always Hidden shows Hidden with it.
    func open(_ section: MenuBarSection.Name, _ world: HeldHiddenWorld) {
        world.manager.section(withName: section)?.show(forcingInline: true, origin: .request)
    }

    func close(_ setup: Setup, by cause: Cause) {
        switch cause {
        case .rehide:
            RehideController.Environment.live(appState: setup.world.appState).hideEverySection()
        case .lapse:
            setup.clock.advance(RevealGate.longestUnlock + .seconds(1))
            setup.gate.expire()
        case .relock:
            setup.gate.relockAndHide()
        }
    }
}

extension PrivacyStores {
    /// An approvals context on these stores that withdraws from registrations.
    func context(
        registrations: PrivacyRegistrations,
        write: @escaping @MainActor (Any, Defaults.Key) throws -> Void = { Defaults.set($0, forKey: $1) },
        read: @escaping @MainActor () -> Link.StoredApprovals = { Link.StoredApprovals.read() }
    ) -> Link.Context {
        var context = context(write: write, read: read)
        context.registrations = registrations
        return context
    }

    /// Seeds the approvals list with rows, each team-pinned, and the switch on.
    static func seed(_ rows: [String], team: String = "TEAMA00001") throws {
        Defaults.set(rows, forKey: .settingsURIWhitelist)
        var teams: [String: String] = [:]
        for row in rows { teams[row] = team }
        try Defaults.set(JSONEncoder().encode(teams), forKey: .settingsURISigningIdentities)
        try Defaults.set(JSONEncoder().encode([String: String]()), forKey: .settingsURICodeHashes)
        Defaults.set(true, forKey: .settingsURIEnabled)
    }
}
