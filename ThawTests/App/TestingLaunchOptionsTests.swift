//
//  TestingLaunchOptionsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

struct TestingLaunchOptionsTests {
    private let flag = TestingLaunchOptions.skipOnboardingArgument

    @Test("The flag counts only with a true value after it")
    func needsATrueValue() {
        #expect(TestingLaunchOptions.isRequested(flag, in: ["Rebrab", flag, "YES"]))
        #expect(TestingLaunchOptions.isRequested(flag, in: ["Rebrab", flag, "true"]))
        #expect(TestingLaunchOptions.isRequested(flag, in: ["Rebrab", flag, "1"]))
        #expect(!TestingLaunchOptions.isRequested(flag, in: ["Rebrab", flag, "NO"]))
        #expect(!TestingLaunchOptions.isRequested(flag, in: ["Rebrab", flag]))
        #expect(!TestingLaunchOptions.isRequested(flag, in: ["Rebrab"]))
    }

    @Test("A test run, launched without the flags, does not skip onboarding or make Now Playing give up")
    func offWithoutTheFlag() {
        #expect(!TestingLaunchOptions.skipsOnboarding)
        #expect(!TestingLaunchOptions.forcesNowPlayingGiveUp)
    }

    @Test("No item capture needs a true value, and a test run passes none")
    func noItemCapture() {
        let flag = TestingLaunchOptions.noItemCaptureArgument
        #expect(flag == "-RebrabNoItemCaptureForTesting")
        #expect(TestingLaunchOptions.isRequested(flag, in: ["Rebrab", flag, "YES"]))
        #expect(!TestingLaunchOptions.isRequested(flag, in: ["Rebrab", flag, "NO"]))
        #expect(!TestingLaunchOptions.isRequested(flag, in: ["Rebrab", flag]))
        #expect(!TestingLaunchOptions.isRequested(flag, in: ["Rebrab", "-RebrabSkipOnboardingForTesting", "YES"]))
        #expect(!TestingLaunchOptions.refusesItemCapture)
    }

    @MainActor
    @Test("The Settings pane argument names a listed pane, or nothing")
    func settingsPane() {
        let flag = TestingLaunchOptions.openSettingsPaneArgument
        #expect(TestingLaunchOptions.settingsPane(in: ["Rebrab", flag, "Notch"]) == (NotchModuleRegistry.offersSuite ? .notch : .general))
        #expect(TestingLaunchOptions.settingsPane(in: ["Rebrab", flag, "Advanced"]) == .menuBarLayout, "a retired name opens where its settings went")
        #expect(TestingLaunchOptions.settingsPane(in: ["Rebrab", flag, "NoSuchPane"]) == nil)
        #expect(TestingLaunchOptions.settingsPane(in: ["Rebrab", flag]) == nil)
        #expect(TestingLaunchOptions.settingsPane(in: ["Rebrab"]) == nil)
        #expect(TestingLaunchOptions.openSettingsPane == nil, "a test run passes no pane")
    }

    @Test("The Search argument gives its query, trimmed, and nothing for a missing, blank or flag value")
    func searchQuery() {
        let flag = TestingLaunchOptions.openSearchArgument
        #expect(TestingLaunchOptions.searchQuery(in: ["Rebrab", flag, "GA2"]) == "GA2")
        #expect(TestingLaunchOptions.searchQuery(in: ["Rebrab", flag, " Gate A "]) == "Gate A")
        #expect(TestingLaunchOptions.searchQuery(in: ["Rebrab", flag, "  "]) == nil)
        #expect(TestingLaunchOptions.searchQuery(in: ["Rebrab", flag, "-RebrabSkipOnboardingForTesting", "YES"]) == nil, "the next flag isn't a query")
        #expect(TestingLaunchOptions.searchQuery(in: ["Rebrab", flag]) == nil)
        #expect(TestingLaunchOptions.searchQuery(in: ["Rebrab"]) == nil)
        #expect(TestingLaunchOptions.openSearchQuery == nil, "a test run passes no query")
    }

