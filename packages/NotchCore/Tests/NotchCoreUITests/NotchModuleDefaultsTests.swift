//
//  NotchModuleDefaultsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
import SwiftUI
import Testing

@MainActor
@Suite("NotchModule defaults")
struct NotchModuleDefaultsTests {
    @Test("A module that implements only the required members gets empty extension points")
    func instanceDefaults() {
        let module = MinimalModule()
        #expect(module.id == "minimal")
        #expect(module.permissions.isEmpty)
        #expect(module.compactView(for: ActivityID(module: "minimal", key: "a"), lane: .trailing) == nil)
        #expect(module.bannerView(for: ActivityID(module: "minimal", key: "a")) == nil)
        #expect(module.trayPage == nil)
        #expect(module.settingsView() == nil)
        #expect(module.hotkeyActions.isEmpty)
        #expect(module.menuCommands.isEmpty)
        #expect(module.searchProviders.isEmpty)
    }

    @Test("Static metadata defaults to no hosts, no acknowledgement and no drops")
    func staticDefaults() {
        #expect(MinimalModule.moduleID == "minimal")
        #expect(MinimalModule.networkHosts.isEmpty)
        #expect(MinimalModule.acknowledgement == nil)
        #expect(!MinimalModule.acceptsDrops)
    }

    @Test("Static metadata a module declares reads through its metatype")
    func staticOverrides() {
        let type: any NotchModule.Type = DeclaringModule.self
        #expect(type.moduleID == "declaring")
        #expect(type.networkHosts == ["api.example.com"])
        #expect(type.acknowledgement == NotchAcknowledgement(text: "Example data"))
        #expect(type.acceptsDrops == true)
    }

    @Test("The instance ID follows the static ID")
    func instanceIDFollowsStatic() {
        let module: any NotchModule = DeclaringModule()
        #expect(module.id == "declaring")
        #expect(type(of: module).moduleID == module.id)
    }
}

@MainActor
private final class MinimalModule: NotchModule {
    static let moduleID: ModuleID = "minimal"

    func start(context _: NotchModuleContext) throws {
        // Nothing to start.
    }

    func stop() {
        // Nothing to stop.
    }
}

@MainActor
private final class DeclaringModule: NotchModule {
    static let moduleID: ModuleID = "declaring"
    static let networkHosts = ["api.example.com"]
    static let acknowledgement: NotchAcknowledgement? = NotchAcknowledgement(text: "Example data")
    static let acceptsDrops = true
    func start(context _: NotchModuleContext) throws {
        // Nothing to start.
    }

    func stop() {
        // Nothing to stop.
    }
}
