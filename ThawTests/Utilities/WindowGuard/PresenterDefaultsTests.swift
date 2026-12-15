//
//  PresenterDefaultsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import Testing
@testable import Thaw

/// The app's own presenters that a test replaces so nothing is shown must still, by default, bring the window up and take
/// the keys: the seam may not quietly drop that in the app. Read from the source, since running them would do it.
@MainActor
@Suite("A window presenter's default still activates", .windowsOffDesktop)
struct PresenterDefaultsTests {
    private func source(_ relativePath: String) throws -> String {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0 ..< 4 { url.deleteLastPathComponent() }
        return try String(contentsOf: url.appending(path: relativePath), encoding: .utf8)
    }

    /// The text from the declaration to the end of its closing brace line.
    private func body(of declaration: String, in text: String) throws -> String {
        let start = try #require(text.range(of: declaration), "the declaration is there")
        let rest = text[start.lowerBound...]
        let end = try #require(rest.range(of: "\n    }\n"), "and it ends")
        return String(rest[..<end.upperBound])
    }

    @Test("The Layout window's default presenter orders the window front, makes it key and activates the app")
    func layoutDashboardDefault() throws {
        let text = try source("Thaw/Panels/LayoutDashboard/LayoutDashboardWindow.swift")
        let presenter = try body(of: "var present: @MainActor (NSWindow, AppState) -> Void", in: text)
        #expect(presenter.contains("window.makeKeyAndOrderFront(nil)"))
        #expect(presenter.contains("appState.activate(withPolicy: appState.userWindowActivationPolicy)"))
        #expect(text.components(separatedBy: "present(window, appState)").count - 1 == 2, "both ways in go through it")
    }

    @Test("A module window's default presenter activates the module and makes the window key and front")
    func moduleWindowDefault() throws {
        let text = try source("packages/ThawModuleKit/Sources/ThawModuleKit/ModuleWindowController.swift")
        let presenter = try body(of: "var present: (NSWindow) -> Void", in: text)
        #expect(presenter.contains("NSApp.activate()"))
        #expect(presenter.contains("window.makeKeyAndOrderFront(nil)"))
        #expect(text.contains("        present(window)\n"), "show() goes through it")
    }

    @Test("The confirmation capsule and the display overlays order front by default")
    func hudAndOverlayDefaults() throws {
        let hud = try source("Thaw/UI/RebrabHUD.swift")
        #expect(hud.contains("        panel.orderFrontRegardless()\n    }"), "the capsule's default")
        #expect(hud.contains("        present(panel)\n"), "show() goes through it")
        let overlay = try source("Thaw/Settings/SettingsPanes/Displays/DisplayIdentifyOverlay.swift")
        #expect(overlay.contains("        panel.orderFront(nil)\n    }"))
        #expect(overlay.contains("            present(panel)\n"))
    }
}
