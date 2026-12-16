//
//  CalendarTrayTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
@testable import NotchCalendar
import NotchCoreUI
import SwiftUI
import Testing

@MainActor
@Suite("Calendar in the expanded tray")
struct CalendarTrayTests {
    private func busyDay(at now: Date = t0) -> [AgendaEvent] {
        let offset = now.timeIntervalSince(t0) / 60
        var events = (0 ..< 20).map {
            makeEvent("day-\($0)", offset - 60, offset + 600, allDay: true, join: "https://zoom.us/j/456")
        }
        var current = makeEvent("current", offset - 10, offset + 10, join: "https://meet.google.com/abc-defg-hij")
        current.title = String(repeating: "Long event name ", count: 12)
        events.append(current)
        events.append(makeEvent("next", offset + 20, offset + 30, join: "https://zoom.us/j/123"))
        events.append(makeEvent("last", offset + 90, offset + 100, join: "https://zoom.us/j/456"))
        return events
    }

    @Test("Both summaries fit in a scrolling tray with a page picker, opened directly or by hovering", arguments: [true, false])
    func scrolling(direct: Bool) async throws {
        let rig = Rig()
        rig.now = .now
        rig.source.eventList = busyDay(at: rig.now)
        await rig.startAndRead()
        defer { rig.controller.stop() }

        var visible: [AgendaEvent.ID] = []
        var geometry: ScrollGeometry?
        var checkedRequest = false
        let interaction = NotchTrayInteraction(
            claimKeyboard: {
                Issue.record("Showing Calendar cannot claim the keyboard")
                return false
            },
            consumePageRequest: {
                checkedRequest = true
                return direct
            }
        )
        let view = CalendarTrayView(controller: rig.controller)
            .environment(\.notchTrayInteraction, interaction)
            .onScrollTargetVisibilityChange(idType: AgendaEvent.ID.self, threshold: 0.99) { visible = $0 }
            .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { _, value in geometry = value }
        let host = NSHostingView(rootView: view)
        // IslandView reserves horizontal insets, the page picker, spacing and bottom padding.
        host.frame = CGRect(x: 0, y: 0, width: 580 - 40, height: 170 - 31 - 10 - 14)
        host.layoutSubtreeIfNeeded()
        #expect(host.window == nil)
        #expect(checkedRequest)
        let scroll = try #require(geometry)
        #expect(scroll.containerSize.height < host.bounds.height)
        #expect(scroll.contentSize.height > scroll.containerSize.height)
        #expect(scroll.contentSize.width <= host.bounds.width)
        #expect(visible.contains("current") && visible.contains("next"))

        rig.controller.scrubMinutes = 45
        host.layoutSubtreeIfNeeded()
        #expect(visible.contains("last"))
        #expect(!visible.contains("current"))
        // A detached host has no scroll wheel. Expand its viewport to lay out every lazy row.
        host.frame.size.height += scroll.contentSize.height
        host.layoutSubtreeIfNeeded()
        #expect(Set(visible) == Set(rig.source.eventList.map(\.id)))
        #expect(rig.requests.isEmpty && rig.opened.isEmpty)
    }

    @Test("The two highlighted calls and the last row can join without duplicating or dropping any occurrence")
    func actions() async throws {
        let rig = Rig()
        rig.source.eventList = busyDay()
        await rig.startAndRead()
        defer { rig.controller.stop() }
        let listed = rig.controller.listed(at: t0)
        #expect(listed.prefix(20).allSatisfy { $0.isAllDay })
        let agenda = CalendarAgenda(listed: listed, now: t0, scrubMinutes: 0, showsCurrentMeeting: true)
        #expect(agenda.rows.prefix(2).map(\.id) == ["current", "next"])
        #expect(Array(agenda.rows.dropFirst(2)) == listed.filter { $0.isAllDay || $0.id == "last" })
        let actions = agenda.rows.filter { agenda.offersJoin($0) }
        #expect(actions.map(\.id) == ["current", "next", "last"])
        for event in actions {
            #expect(rig.controller.join(event))
        }
        #expect(rig.opened == actions.compactMap { $0.joinLink?.url })
        rig.status = .denied
        let previous = try #require(actions.first)
        #expect(!rig.controller.join(previous))
        #expect(rig.controller.events.isEmpty)
    }

    @Test("The scrubber changes the summaries, but cannot revive an expired link or remove a still active one")
    func scrubbing() {
        var listed = busyDay()
        listed.append(makeEvent("ended", -16, -2, join: "https://zoom.us/j/789"))
        listed.append(makeEvent("noLink", 45, 65, join: "https://zoom.us.invalid/j/789"))
        listed = Agenda.listed(listed, from: t0.addingTimeInterval(-900), until: t0.addingTimeInterval(86400))
        for stop in AgendaScrub.stops {
            let page = CalendarAgenda(listed: listed, now: t0, scrubMinutes: stop, showsCurrentMeeting: true)
            #expect(page.at == t0.addingTimeInterval(Double(stop * 60)))
            if stop == -15 { #expect(page.current?.id == "ended") }
            if stop == 45 { #expect(page.current?.id == "noLink") }
            #expect(page.rows.count == listed.count && Set(page.rows) == Set(listed))
            #expect(Set(page.rows.filter { page.offersJoin($0) }.map(\.id)) == ["current", "next", "last"])
        }
        let hidden = CalendarAgenda(listed: listed, now: t0, scrubMinutes: 0, showsCurrentMeeting: false)
        #expect(hidden.current == nil && hidden.rows.first?.id == "next")
        #expect(hidden.rows.contains { $0.id == "current" })
    }
}
