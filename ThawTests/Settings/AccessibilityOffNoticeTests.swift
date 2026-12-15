//
//  AccessibilityOffNoticeTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Testing
@testable import Thaw

/// What Rebrab says when a grant goes while it runs (ONB-016, T5): Layout's banner and empty state, Privacy's line, the
/// relaunch a grant back may need, and the menu's section, which reads trust live.
@MainActor
@Suite("Accessibility off: notices", .serialized, .scratchDefaults)
struct AccessibilityOffNoticeTests {
    @Test("Layout's banner: macOS's own switch first, then Accessibility off, then items out of reach")
    func bannerRank() {
        func banner(denied: Bool, off: Bool, outOfReach: Bool) -> LayoutBanner? {
            LayoutBanner.mostSerious(
                isDeniedBySystem: denied, isAccessibilityOff: off, hasItemsOutOfReach: outOfReach, isOutOfRoom: true, hasScreenRecording: false
            )
        }
        #expect(banner(denied: true, off: true, outOfReach: true) == .deniedBySystem)
        #expect(banner(denied: false, off: true, outOfReach: true) == .accessibilityOff)
        #expect(banner(denied: false, off: false, outOfReach: true) == .outOfReach)
        #expect(!LayoutBanner.allowsTips(beside: .accessibilityOff))
    }

    @Test("Layout's empty bars say Accessibility first, then the dividers, then Screen Recording, and wait on no load without it")
    func overlayOrder() {
        typealias Problem = LayoutBarsLoading.Problem
        #expect(Problem.of(accessibility: false, controlItemsMissing: true, screenRecording: false) == .accessibilityOff)
        #expect(Problem.of(accessibility: true, controlItemsMissing: true, screenRecording: false) == .controlItemsMissing)
        #expect(Problem.of(accessibility: true, controlItemsMissing: false, screenRecording: false) == .noScreenRecording)
        #expect(Problem.of(accessibility: true, controlItemsMissing: false, screenRecording: true) == .unknown)
        #expect(LayoutBarsLoading.preloadPlan(hasItems: false, hasScreenRecordingPermission: true, hasAccessibility: false) == .resolveWithoutLoading)
        #expect(LayoutBarsLoading.preloadPlan(hasItems: false, hasScreenRecordingPermission: true) == .preload)
    }

    @Test("Privacy's line shows only for a grant lost while running")
    func privacyLine() {
        #expect(PrivacySettingsPane.lostWhileRunningLine(PermissionNotices()) == nil)
        #expect(PrivacySettingsPane.lostWhileRunningLine(PermissionNotices(screenRecordingPendingRelaunch: true, regainNeedsRelaunch: true)) == nil)
        #expect(PrivacySettingsPane.lostWhileRunningLine(PermissionNotices(accessibilityLost: true)) != nil)
        #expect(PrivacySettingsPane.lostWhileRunningLine(PermissionNotices(screenRecordingLost: true)) != nil)
    }

    @Test("A grant back while running asks for a relaunch, but not beside a warning that stops everything")
    func relaunchNotice() {
        let regain = PermissionNotices(regainNeedsRelaunch: true)
        let screenRecording = PermissionNotices(screenRecordingPendingRelaunch: true)
        #expect(LayoutBannerView.relaunchMessage(banner: nil, notices: PermissionNotices()) == nil)
        #expect(LayoutBannerView.relaunchMessage(banner: nil, notices: regain) != nil)
        #expect(LayoutBannerView.relaunchMessage(banner: .outOfReach, notices: screenRecording) != nil)
        #expect(LayoutBannerView.relaunchMessage(banner: .accessibilityOff, notices: regain) == nil)
        #expect(LayoutBannerView.relaunchMessage(banner: .deniedBySystem, notices: screenRecording) == nil)
    }

    @Test("The menu's section follows the live read, not the value held since launch, and only while the engine runs")
    func menuSection() throws {
        let appState = AppState()
        let title = String(localized: "Accessibility is off")
        func titles(trusted: Bool, held: Bool) -> [String] {
            appState.permissions.accessibility.adopt(held)
            return ControlItemMenuController.$trustOverride.withValue(trusted) {
                ControlItemMenuController(appState: appState).makeMenu().items.map(\.title)
            }
        }
        #expect(!titles(trusted: false, held: true).contains(title), "no engine, no section")
        appState.itemManager.appState = appState
        defer { appState.itemManager.appState = nil }
        let untrusted = titles(trusted: false, held: true)
        #expect(untrusted.contains(title))
        #expect(untrusted.contains(String(localized: "Open Privacy Settings…")))
        let line = try #require(ControlItemMenuController(appState: appState).accessItems(trusted: false).first)
        #expect(!line.isEnabled)
        #expect(!titles(trusted: true, held: false).contains(title))
        // After the arrivals entry, before Settings.
        let menu = ControlItemMenuController.$trustOverride.withValue(false) { ControlItemMenuController(appState: appState).makeMenu() }
        let settings = try #require(menu.items.firstIndex { $0.action == #selector(AppDelegate.openSettingsWindow) })
        let access = try #require(menu.items.firstIndex { $0.title == title })
        #expect(access < settings)
    }
}
