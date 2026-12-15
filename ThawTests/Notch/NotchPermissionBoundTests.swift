//
//  NotchPermissionBoundTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
import SwiftUI
import Testing
@testable import Thaw

/// A module whose declaration changes while it runs, within a fixed bound, as the HUDs' Bluetooth does.
@MainActor
private final class BoundModule: NotchModule {
    static let moduleID: ModuleID = "bounded"
    static let mayRequest: [NotchPermission]? = [.location, .bluetooth]
    static var contexts: [NotchModuleContext] = []
    let id: ModuleID = BoundModule.moduleID
    var permissions: [NotchPermission] = []

    func start(context: NotchModuleContext) throws {
        Self.contexts.append(context)
    }

    func stop() {}
}

/// What a module may ask for (S10, #123): only inside its fixed bound and its live declaration both,
/// and only through the context of the instance running now.
@MainActor
@Suite(.serialized, .scratchDefaults)
struct NotchPermissionBoundTests {
    private let suiteName = "NotchPermissionBoundTests.\(UUID().uuidString)"

    private func suite(_ asked: @escaping (NotchPermission) -> Void) -> NotchSuiteController {
        let store = UserDefaults(suiteName: suiteName)!
        let settings = NotchSettings(store: store)
        settings.isEnabled = true
        settings.enabledModules = [BoundModule.moduleID]
        let entry = NotchModuleEntry(type: BoundModule.self, name: "Bounded", summary: "Bounded", systemImage: "circle", hasLanded: true, make: { BoundModule() })
        let suite = NotchSuiteController(
            settings: settings,
            safeMode: NotchSafeMode(store: store, launchID: UUID().uuidString),
            modules: [entry],
            markerWait: {},
            screens: { [] },
            usesSystemPermissions: false
        )
        suite.requestPermission = { permission in
            asked(permission)
            return true
        }
        return suite
    }

    private func cleanUp(_ suite: NotchSuiteController) {
        suite.prepareForTermination()
        BoundModule.contexts = []
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
    }

    @Test("The rule: inside the bound, or without one the declaration at start, and the live declaration both")
    func rule() {
        #expect(NotchSuiteController.mayRequest(.bluetooth, bound: [.bluetooth], atStart: [], live: [.bluetooth]))
        #expect(!NotchSuiteController.mayRequest(.bluetooth, bound: [.bluetooth], atStart: [], live: []))
        #expect(!NotchSuiteController.mayRequest(.calendars, bound: [.bluetooth], atStart: [], live: [.calendars]))
        #expect(NotchSuiteController.mayRequest(.location, bound: nil, atStart: [.location], live: [.location]))
        #expect(!NotchSuiteController.mayRequest(.location, bound: nil, atStart: [.location], live: []), "Withdrawn since start: refused without a bound too")
        #expect(!NotchSuiteController.mayRequest(.calendars, bound: nil, atStart: [.location], live: [.calendars]))
    }

    @Test("A request outside the bound is refused even once the declaration grows; inside it, it waits for the declaration")
    func bound() async throws {
        var asked: [NotchPermission] = []
        let suite = suite { asked.append($0) }
        defer { cleanUp(suite) }
        suite.startForTesting()
        let module = try #require(suite.running[BoundModule.moduleID] as? BoundModule)
        let context = try #require(BoundModule.contexts.last)
        module.permissions = [.calendars]
        _ = await context.requestPermission(.calendars)
        #expect(asked.isEmpty, "Outside the bound")
        _ = await context.requestPermission(.bluetooth)
        #expect(asked.isEmpty, "Inside the bound, not yet declared")
        module.permissions = [.bluetooth]
        _ = await context.requestPermission(.bluetooth)
        #expect(asked == [.bluetooth])
    }

    @Test("A context kept across a restart can't ask with the new instance's declaration")
    func restart() async throws {
        var asked: [NotchPermission] = []
        let suite = suite { asked.append($0) }
        defer { cleanUp(suite) }
        suite.startForTesting()
        let oldModule = try #require(suite.running[BoundModule.moduleID] as? BoundModule)
        let old = try #require(BoundModule.contexts.last)
        suite.settings.setModule(BoundModule.moduleID, enabled: false)
        suite.syncModules()
        suite.settings.setModule(BoundModule.moduleID, enabled: true)
        suite.syncModules()
        let replacement = try #require(suite.running[BoundModule.moduleID] as? BoundModule)
        oldModule.permissions = [.bluetooth]
        replacement.permissions = [.bluetooth]
        _ = await old.requestPermission(.bluetooth)
        #expect(asked.isEmpty, "Refused by identity: the old instance lives and declares it")
        let current = try #require(BoundModule.contexts.last)
        _ = await current.requestPermission(.bluetooth)
        #expect(asked == [.bluetooth])
        #expect(oldModule !== replacement)
        withExtendedLifetime(oldModule) {}
    }
}
