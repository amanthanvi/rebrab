//
//  StandardHidingLaunchTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import MenuBarControl

/// The CLI's holder widens its allow list as apps start. Launch notices skip menu bar apps (LSUIElement), so it
/// watches the running list (#210).
@MainActor
@Suite("Standard hiding hears every app start")
struct StandardHidingLaunchTests {
    @Test("A change to the running list applies again, and the watch lives from observeLaunches to stop")
    func runningListChangeReapplies() {
        let hiding = StandardHiding()
        var reapplied = 0
        hiding.reapply = { _ in reapplied += 1 }
        #expect(!hiding.isObservingLaunches)
        hiding.observeLaunches()
        hiding.observeLaunches()
        #expect(hiding.isObservingLaunches, "watching, once")
        hiding.runningApplicationsChanged()
        #expect(reapplied == 1)
        hiding.stop()
        #expect(!hiding.isObservingLaunches)
    }
}
