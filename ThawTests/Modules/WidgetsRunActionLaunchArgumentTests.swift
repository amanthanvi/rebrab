//
//  WidgetsRunActionLaunchArgumentTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// The Debug-only argument the app hands the Widgets module: once, only to that module, only when the launcher gave it.
@MainActor
@Suite("Widgets run-action launch argument")
struct WidgetsRunActionLaunchArgumentTests {
    private static let name = "-RebrabWidgetsRunActionOnStart"
    private static let value = "C0230000-0000-4000-8000-000000000023/doc"

    #if DEBUG
        @Test("The Widgets module is handed the flag and its value on its first start")
        func passesToWidgets() {
            let result = WidgetsRunActionLaunchArgument.arguments(
                forWidgetsModule: true, hostArguments: ["Rebrab", Self.name, Self.value], alreadyPassed: false
            )
            #expect(result == [Self.name, Self.value])
        }

        @Test("Another module, a later start and a launch without the flag are handed nothing")
        func passesNothingElse() {
            let given = ["Rebrab", Self.name, Self.value]
            #expect(WidgetsRunActionLaunchArgument.arguments(forWidgetsModule: false, hostArguments: given, alreadyPassed: false).isEmpty)
            #expect(WidgetsRunActionLaunchArgument.arguments(forWidgetsModule: true, hostArguments: given, alreadyPassed: true).isEmpty)
            #expect(WidgetsRunActionLaunchArgument.arguments(forWidgetsModule: true, hostArguments: ["Rebrab"], alreadyPassed: false).isEmpty)
            #expect(WidgetsRunActionLaunchArgument.arguments(forWidgetsModule: true, hostArguments: ["Rebrab", Self.name], alreadyPassed: false).isEmpty)
        }

        @Test("The live rule gives the value out once for each run: a module that isn't Widgets never uses it up, and a second start gets nothing")
        func liveGivesItOnce() throws {
            let widgets = try Self.moduleBundle(identifier: "widgets")
            let triggers = try Self.moduleBundle(identifier: "triggers")
            defer { [widgets, triggers].forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) } }
            let given = ["Rebrab", Self.name, Self.value]
            #expect(WidgetsRunActionLaunchArgument.forLaunch(of: triggers, hostArguments: given).isEmpty)
            #expect(WidgetsRunActionLaunchArgument.forLaunch(of: widgets, hostArguments: given) == [Self.name, Self.value])
            #expect(WidgetsRunActionLaunchArgument.forLaunch(of: widgets, hostArguments: given).isEmpty, "a restart passes nothing")
        }

        @Test("The background module launch carries the extra arguments")
        func launchCarriesThem() {
            let configuration = ModuleHost.launchConfiguration(extraArguments: [Self.name, Self.value])
            #expect(configuration.arguments == [Self.name, Self.value] + HelperLanguage.arguments())
            #expect(ModuleHost.launchConfiguration().arguments == HelperLanguage.arguments())
        }

        private static func moduleBundle(identifier: String) throws -> URL {
            let folder = FileManager.default.temporaryDirectory.appending(path: "rebrab-launcharg-\(UUID().uuidString)")
            let bundle = folder.appending(path: "\(identifier).app/Contents", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
            let info: [String: Any] = ["CFBundleIdentifier": "com.example.\(identifier)", "ThawModuleIdentifier": identifier]
            try (info as NSDictionary).write(to: bundle.appending(path: "Info.plist"))
            return folder.appending(path: "\(identifier).app")
        }
    #endif
}
