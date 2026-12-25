//
//  HIDMonitorGatingTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import Observation
import Testing
@testable import Thaw

/// PERF-009: HIDEventManager runs its scroll monitor only while Show on scroll is on, and every NSEvent monitor only
/// while it is enabled. The managers here hold fake monitors and a fake configuration: no test installs a monitor or a
/// tap, or reads the user's defaults (the one AppSettings test uses a scratch store).
@MainActor
@Suite("HID monitor gating", .serialized)
struct HIDMonitorGatingTests {
    // MARK: Pure

    @Test("Nothing is wanted while disabled, whatever the setting")
    func disabledWantsNothing() {
        #expect(HIDMonitor.wantedMonitors(isEnabled: false, showOnScroll: false).isEmpty)
        #expect(HIDMonitor.wantedMonitors(isEnabled: false, showOnScroll: true).isEmpty)
    }

    @Test("Enabled wants the press, release and drag monitors, and scroll only with Show on scroll")
    func enabledWants() {
        let always: Set<HIDMonitor> = [.mouseDown, .mouseUp, .rightMouseUp, .mouseDragged]
        #expect(HIDMonitor.wantedMonitors(isEnabled: true, showOnScroll: false) == always)
        #expect(HIDMonitor.wantedMonitors(isEnabled: true, showOnScroll: true) == always.union([.scrollWheel]))
    }

    @Test("Each monitor listens for the events it did before")
    func eventMasks() {
        #expect(HIDMonitor.mouseDown.eventMask == [.leftMouseDown, .rightMouseDown])
        #expect(HIDMonitor.mouseUp.eventMask == .leftMouseUp)
        #expect(HIDMonitor.rightMouseUp.eventMask == .rightMouseUp)
        #expect(HIDMonitor.mouseDragged.eventMask == .leftMouseDragged)
        #expect(HIDMonitor.scrollWheel.eventMask == .scrollWheel)
    }

    // MARK: Fakes

    @Test("Enabling with Show on scroll off starts every monitor but scroll, once each")
    func enableWithScrollOff() {
        let rig = Rig(showOnScroll: false)
        rig.manager.startAll()
        for kind in HIDMonitor.allCases where kind != .scrollWheel {
            #expect(rig.fake(kind).startCalls == 1, "\(kind)")
            #expect(rig.fake(kind).isRunning, "\(kind)")
        }
        #expect(rig.fake(.scrollWheel).startCalls == 0)
        #expect(!rig.fake(.scrollWheel).isRunning)
    }

    @Test("Enabling with Show on scroll on starts the scroll monitor too")
    func enableWithScrollOn() {
        let rig = Rig(showOnScroll: true)
        rig.manager.startAll()
        #expect(rig.fake(.scrollWheel).isRunning)
        #expect(rig.fake(.scrollWheel).startCalls == 1)
    }

    @Test("The scroll monitor follows Show on scroll both ways", .timeLimit(.minutes(1)))
    func scrollFollowsSetting() async {
        let rig = Rig(showOnScroll: false)
        rig.manager.startMonitorSettingsObservation()
        rig.manager.startAll()
        await settle()
        #expect(!rig.fake(.scrollWheel).isRunning)

        rig.configuration.showOnScroll = true
        #expect(await waitUntil { rig.fake(.scrollWheel).isRunning })
        rig.configuration.showOnScroll = false
        #expect(await waitUntil { !rig.fake(.scrollWheel).isRunning })
        rig.configuration.showOnScroll = true
        #expect(await waitUntil { rig.fake(.scrollWheel).isRunning })
        #expect(rig.fake(.scrollWheel).startCalls == 2)
        #expect(rig.fake(.scrollWheel).stopCalls == 1)
        // The others never moved.
        #expect(rig.fake(.mouseDragged).startCalls == 1)
        #expect(rig.fake(.mouseDragged).stopCalls == 0)
    }

    @Test("Disabling stops every monitor; a setting change while disabled starts nothing until the next enable", .timeLimit(.minutes(1)))
    func disableAndEnable() async {
        let rig = Rig(showOnScroll: false)
        rig.manager.startMonitorSettingsObservation()
        rig.manager.startAll()
        rig.manager.stopAll()
        for kind in HIDMonitor.allCases {
            #expect(!rig.fake(kind).isRunning, "\(kind)")
        }

        rig.configuration.showOnScroll = true
        await settle()
        #expect(rig.fake(.scrollWheel).startCalls == 0)

        rig.manager.startAll()
        for kind in HIDMonitor.allCases {
            #expect(rig.fake(kind).isRunning, "\(kind)")
        }
    }

