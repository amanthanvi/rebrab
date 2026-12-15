//
//  NowPlayingLaunchOptionsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Testing
@testable import Thaw

@MainActor
struct NowPlayingLaunchOptionsTests {
    @Test("The Debug give-up option is off unless passed")
    func giveUpOption() {
        #expect(TestingLaunchOptions.isRequested("-RebrabNowPlayingForceGiveUp", in: ["x", "-RebrabNowPlayingForceGiveUp", "YES"]))
        #expect(!TestingLaunchOptions.forcesNowPlayingGiveUp)
    }
}