    @Test("The ownerless press argument gives its identifier, trimmed, and nothing for a missing, blank or flag value")
    func pressOwnerless() {
        let flag = TestingLaunchOptions.pressOwnerlessArgument
        #expect(TestingLaunchOptions.pressOwnerlessIdentifier(in: ["Rebrab", flag, "com.example.gate:GE1"]) == "com.example.gate:GE1")
        #expect(TestingLaunchOptions.pressOwnerlessIdentifier(in: ["Rebrab", flag, " com.example.gate:GE1 "]) == "com.example.gate:GE1")
        #expect(TestingLaunchOptions.pressOwnerlessIdentifier(in: ["Rebrab", flag, "  "]) == nil)
        #expect(TestingLaunchOptions.pressOwnerlessIdentifier(in: ["Rebrab", flag, "-RebrabSkipOnboardingForTesting", "YES"]) == nil)
        #expect(TestingLaunchOptions.pressOwnerlessIdentifier(in: ["Rebrab", flag]) == nil)
        #expect(TestingLaunchOptions.pressOwnerlessIdentifier == nil, "a test run presses nothing")
    }

    @Test("The reveal argument gives whole seconds from 1 to 600, and nothing else")
    func revealDelay() {
        let flag = TestingLaunchOptions.revealSystemBarArgument
        #expect(TestingLaunchOptions.revealDelay(in: ["Rebrab", flag, "45"]) == .seconds(45))
        #expect(TestingLaunchOptions.revealDelay(in: ["Rebrab", flag, "1"]) == .seconds(1))
        #expect(TestingLaunchOptions.revealDelay(in: ["Rebrab", flag, "600"]) == .seconds(600))
        for bad in ["0", "601", "-5", "2.5", "soon", ""] {
            #expect(TestingLaunchOptions.revealDelay(in: ["Rebrab", flag, bad]) == nil, "\(bad)")
        }
        #expect(TestingLaunchOptions.revealDelay(in: ["Rebrab", flag]) == nil)
        #expect(TestingLaunchOptions.revealDelay(in: ["Rebrab"]) == nil)
        #expect(TestingLaunchOptions.revealSystemBarDelay == nil, "a test run asks for no reveal")
    }

    @Test("-RebrabMeasureFullScreenSignalAfter reads whole seconds from 1 to 600, and a test run asks for no measurement")
    func measureDelay() {
        let flag = TestingLaunchOptions.measureFullScreenSignalArgument
        #expect(TestingLaunchOptions.wholeSeconds(after: flag, in: ["Rebrab", flag, "30"]) == .seconds(30))
        #expect(TestingLaunchOptions.wholeSeconds(after: flag, in: ["Rebrab", flag, "0"]) == nil)
        #expect(TestingLaunchOptions.wholeSeconds(after: flag, in: ["Rebrab", flag, "601"]) == nil)
        #expect(TestingLaunchOptions.measureFullScreenSignalDelay == nil)
    }

    @Test("-RebrabSeedProfilesForTesting reads trimmed names, each once and at most 4, and a test run seeds none")
    func seedProfileNames() {
        let flag = TestingLaunchOptions.seedProfilesArgument
        #expect(TestingLaunchOptions.profileNames(in: ["Rebrab", flag, "Live A, Live B"]) == ["Live A", "Live B"])
        #expect(TestingLaunchOptions.profileNames(in: ["Rebrab", flag, "A,,A, ,B"]) == ["A", "B"])
        #expect(TestingLaunchOptions.profileNames(in: ["Rebrab", flag, "A,B,C,D,E"]) == ["A", "B", "C", "D"])
        #expect(TestingLaunchOptions.profileNames(in: ["Rebrab", flag, "-RebrabSkipOnboardingForTesting"]).isEmpty, "another flag isn't a name")
        #expect(TestingLaunchOptions.profileNames(in: ["Rebrab", flag]).isEmpty)
        #expect(TestingLaunchOptions.seedProfileNames.isEmpty)
    }

    @Test("-RebrabFocusProfileForTesting reads a trimmed profile name and -RebrabFocusEndAfter's seconds, and a test run starts no Focus")
    func focusForTesting() {
        let flag = TestingLaunchOptions.focusProfileArgument, end = TestingLaunchOptions.focusEndAfterArgument
        let length = TestingLaunchOptions.focusDefaultLength
        #expect(TestingLaunchOptions.focus(in: ["Rebrab", flag, " Live A ", end, "12"]) == .init(profileName: "Live A", endAfter: .seconds(12)))
        #expect(TestingLaunchOptions.focus(in: ["Rebrab", flag, "Live A"]) == .init(profileName: "Live A", endAfter: length))
        for bad in ["0", "601", "soon"] {
            #expect(TestingLaunchOptions.focus(in: ["Rebrab", flag, "Live A", end, bad])?.endAfter == length, "\(bad) isn't a length")
        }
        #expect(TestingLaunchOptions.focus(in: ["Rebrab", flag, "-RebrabSkipOnboardingForTesting", "YES"]) == nil, "another flag isn't a name")
        #expect(TestingLaunchOptions.focus(in: ["Rebrab", flag, "  "]) == nil)
        #expect(TestingLaunchOptions.focus(in: ["Rebrab", flag]) == nil)
        #expect(TestingLaunchOptions.focus(in: ["Rebrab", end, "12"]) == nil, "a length alone starts nothing")
        #expect(TestingLaunchOptions.focusForTesting == nil)
    }

