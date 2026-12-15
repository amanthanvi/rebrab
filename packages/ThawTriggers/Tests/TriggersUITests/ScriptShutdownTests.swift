//
//  ScriptShutdownTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import Testing
@_spi(Testing) import ThawModuleKit
@testable import ThawTriggers

@MainActor
@Suite("Trigger script shutdown", .serialized)
struct ScriptShutdownTests {
    @Test("Quitting Triggers stops an outstanding command")
    func normalQuitStopsCommands() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let marker = directory.appending(path: "started")
        let release = directory.appending(path: "release")
        let running = Task.detached {
            await BoundedCommand.run(
                [
                    "/bin/sh", "-c", "echo started > \"$1\"; while [ ! -e \"$2\" ]; do sleep 0.05; done; echo missed",
                    "fixture", marker.path, release.path,
                ],
                timeout: 20
            )
        }
        defer {
            running.cancel()
            BoundedCommand.resumeForTesting()
        }
        let deadline = ContinuousClock.now + .seconds(15)
        while !FileManager.default.fileExists(atPath: marker.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(FileManager.default.fileExists(atPath: marker.path))

        TriggersAppDelegate().applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        try Data().write(to: release)

        #expect(await running.value == nil)
    }

    @Test("The module installs and retains its SIGTERM cleanup before importing triggers")
    func installsSignalCleanupAtLaunch() throws {
        let package = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: package.appending(path: "Sources/ThawTriggers/TriggersAppDelegate.swift"), encoding: .utf8)
        let launch = try #require(source.range(of: "func applicationDidFinishLaunching("))
        let install = try #require(source.range(of: "terminationSignal = BoundedCommand.stopOnSIGTERM()"))
        let load = try #require(source.range(of: "TriggerStore.importFromThaw("))
        #expect(launch.lowerBound < install.lowerBound && install.lowerBound < load.lowerBound)
    }
}