    @Test("Nested stops keep every monitor down until the last start")
    func nestedStops() {
        let rig = Rig(showOnScroll: true)
        rig.manager.startAll()
        rig.manager.stopAll()
        rig.manager.stopAll()
        rig.manager.startAll()
        for kind in HIDMonitor.allCases {
            #expect(!rig.fake(kind).isRunning, "\(kind)")
        }
        rig.manager.startAll()
        for kind in HIDMonitor.allCases {
            #expect(rig.fake(kind).isRunning, "\(kind)")
        }
    }

    @Test("Two synchronizes leave one install")
    func noDoubleInstall() {
        let rig = Rig(showOnScroll: true)
        rig.manager.startAll()
        rig.manager.checkMonitorHealth()
        rig.manager.synchronizeMonitors(cause: .setting)
        for kind in HIDMonitor.allCases {
            #expect(rig.fake(kind).startCalls == 1, "\(kind)")
        }
    }

    @Test("A start that failed, or a monitor macOS removed, is started again by the health check")
    func failedStartRetried() {
        let rig = Rig(showOnScroll: true)
        rig.fake(.scrollWheel).failNextStart = true
        rig.manager.startAll()
        #expect(!rig.fake(.scrollWheel).isRunning)

        rig.manager.checkMonitorHealth()
        #expect(rig.fake(.scrollWheel).isRunning)
        #expect(rig.fake(.scrollWheel).startCalls == 2)

        rig.fake(.mouseDown).simulateRemoval()
        rig.manager.checkMonitorHealth()
        #expect(rig.fake(.mouseDown).isRunning)
    }

    @Test("The health check never brings back the scroll monitor while Show on scroll is off, and stops one left running")
    func healthCheckRespectsSetting() {
        let rig = Rig(showOnScroll: false)
        rig.manager.startAll()
        rig.manager.checkMonitorHealth()
        #expect(rig.fake(.scrollWheel).startCalls == 0)
        #expect(rig.fake(.scrollWheel).ensureCalls == 0)

        // A monitor running that isn't wanted (started by anything else) is stopped.
        rig.fake(.scrollWheel).start()
        rig.manager.checkMonitorHealth()
        #expect(!rig.fake(.scrollWheel).isRunning)
    }

    @Test("A stuck disable is recovered after 10 s and brings the monitors back")
    func stuckDisableRecovery() {
        let rig = Rig(showOnScroll: true)
        rig.manager.startAll()
        rig.manager.stopAll()
        rig.manager.stopAll()
        rig.manager.checkMonitorHealth()
        #expect(!rig.manager.isEnabled)
        #expect(!rig.fake(.mouseDown).isRunning)

        rig.clock.advance(by: .seconds(11))
        rig.manager.checkMonitorHealth()
        #expect(rig.manager.isEnabled)
        for kind in HIDMonitor.allCases {
            #expect(rig.fake(kind).isRunning, "\(kind)")
        }
    }

    @Test("A single pause is not recovered, however long")
    func singlePauseNotRecovered() {
        let rig = Rig(showOnScroll: true)
        rig.manager.startAll()
        rig.manager.stopAll()
        rig.clock.advance(by: .seconds(60))
        rig.manager.checkMonitorHealth()
        #expect(!rig.manager.isEnabled)
        #expect(!rig.fake(.mouseDown).isRunning)
    }

    @Test("Each monitor gets its own handler, which passes the event on")
    func handlersPassEventsOn() throws {
        let rig = Rig(showOnScroll: true)
        rig.manager.startAll()
        let event = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0
        ))
        // No AppState: each handler returns at its guard and hands the event back unchanged.
        for kind in HIDMonitor.allCases {
            #expect(rig.fake(kind).handler(event) === event, "\(kind)")
        }
    }

    // MARK: The real settings

    @Test("Show on scroll in the real settings, set directly or reloaded from the store, reaches the scroll monitor", .scratchDefaults, .timeLimit(.minutes(1)))
    func realSettings() async {
        let settings = AppSettings()
        settings.visibility.showOnScroll = false
        let factory = FakeMonitorFactory()
        let manager = HIDEventManager(configuration: settings, factory: factory.make, now: { .now })
        manager.startMonitorSettingsObservation()
        manager.startAll()
        await settle()
        #expect(!factory.fake(.scrollWheel).isRunning)

        settings.visibility.showOnScroll = true
        #expect(await waitUntil { factory.fake(.scrollWheel).isRunning })

        // The settings process writes the store, and the app reloads it.
        Defaults.set(false, forKey: .showOnScroll)
        settings.loadStoredValues()
        #expect(await waitUntil { !factory.fake(.scrollWheel).isRunning })
    }
}

// MARK: - Helpers

