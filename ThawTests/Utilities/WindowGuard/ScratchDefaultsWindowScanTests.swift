//
//  ScratchDefaultsWindowScanTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Testing
@testable import Thaw

/// `.scratchDefaults` carries the window scan and the focus check, since Swift Testing has no hook that runs after every test.
@Suite("A suite with scratch defaults has the window scan", .scratchDefaults)
struct ScratchDefaultsWindowScanTests {
    @Test("Its tests run inside WindowsOffDesktopTrait's scope")
    func scanIsInScope() {
        #expect(WindowsOffDesktopTrait.isActive)
    }
}
