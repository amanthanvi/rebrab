//
//  OwnStatusBarTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import Testing
@testable import Thaw

/// A hosted test run with the previews flag puts no item on the Mac's menu bar (#215), and every
/// other launch uses the system bar as before.
@MainActor
@Suite("OwnStatusBar")
struct OwnStatusBarTests {
    @Test("Either Xcode flag makes a Debug process a preview run, and nothing else does")
    func previewRunFlags() {
        #expect(PreviewRun.isActive(environment: ["XCODE_RUNNING_FOR_PREVIEWS": "1"]))
        #expect(PreviewRun.isActive(environment: ["XCODE_RUNNING_FOR_PLAYGROUNDS": "1"]))
        #expect(!PreviewRun.isActive(environment: [:]))
        #expect(!PreviewRun.isActive(environment: ["XCODE_RUNNING_FOR_PREVIEWS": "0"]))
        // A test host alone is not a preview run: a run without the flag draws on the real bar.
        #expect(!PreviewRun.isActive(environment: ["XCTestConfigurationFilePath": "/x"]))
    }

    @Test("Without the flag the bar is the system's; with it, one of its own")
    func barForEnvironment() {
        #expect(OwnStatusBar.bar(environment: [:]) === NSStatusBar.system)
        #expect(OwnStatusBar.bar(environment: ["XCTestConfigurationFilePath": "/x"]) === NSStatusBar.system)
        #expect(OwnStatusBar.bar(environment: ["XCODE_RUNNING_FOR_PREVIEWS": "1"]) !== NSStatusBar.system)
    }

    @Test("This process uses the system bar exactly when it isn't a preview run")
    func barForThisProcess() {
        if DrawingAvailability.isPreviewRun {
            #expect(OwnStatusBar.bar !== NSStatusBar.system)
        } else {
            #expect(OwnStatusBar.bar === NSStatusBar.system)
        }
    }

    @Test(
        "A preview run's items are real status items, kept off the system bar",
        .enabled(if: DrawingAvailability.isPreviewRun, "without the flag this would put an item on the real bar")
    )
    func standInItem() throws {
        let item = OwnStatusBar.statusItem(withLength: 0)
        defer { OwnStatusBar.remove(item) }
        let bar = try #require(item.statusBar)
        #expect(bar === OwnStatusBar.bar)
        #expect(bar !== NSStatusBar.system)
        item.length = 12
        #expect(item.length == 12)
        item.isVisible = false
        #expect(!item.isVisible)
    }

    /// Lines in the app's sources that make, remove or own a status item other than through
    /// `OwnStatusBar`. Reading `NSStatusBar.system.thickness` puts nothing on the bar, so it's allowed.
    @Test("OwnStatusBar is the app's only route to NSStatusBar.system's items")
    func onlyCaller() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Thaw")
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        var offenders: [String] = []
        var scanned = 0
        for case let url as URL in files where url.pathExtension == "swift" && url.lastPathComponent != "OwnStatusBar.swift" {
            scanned += 1
            let lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: .newlines)
            for (index, line) in lines.enumerated() where Self.reachesTheBar(line) {
                offenders.append("\(url.lastPathComponent):\(index + 1)")
            }
        }
        #expect(scanned > 100, "the scan found the app's sources")
        #expect(offenders.isEmpty, "\(offenders)")
    }

    @Test("The scan catches each way past the seam")
    func scanCatches() {
        #expect(Self.reachesTheBar("let item = NSStatusBar.system.statusItem(withLength: 0)"))
        #expect(Self.reachesTheBar("NSStatusBar.system.removeStatusItem(item)"))
        #expect(Self.reachesTheBar("let bar = NSStatusBar.system"))
        #expect(Self.reachesTheBar("let bar = NSStatusBar()"))
        #expect(Self.reachesTheBar("bar.statusItem(withLength: 4)"))
        #expect(!Self.reachesTheBar("let item = OwnStatusBar.statusItem(withLength: 0)"))
        #expect(!Self.reachesTheBar("OwnStatusBar.remove(item)"))
        #expect(!Self.reachesTheBar("fallback: NSStatusBar.system.thickness"))
    }

    nonisolated static func reachesTheBar(_ line: String) -> Bool {
        let withoutAllowed = line
            .replacingOccurrences(of: "NSStatusBar.system.thickness", with: "")
            .replacingOccurrences(of: "OwnStatusBar.statusItem(withLength:", with: "")
            .replacingOccurrences(of: "OwnStatusBar.remove(", with: "")
        return withoutAllowed.contains("NSStatusBar.system")
            || withoutAllowed.contains("NSStatusBar()")
            || withoutAllowed.contains("statusItem(withLength:")
            || withoutAllowed.contains("removeStatusItem(")
    }
}

/// The app's one status-item scene, `WindowActionBridge`'s `MenuBarExtra`, isn't launched in a preview run,
/// so a hosted run with the flag makes no `NSSceneStatusItem` (#215); every other launch has it as before.
@MainActor
@Suite("Status item scenes")
struct StatusItemScenesTests {
    @Test("Without the flag the app launches every scene; with it, the windows alone")
    func choiceFollowsTheFlag() {
        #expect(AppScenes.choice(environment: [:]) == .full)
        #expect(AppScenes.choice(environment: ["XCTestConfigurationFilePath": "/x"]) == .full)
        #expect(AppScenes.choice(environment: ["XCODE_RUNNING_FOR_PREVIEWS": "1"]) == .withoutStatusItemScene)
        #expect(AppScenes.choice(environment: ["XCODE_RUNNING_FOR_PLAYGROUNDS": "1"]) == .withoutStatusItemScene)
    }

    @Test("This process launched the set its environment calls for")
    func launchedSet() {
        #expect(AppScenes.launched == (DrawingAvailability.isPreviewRun ? .withoutStatusItemScene : .full))
    }

    @Test("MenuBarExtra is only in WindowActionBridge, which only the full app and the Settings process use")
    func scenesAreGated() throws {
        let thaw = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Thaw")
        let files = try #require(FileManager.default.enumerator(at: thaw, includingPropertiesForKeys: nil))
        var extras: [String] = []
        var bridges: [String] = []
        for case let url as URL in files where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            if text.contains("MenuBarExtra(") { extras.append(url.lastPathComponent) }
            if text.contains("WindowActionBridge(") { bridges.append(url.lastPathComponent) }
        }
        #expect(extras == ["ThawWindow.swift"])
        // The Settings process is never started by a test host (SettingsProcessHost.isEnabled), so only the
        // app's own scene sets need the gate.
        #expect(Set(bridges) == ["ThawApp.swift", "SettingsProcessApp.swift"])
        let app = try String(contentsOf: thaw.appending(path: "App/ThawApp.swift"), encoding: .utf8)
        let previewApp = try #require(app.range(of: "struct PreviewRunApp: App {"))
        let previewEnd = try #require(app[previewApp.upperBound...].range(of: "\n}\n"))
        #expect(!app[previewApp.upperBound ..< previewEnd.lowerBound].contains("WindowActionBridge"), "the preview run's scenes leave the bridge out")
        let fullApp = try #require(app.range(of: "struct ThawApp: App {"))
        let fullEnd = try #require(app[fullApp.upperBound...].range(of: "\n}\n"))
        #expect(app[fullApp.upperBound ..< fullEnd.lowerBound].contains("WindowActionBridge("), "the full app keeps it")
    }
}
