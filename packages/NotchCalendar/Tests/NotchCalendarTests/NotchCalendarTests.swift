//
//  NotchCalendarTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
@testable import NotchCalendar
import NotchCoreUI
import NotchModuleTestSupport
import Testing

@MainActor
@Suite("CalendarModule")
struct CalendarModuleTests {
    private func module(source: FakeSource = FakeSource(), opened: Box<[URL]> = Box([])) -> CalendarModule {
        CalendarModule(source: { source }, openLink: { opened.value.append($0) }, openSystemSettings: { /* Not checked here. */ })
    }

    @Test func declaresItsIDAndPermissions() {
        let module = module()
        #expect(module.id.rawValue == "calendar")
        #expect(module.permissions == [.calendars])
    }

    @Test func declaresItsStaticMetadata() {
        #expect(CalendarModule.moduleID.rawValue == "calendar")
        #expect(CalendarModule().id == CalendarModule.moduleID)
        #expect(CalendarModule.networkHosts.isEmpty)
        #expect(!CalendarModule.acceptsDrops)
    }

    @Test("Creating the module, and its pages, reads nothing and asks for nothing until it starts")
    func inertUntilStarted() throws {
        let recorder = try ContextRecorder(module: "calendar")
        defer { recorder.tearDown() }
        let source = FakeSource()
        let module = module(source: source)
        #expect(module.trayPage == nil)
        #expect(module.trayWidgets.isEmpty)
        #expect(module.previewView(for: ActivityID(module: "calendar", key: "meeting")) == nil, "nothing before it runs")
        #expect(module.settingsView() == nil)
        #expect(recorder.permissionRequests.isEmpty)
        #expect(source.windows.isEmpty)
    }

    @Test("Starting with no answer yet asks for Calendar access once, and a granted answer reads events")
    func startAsks() async throws {
        // The status is undecided until the question has been asked, then granted, as macOS reports it.
        let box = Box<ContextRecorder?>(nil)
        let recorder = try ContextRecorder(
            module: "calendar", permissionStatus: { _ in (box.value?.permissionRequests.isEmpty ?? true) ? .notAsked : .granted }, requestResult: true
        )
        box.value = recorder
        defer { recorder.tearDown() }
        let source = FakeSource()
        source.eventList = [makeEvent("a", -5, 20)]
        let module = module(source: source)
        recorder.now = t0
        try module.start(context: recorder.context)
        await until { !(module.controller?.events.isEmpty ?? true) }
        #expect(recorder.permissionRequests == [.calendars])
        #expect(module.trayPage != nil)
        #expect(module.previewView(for: ActivityID(module: "calendar", key: "meeting")) != nil, "the hover preview of its ear")
        #expect(module.previewView(for: ActivityID(module: "calendar", key: "warning")) == nil, "a banner has none")
        #expect(module.previewView(for: ActivityID(module: "other", key: "meeting")) == nil)
        #expect(module.trayWidgets.map(\.key) == [CalendarModule.calendarWidget])
        #expect(CalendarModule.calendarWidget == "calendar", "stored in the user's choice, so never renamed")
        #expect(module.settingsView() != nil)
        #expect(recorder.published.contains { $0.id.key == CalendarActivity.meeting })
        module.stop()
        #expect(recorder.ended.contains { $0.key == CalendarActivity.meeting })
        #expect(module.trayPage == nil)
        #expect(module.trayWidgets.isEmpty)
    }

    @Test("A start at launch, after the question was asked once and the status is still undecided, asks nothing")
    func noPromptAtLaunch() async throws {
        let recorder = try ContextRecorder(module: "calendar", requestResult: true)
        defer { recorder.tearDown() }
        recorder.store.set(true, forKey: "Notch.calendar.\(CalendarModule.askedKey)")
        let module = module()
        try module.start(context: recorder.context)
        for _ in 0 ..< 20 { await Task.yield() }
        #expect(recorder.permissionRequests.isEmpty)
        #expect(module.controller?.access == .notAsked)
        module.stop()
    }