    @Test("The settings process gets the capture refusal and the write scope the app was given, and nothing else")
    func settingsChildArguments() {
        let refusal = TestingLaunchOptions.noItemCaptureArgument, scope = TestingWriteScope.argument
        #expect(TestingLaunchOptions.settingsChildArguments(from: ["Rebrab", refusal, "yes", scope, "a.b,c.d"]) == [refusal, "YES", scope, "a.b,c.d"])
        #expect(TestingLaunchOptions.settingsChildArguments(from: ["Rebrab", scope, "a.b"]) == [scope, "a.b"])
        #expect(TestingLaunchOptions.settingsChildArguments(from: ["Rebrab", refusal, "NO"]).isEmpty, "a false value refuses nothing")
        #expect(TestingLaunchOptions.settingsChildArguments(from: ["Rebrab", refusal]).isEmpty, "the flag alone refuses nothing")
        let others = ["Rebrab", "-RebrabSkipOnboardingForTesting", "YES", "-RebrabNotchCrashOnStart", "Shelf", TestingLaunchOptions.openSettingsPaneArgument, "Tools"]
        #expect(TestingLaunchOptions.settingsChildArguments(from: others).isEmpty, "other testing arguments stay with the app")
        #expect(TestingLaunchOptions.settingsChildArguments(from: ProcessInfo.processInfo.arguments).isEmpty, "a test run passes none")
    }

    @Test("Seeding goes into an empty list, switches when exactly the seeded profiles are saved, and otherwise does nothing")
    func seedStep() {
        let names = ["Live A", "Live B"]
        #expect(TestingLaunchOptions.seedStep(saved: [], names: names) == .seed)
        #expect(TestingLaunchOptions.seedStep(saved: ["Live B", "Live A"], names: names) == .switchToLast)
        #expect(TestingLaunchOptions.seedStep(saved: ["Live A"], names: names) == .refuse, "one is missing")
        #expect(TestingLaunchOptions.seedStep(saved: ["Live A", "Live B", "Work"], names: names) == .refuse, "a profile of the user's")
        #expect(TestingLaunchOptions.seedStep(saved: ["Work", "Home"], names: names) == .refuse)
    }

    @Test("-RebrabSpotlightItem reads a trimmed identifier, not an empty value or another flag, and a test run lights none")
    func spotlightItem() {
        let flag = TestingLaunchOptions.spotlightItemArgument
        #expect(TestingLaunchOptions.spotlightIdentifier(in: ["Rebrab", flag, " com.example.app:Item "]) == "com.example.app:Item")
        #expect(TestingLaunchOptions.spotlightIdentifier(in: ["Rebrab", flag, ""]) == nil)
        #expect(TestingLaunchOptions.spotlightIdentifier(in: ["Rebrab", flag, "-RebrabSkipOnboardingForTesting"]) == nil)
        #expect(TestingLaunchOptions.spotlightIdentifier(in: ["Rebrab", flag]) == nil)
        #expect(TestingLaunchOptions.spotlightItemIdentifier == nil)
    }

    @Test("A test run asks for no notch preview")
    func noPreviewInTests() {
        #expect(TestingLaunchOptions.notchPreviewModule == nil)
        #expect(TestingLaunchOptions.value(after: "-RebrabNotchPreviewOnStart", in: ["Rebrab", "-RebrabNotchPreviewOnStart", "nowPlaying"]) == "nowPlaying")
    }

    @Test("A Debug sender override reads only a non-empty bundleId query item")
    func manualSender() throws {
        let url = try #require(URL(string: "rebrab://set?key=x&value=y&bundleId=com.example.tool"))
        #expect(TestingLaunchOptions.manualSenderBundleIdentifier(in: url) == "com.example.tool")
        let empty = try #require(URL(string: "rebrab://set?bundleId="))
        #expect(TestingLaunchOptions.manualSenderBundleIdentifier(in: empty) == nil)
        let none = try #require(URL(string: "rebrab://set?key=x"))
        #expect(TestingLaunchOptions.manualSenderBundleIdentifier(in: none) == nil)
    }
}
