//
//  CalendarAgendaView.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI

/// The selected moment changes which rows lead the list. The time window and whether a link
/// is still usable always follow the real clock.
struct CalendarAgenda {
    let now: Date
    let at: Date
    let moment: AgendaMoment
    let current: AgendaEvent?
    let rows: [AgendaEvent]

    init(listed: [AgendaEvent], now: Date, scrubMinutes: Int, showsCurrentMeeting: Bool) {
        self.now = now
        at = AgendaScrub.date(offsetMinutes: scrubMinutes, now: now)
        moment = Agenda.moment(of: listed, at: at)
        current = showsCurrentMeeting ? moment.headline : nil
        let leading = [current, moment.next].compactMap { $0 }
        rows = leading + listed.filter { !leading.contains($0) }
    }

    func offersJoin(_ event: AgendaEvent) -> Bool {
        event.joinLink != nil && event.end > now && event.shape() != .allDay
    }
}

/// The scrub stays in view. Both summaries are actionable rows, ahead of even a long list of
/// all-day events, and can scroll away to give the rest of the day the same space.
struct CalendarAgendaView: View {
    let controller: CalendarController
    let now: Date
    @State private var position = ScrollPosition(idType: AgendaEvent.ID.self)
    @FocusState private var focusedJoin: AgendaEvent.ID?

    var body: some View {
        let agenda = CalendarAgenda(
            listed: controller.listed(at: now),
            now: now,
            scrubMinutes: controller.scrubMinutes,
            showsCurrentMeeting: controller.settings.showsCurrentMeeting
        )
        VStack(spacing: 4) {
            CalendarScrubber(controller: controller)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if agenda.moment.headline == nil, agenda.moment.next == nil {
                        Text("Nothing else today").font(.subheadline).foregroundStyle(.secondary)
                    }
                    ForEach(agenda.rows) { event in
                        row(event, agenda: agenda)
                    }
                }
                .scrollTargetLayout()
                .padding(.trailing, 10)
            }
            .scrollPosition($position)
            .scrollIndicatorsFlash(onAppear: true)
            .onChange(of: focusedJoin) {
                if let focusedJoin { position.scrollTo(id: focusedJoin) }
            }
            .onChange(of: controller.scrubMinutes) { position.scrollTo(edge: .top) }
        }
    }

    private func row(_ event: AgendaEvent, agenda: CalendarAgenda) -> some View {
        let allDay = event.shape() == .allDay
        let current = event == agenda.current
        let next = event == agenda.moment.next
        return HStack(spacing: 8) {
            CalendarDot(color: event.color, showsColor: controller.settings.showsCalendarColors)
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 0) {
                    if current {
                        Text(controller.scrubMinutes == 0 ? String(localized: "Now") : String(localized: "Then"))
                    } else if next {
                        Text("Next")
                    }
                    Text(allDay ? AgendaText.allDayLabel(start: event.start, now: now) : AgendaText.when(event.start, now: now))
                        .foregroundStyle(.secondary)
                }
                .font(.caption.monospacedDigit())
                .frame(width: 112, alignment: .leading)
                Text(event.title)
                    .font(current ? .headline : .subheadline)
                    .lineLimit(1)
                    .help(event.title)
                Spacer(minLength: 0)
                if current {
                    Text("\(AgendaText.span(Agenda.remaining(of: event, at: agenda.at))) left")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                } else if next, let room = AgendaText.room(agenda.moment.freeBeforeNext) {
                    Text(room).font(.caption).foregroundStyle(.secondary).fixedSize()
                }
            }
            .accessibilityElement(children: .combine)
            if current, controller.settings.showsMeetingProgress {
                ProgressView(value: Agenda.progress(of: event, at: agenda.at))
                    .tint(.white)
                    .frame(width: 48)
                    .accessibilityLabel("Progress through \(event.title)")
            }
            if agenda.offersJoin(event) {
                CalendarJoinButton(controller: controller, event: event)
                    .accessibilityValue(AgendaText.when(event.start, now: now))
                    .focused($focusedJoin, equals: event.id)
            }
        }
        .frame(minHeight: 24)
        .accessibilityElement(children: .contain)
    }
}