    @Test("The first start asks once and records it in the module's own defaults")
    func firstStartRecords() async throws {
        let recorder = try ContextRecorder(module: "calendar", requestResult: false)
        defer { recorder.tearDown() }
        let module = module()
        try module.start(context: recorder.context)
        await until { !(recorder.permissionRequests.isEmpty) }
        #expect(recorder.permissionRequests == [.calendars])
        #expect(recorder.store.bool(forKey: "Notch.calendar.\(CalendarModule.askedKey)"))
        module.stop()
    }

    @Test("Coming to the front reads the access again: a late Allow starts the module reading")
    func becomeActive() async throws {
        let box = Box<NotchPermissionStatus>(.denied)
        let recorder = try ContextRecorder(module: "calendar", permissionStatus: { _ in box.value })
        defer { recorder.tearDown() }
        let source = FakeSource()
        source.eventList = [makeEvent("a", -5, 20)]
        let module = module(source: source)
        recorder.now = t0
        try module.start(context: recorder.context)
        #expect(module.controller?.access == .denied)
        box.value = .granted
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        await until { module.controller?.events.isEmpty == false }
        #expect(module.controller?.access == .granted)
        module.stop()
    }

    @Test("With access already granted nothing is asked")
    func grantedAsksNothing() async throws {
        let recorder = try ContextRecorder(module: "calendar", permissionStatus: { $0 == .calendars ? .granted : .notAsked })
        defer { recorder.tearDown() }
        let module = module()
        try module.start(context: recorder.context)
        #expect(recorder.permissionRequests.isEmpty)
        module.stop()
    }

    @Test("A denied module asks nothing and publishes nothing")
    func denied() throws {
        let recorder = try ContextRecorder(module: "calendar", permissionStatus: { _ in .denied })
        defer { recorder.tearDown() }
        let source = FakeSource()
        let module = module(source: source)
        try module.start(context: recorder.context)
        #expect(recorder.permissionRequests.isEmpty)
        #expect(source.windows.isEmpty)
        #expect(recorder.published.isEmpty)
        module.stop()
    }

    @Test("Each setting is saved under its own key, and the others keep following their defaults")
    func savesOneKey() throws {
        let recorder = try ContextRecorder(module: "calendar", permissionStatus: { _ in .denied })
        defer { recorder.tearDown() }
        let module = module()
        try module.start(context: recorder.context)
        module.controller?.update(.showsCalendarColors) { $0.showsCalendarColors = false }
        let defaults = NotchDefaults(store: recorder.store, module: "calendar")
        #expect(defaults.object(forKey: CalendarSetting.showsCalendarColors.rawValue) as? Bool == false)
        for setting in CalendarSetting.allCases where setting != .showsCalendarColors {
            #expect(defaults.object(forKey: setting.rawValue) == nil, "\(setting) was written")
        }
        module.stop()
    }

    @Test("It draws only its own activities")
    func drawsOnlyItsOwnActivities() {
        let module = module()
        #expect(module.compactView(for: ActivityID(module: "calendar", key: CalendarActivity.demo), lane: .trailing) != nil)
        #expect(module.compactView(for: ActivityID(module: "otherModule", key: "demo"), lane: .trailing) == nil)
        #expect(module.compactView(for: ActivityID(module: "calendar", key: "unknown"), lane: .trailing) == nil)
        #expect(module.bannerView(for: ActivityID(module: "calendar", key: CalendarActivity.warning)) == nil, "no controller before start")
    }

    @Test("The only thing that opens System Settings is a fixed Calendar page, and it is not an https link")
    func settingsPage() {
        #expect(CalendarModule.calendarSettingsURL?.absoluteString == "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")
    }
}

/// A reference box, so a test can see what a closure recorded.
@MainActor
final class Box<Value> {
    var value: Value

    init(_ value: Value) {
        self.value = value
    }
}
