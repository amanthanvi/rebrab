//
//  OutsideApplicationsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Testing
@testable import Thaw

/// MB-SEC-025: which apps Standard hiding takes off the bar whenever it hides anything.
@Suite("Apps outside /Applications")
struct OutsideApplicationsTests {
    @Test("An app run from outside /Applications is affected; one in /Applications, Apple's, Rebrab's or one with no known location isn't", arguments: [
        ("/Users/someone/Library/Application Support/Launcher/Agent.app", "com.example.agent", true),
        ("/Users/someone/Applications/Tool.app", "com.example.tool", true),
        ("/Users/someone/Downloads/Thing.app", "com.example.thing", true),
        ("/Applications/Tool.app", "com.example.tool", false),
        ("/Applications/Utilities/Tool.app", "com.example.tool", false),
        ("/Applications/../Users/someone/Tool.app", "com.example.tool", true),
        ("/System/Library/CoreServices/Agent.app", "com.example.agent", false),
        ("/Users/someone/Apps/Mail.app", "com.apple.mail", false),
        ("/Users/someone/build/Rebrab.app", "com.amanthanvi.rebrab.dev", false),
        ("/Users/someone/build/Rebrab.app/Contents/Library/Helper.app", "com.amanthanvi.rebrab.dev.helper", false),
    ])
    func affected(path: String, bundleID: String, expected: Bool) {
        #expect(OutsideApplications.isAffected(bundlePath: path, bundleID: bundleID, ownBundleID: "com.amanthanvi.rebrab.dev") == expected)
    }

    @Test("Rebrab itself is affected when it runs from outside /Applications, which takes its own icon off the bar", arguments: [
        ("/Users/someone/barber/.build/m2-s2/apps/main/Rebrab.app", true),
        ("/Users/someone/Downloads/Rebrab.app", true),
        ("/Volumes/Rebrab/Rebrab.app", true),
        ("/Applications/Rebrab.app", false),
        ("/Applications/RebrabFixtures/Rebrab.app", false),
    ])
    func rebrabItself(path: String, expected: Bool) {
        #expect(OutsideApplications.isRebrabAffected(bundlePath: path) == expected)
    }

    @Test("No known location is no warning")
    func unknownLocation() {
        #expect(!OutsideApplications.isAffected(bundlePath: nil, bundleID: "com.example.agent", ownBundleID: nil))
    }
}