/// A manager wired to fakes: a configuration, the monitors and a clock.
@MainActor
private struct Rig {
    let configuration: FakeEngineConfiguration
    let factory: FakeMonitorFactory
    let clock: FakeClock
    let manager: HIDEventManager

    init(showOnScroll: Bool) {
        let configuration = FakeEngineConfiguration()
        configuration.showOnScroll = showOnScroll
        let factory = FakeMonitorFactory(), clock = FakeClock()
        self.configuration = configuration
        self.factory = factory
        self.clock = clock
        manager = HIDEventManager(configuration: configuration, factory: factory.make, now: { clock.now })
        // Builds the fakes now, so a test can set one up before the first synchronize.
        _ = manager.monitorSet
    }

    func fake(_ kind: HIDMonitor) -> FakeHIDMonitor {
        factory.fake(kind)
    }
}

/// Records the fake monitor built for each kind.
@MainActor
private final class FakeMonitorFactory {
    private var fakes = [HIDMonitor: FakeHIDMonitor]()

    func make(_ kind: HIDMonitor, _ handler: @escaping HIDMonitorSet.Handler) -> any EventMonitorProtocol {
        let fake = FakeHIDMonitor(handler: handler)
        fakes[kind] = fake
        return fake
    }

    /// The fake for a kind; the manager builds all of them with its monitor set.
    func fake(_ kind: HIDMonitor) -> FakeHIDMonitor {
        if let fake = fakes[kind] {
            return fake
        }
        Issue.record("no monitor was built for \(kind)")
        return FakeHIDMonitor(handler: { $0 })
    }
}

/// Counts starts and stops; never installs anything.
@MainActor
private final class FakeHIDMonitor: EventMonitorProtocol {
    let handler: HIDMonitorSet.Handler
    private(set) var isRunning = false
    private(set) var startCalls = 0
    private(set) var stopCalls = 0
    private(set) var ensureCalls = 0
    /// The next start leaves the monitor down, as a failed install does.
    var failNextStart = false

    init(handler: @escaping HIDMonitorSet.Handler) {
        self.handler = handler
    }

    func start() {
        startCalls += 1
        if failNextStart {
            failNextStart = false
            return
        }
        isRunning = true
    }

    func stop() {
        stopCalls += 1
        isRunning = false
    }

    func ensureRunning() -> Bool {
        ensureCalls += 1
        if !isRunning {
            start()
        }
        return isRunning
    }

    /// macOS removing the monitor underneath it.
    func simulateRemoval() {
        isRunning = false
    }
}

/// A clock the test moves.
@MainActor
private final class FakeClock {
    private(set) var now = ContinuousClock.now

    func advance(by duration: Duration) {
        now = now.advanced(by: duration)
    }
}

/// Every setting the engine reads, with the app's defaults, and nothing read from the user's defaults.
@MainActor
@Observable
private final class FakeEngineConfiguration: MenuBarEngineConfiguration {
    var isAlwaysHiddenSectionEnabled = false
    var sectionDividerStyle = SectionDividerStyle.chevron
    var customSectionDividerMark: SectionDividerCustomMark?
    var showAllSectionsOnUserDrag = true
    var showOnClick = true
    var showOnHover = false
    var hoverArea = HoverRevealArea.icon
    var showOnHoverDelay: TimeInterval = 0.2
    var showOnScroll = true
    var usesIconDoubleClickForAlwaysHidden = false
    var swapOnThawIconClick = false
    var autoRehide = true
    var rehideStrategy = RehideStrategy.smart
    var rehideInterval: TimeInterval = 15
    var tempShowInterval: TimeInterval = 15
    var showThawIcon = true
    var thawIcon = ControlItemImageSet.defaultThawIcon
    var customThawIconIsTemplate = true
    var hideApplicationMenus = true
    var showMenuBarTooltips = false
    var enableSecondaryContextMenu = true
    var tooltipDelay: TimeInterval = 0.5
    var simpleMode = false
    var enableMenuBarItemOverflow = false
    var enableExperimentalSystemItemHiding = false
    var enableExperimentalOverflowPrevention = false
    var iconRefreshInterval: TimeInterval = 0.25
    var alwaysUseAppIconForMenuBarItems = false
    var menuBarOrderFulfillmentTimeout: TimeInterval = 5
}

/// Lets a pending observation run.
@MainActor
private func settle() async {
    for _ in 0 ..< 20 {
        await Task.yield()
    }
    try? await Task.sleep(for: .milliseconds(50))
}

/// Waits up to 5 s for a condition, which an observation makes true on a later main-actor turn.
@MainActor
private func waitUntil(_ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while ContinuousClock.now < deadline {
        if condition() {
            return true
        }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}
