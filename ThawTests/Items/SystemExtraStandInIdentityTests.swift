//
//  SystemExtraStandInIdentityTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Testing
@testable import Thaw

/// The layout identifier each stand-in's status item gets.
@MainActor
@Suite("System extra stand-in identity")
struct SystemExtraStandInIdentityTests {
    /// The autosave names ExtraRole in ThawExtraHelper gives each helper's item.
    @Test("Each stand-in's layout identifier is its bundle followed by the helper's autosave name", arguments: [
        (SystemExtraStandIn.focus, "Thaw.Extra.Focus"),
        (.timeMachine, "Thaw.Extra.TimeMachine"),
        (.timer, "Thaw.Extra.Timer"),
        (.airDrop, "Thaw.Extra.AirDrop"),
        (.nowPlaying, "Thaw.Extra.NowPlaying"),
        (.userSwitcher, "Thaw.Extra.UserSwitcher"),
        (.textInput, "Thaw.Extra.TextInput"),
        (.space, "Thaw.Extra.Space"),
    ])
    func itemIdentifier(standIn: SystemExtraStandIn, autosaveName: String) {
        #expect(standIn.itemIdentifier == "\(standIn.bundleIdentifier):\(autosaveName)")
    }
}
