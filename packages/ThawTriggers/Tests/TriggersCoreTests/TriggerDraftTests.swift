//
//  TriggerDraftTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import TriggersCore

@Suite("Trigger editor draft and descriptions")
struct TriggerDraftTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }()

    @Test("A new draft is a battery condition that shows the hidden section, and is valid as it stands")
    func newDraft() {
        let draft = TriggerDraft()
        #expect(draft.isValid)
        #expect(draft.trigger.condition == .batteryLevel(.init()))
        #expect(draft.trigger.actions == [.showHiddenSection])
    }

    @Test("A draft with no action, or an unfinished condition, can't be saved")
    func invalid() {
        var draft = TriggerDraft()
        draft.showHiddenSection = false
        #expect(!draft.isValid)
        draft = TriggerDraft()
        draft.rows[0].condition = ConditionKind.wifi.condition
        #expect(!draft.isValid, "No network is named")
        draft.rows = []
        #expect(!draft.isValid)
    }

    @Test("A trigger comes back from its draft unchanged", arguments: [
        Trigger(condition: .batteryLevel(.init(threshold: .above, percent: 80)), actions: [.showHiddenSection]),
        Trigger(
            name: "Work", condition: .all([.wifi(.init(kind: .connectedTo, networks: ["Office"])), .schedule(.init())]),
            actions: [
                .showApp(bundleID: "com.example.app", name: "App"),
                .showItems([ItemTarget(id: "a:1", name: "One")]),
                .switchProfile(profileID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, name: "Work", restorePrevious: false),
            ],
            delaySeconds: 30
        ),
        Trigger(condition: .any([.focus(.init()), .power(.init(kind: .charging))]), actions: [.showHiddenSection]),
    ])
    func roundTrip(trigger: Trigger) {
        #expect(TriggerDraft(trigger).trigger == trigger)
    }

    @Test("A combination is built from the rows, and one row needs none")
    func combining() {
        var draft = TriggerDraft()
        draft.rows.append(.init(condition: ConditionKind.power.condition))
        #expect(draft.condition == .all(draft.rows.map(\.condition)))
        draft.combine = .any
        #expect(draft.condition == .any(draft.rows.map(\.condition)))
        draft.rows.removeLast()
        #expect(draft.condition == draft.rows[0].condition)
    }

    @Test("A nested combination is kept as a row the editor doesn't edit")
    func nested() {
        let nested = Condition.all([.batteryLevel(.init()), .any([.power(.init()), .focus(.init())])])
        let draft = TriggerDraft(Trigger(condition: nested, actions: [.showHiddenSection]))
        #expect(draft.rows.map(\.isNested) == [false, true])
        #expect(draft.trigger.condition == nested)
    }

    @Test("The editor knows which permissions the conditions need before the trigger is saved")
    func permissions() {
        var draft = TriggerDraft()
        #expect(draft.requiredPermissions.isEmpty)
        draft.rows.append(.init(condition: .place(.init(latitude: 1, longitude: 1))))
        draft.rows.append(.init(condition: .focus(.init())))
        #expect(draft.requiredPermissions == [.location, .focus])
    }

    @Test("Every kind has a default of its own kind")
    func kinds() {
        for kind in ConditionKind.allCases {
            #expect(ConditionKind(kind.condition) == kind)
            #expect(!kind.title.isEmpty)
        }
        #expect(ConditionKind(.all([.focus(.init())])) == nil)
    }

    @Test("Conditions read as plain sentences")
    func summaries() {
        let calendar = Self.calendar
        #expect(Condition.batteryLevel(.init(threshold: .below, percent: 20)).summary(calendar: calendar) == "Battery is below 20%")
        #expect(Condition.wifi(.init(kind: .connectedTo, networks: ["Home", "Office"])).summary(calendar: calendar) == "Connected to Home or Office")
        #expect(Condition.appRunning(.init(bundleID: "a", name: "Safari")).summary(calendar: calendar) == "Safari is running")
        #expect(Condition.display(.init(kind: .connected)).summary(calendar: calendar) == "An external display is connected")
        #expect(Condition.place(.init(name: "Home", isInside: false)).summary(calendar: calendar) == "Away from Home")
        let weekdays = ScheduleCondition(startMinute: 540, endMinute: 1020, weekdays: [2, 3, 4, 5, 6])
        let text = Condition.schedule(weekdays).summary(calendar: calendar)
        #expect(text.contains("Mon") && text.contains("Fri") && !text.contains("Sat"), "\(text)")
        #expect(Condition.all([.focus(.init()), .power(.init(kind: .onBattery))]).summary(calendar: calendar) == "A Focus is on and Running on battery")
    }

    @Test("A trigger is titled by its name, or by its condition")
    func titles() {
        let trigger = Trigger(condition: .power(.init(kind: .onPower)), actions: [.showHiddenSection])
        #expect(trigger.title() == "Plugged in")
        var named = trigger
        named.name = "Desk"
        #expect(named.title() == "Desk")
        #expect(trigger.actionSummary == "Show the hidden section")
        #expect(TriggerAction.switchProfile(profileID: UUID(), name: "Work", restorePrevious: true).summary == "Switch to Work, then back")
    }
}
