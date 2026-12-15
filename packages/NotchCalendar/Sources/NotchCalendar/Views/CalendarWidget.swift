//
//  CalendarWidget.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import NotchCoreUI
import SwiftUI

/// Calendar's tray widget (NS-SURF-008): the meeting in progress, or else the next event, and
/// unless the side asks for the title alone, when it runs. With controls, Join for an event that
/// has a checked link; with a gradient, a wash of its calendar's colour (NS-SURF-028, 029). The
/// time line follows the clock once a minute, only while the tray shows it.
struct CalendarWidget: View {
    let controller: CalendarController
    let style: NotchTrayWidgetStyle

    var body: some View {
        TimelineView(.everyMinute) { timeline in
            content(Agenda.moment(of: controller.events, at: timeline.date), now: timeline.date)
        }
    }

    @ViewBuilder
    private func content(_ moment: AgendaMoment, now: Date) -> some View {
        let event = moment.headline ?? moment.next
        VStack(alignment: .leading, spacing: 4) {
            if let event {
                Text(event.title)
                    .font(.headline)
                    .lineLimit(2)
                if !style.showsSimpleTitle {
                    Text(Self.when(event, isNow: moment.headline == event, now: now))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if style.showsControls, event.joinLink != nil {
                    Button("Join") { controller.join(event) }
                        .controlSize(.small)
                }
            } else {
                Label("Nothing coming up", systemImage: "calendar")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background {
            if style.showsGradient, let color = event?.color, controller.settings.showsCalendarColors {
                LinearGradient(colors: [color.swiftUIColor.opacity(0.55), color.swiftUIColor.opacity(0.1)], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .foregroundStyle(.white)
        .accessibilityElement(children: .contain)
    }

    /// When the event runs, in words: until its end while it is on, else its start.
    nonisolated static func when(_ event: AgendaEvent, isNow: Bool, now: Date, calendar: Calendar = .current) -> String {
        let time = Date.FormatStyle(date: .omitted, time: .shortened)
        if isNow {
            return String(localized: "Now, until \(event.end.formatted(time))")
        }
        if calendar.isDate(event.start, inSameDayAs: now) {
            return String(localized: "At \(event.start.formatted(time))")
        }
        return event.start.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }
}
