//
//  CalendarViews.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import NotchCoreUI
import SwiftUI

extension CalendarColor {
    var swiftUIColor: Color {
        Color(.sRGB, red: red, green: green, blue: blue)
    }
}

/// The dot in an event's calendar colour, or a neutral one when colours are off or the calendar has none.
struct CalendarDot: View {
    let color: CalendarColor?
    let showsColor: Bool

    var body: some View {
        Circle()
            .fill(showsColor ? (color?.swiftUIColor ?? .secondary) : Color.secondary)
            .frame(width: 8, height: 8)
            .accessibilityHidden(true)
    }
}

/// The meeting in progress, in the trailing ear: a ring of progress through it and the time left. It redraws once a
/// minute and only while it is on screen.
struct CalendarCompactView: View {
    let controller: CalendarController

    var body: some View {
        TimelineView(.everyMinute) { timeline in
            let moment = Agenda.moment(of: controller.events, at: timeline.date)
            if let meeting = moment.headline {
                HStack(spacing: 4) {
                    if controller.settings.showsMeetingProgress {
                        ZStack {
                            Circle().stroke(Color.white.opacity(0.25), lineWidth: 2)
                            Circle()
                                .trim(from: 0, to: Agenda.progress(of: meeting, at: timeline.date))
                                .stroke(Color.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                        .frame(width: 12, height: 12)
                    } else {
                        Image(systemName: "calendar")
                    }
                    Text(AgendaText.span(Agenda.remaining(of: meeting, at: timeline.date)))
                        .font(.caption2.monospacedDigit())
                }
                .foregroundStyle(.white)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(meeting.title), \(AgendaText.span(Agenda.remaining(of: meeting, at: timeline.date))) left")
            } else {
                Image(systemName: "calendar").foregroundStyle(.white)
            }
        }
    }
}

/// The countdown to the warned event, in the trailing ear until it starts: the banner's few seconds are over, and this stays.
struct CalendarCountdownView: View {
    let controller: CalendarController

    var body: some View {
        if let event = controller.warnedEvent {
            TimelineView(.everyMinute) { timeline in
                HStack(spacing: 4) {
                    Image(systemName: "calendar.badge.clock")
                    Text(AgendaText.span(event.start.timeIntervalSince(timeline.date))).font(.caption2.monospacedDigit())
                }
                .foregroundStyle(.white)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(event.title) starts in \(AgendaText.span(event.start.timeIntervalSince(timeline.date)))")
            }
        } else {
            Image(systemName: "calendar").foregroundStyle(.white)
        }
    }
}

/// The warning banner: which event starts, when, and a Join button when it has a link.
struct CalendarBannerView: View {
    let controller: CalendarController

    var body: some View {
        if let event = controller.warnedEvent {
            HStack(spacing: 12) {
                CalendarDot(color: event.color, showsColor: controller.settings.showsCalendarColors)
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.title).font(.headline).lineLimit(1)
                    TimelineView(.everyMinute) { timeline in
                        let left = event.start.timeIntervalSince(timeline.date)
                        Text(left > 0 ? "Starts in \(AgendaText.span(left))" : "Starting now")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if event.joinLink != nil {
                    CalendarJoinButton(controller: controller, event: event)
                }
            }
            .foregroundStyle(.white)
            .accessibilityElement(children: .contain)
        }
    }
}

struct CalendarJoinButton: View {
    let controller: CalendarController
    let event: AgendaEvent

    var body: some View {
        Button("Join") { controller.join(event) }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .help(event.joinLink.map { "Join on \($0.service.displayName)" } ?? "")
            .accessibilityLabel("Join \(event.title)")
    }
}

/// Calendar's page in the expanded tray: the moment the scrub points at, the meeting in progress with its time left and
/// progress, the next event and the room before it, then the day's events with a Join button where there is a link; or a
/// plain state when there is nothing to show (NS-CAL-011).
struct CalendarTrayView: View {
    let controller: CalendarController

    var body: some View {
        TimelineView(.everyMinute) { timeline in
            content(now: timeline.date)
        }
        // The person may have changed the access in System Settings since.
        .onAppear { controller.refreshAccess() }
        // The scrub is a look, not a setting: the page opens at now.
        .onDisappear { controller.scrubMinutes = 0 }
    }

    @ViewBuilder private func content(now: Date) -> some View {
        if let state = controller.emptyState(at: now) {
            CalendarStateMessage(state: state, openSystemSettings: { controller.openSystemSettings() }, ask: { controller.askForAccess() }, isAsking: controller.isAsking)
                .foregroundStyle(.white)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                CalendarScrubber(controller: controller)
                let at = AgendaScrub.date(offsetMinutes: controller.scrubMinutes, now: now)
                moment(at: at)
                Divider().overlay(Color.white.opacity(0.2))
                agenda(now: now)
            }
            .foregroundStyle(.white)
        }
    }

    @ViewBuilder private func moment(at moment: Date) -> some View {
        let agenda = Agenda.moment(of: controller.events, at: moment)
        VStack(alignment: .leading, spacing: 6) {
            if controller.settings.showsCurrentMeeting, let meeting = agenda.headline {
                VStack(alignment: .leading, spacing: 4) {
                    Text(controller.scrubMinutes == 0 ? "Now" : "Then").font(.caption).foregroundStyle(.secondary)
                    HStack {
                        CalendarDot(color: meeting.color, showsColor: controller.settings.showsCalendarColors)
                        Text(meeting.title).font(.headline).lineLimit(1)
                        Spacer(minLength: 8)
                        Text("\(AgendaText.span(Agenda.remaining(of: meeting, at: moment))) left")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if controller.settings.showsMeetingProgress {
                        ProgressView(value: Agenda.progress(of: meeting, at: moment))
                            .tint(.white)
                            .accessibilityLabel("Progress through \(meeting.title)")
                    }
                }
            }
            if let next = agenda.next {
                HStack(alignment: .firstTextBaseline) {
                    Text("Next").font(.caption).foregroundStyle(.secondary)
                    Text(next.title).font(.subheadline).lineLimit(1)
                    Text(AgendaText.when(next.start, now: moment)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    if let room = AgendaText.room(agenda.freeBeforeNext) {
                        Text(room).font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else if agenda.headline == nil {
                Text("Nothing else today").font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func agenda(now: Date) -> some View {
        let listed = controller.listed(at: now)
        VStack(alignment: .leading, spacing: 4) {
            ForEach(listed.prefix(6)) { event in
                HStack(spacing: 8) {
                    CalendarDot(color: event.color, showsColor: controller.settings.showsCalendarColors)
                    Text(event.shape() == .allDay ? AgendaText.allDayLabel(start: event.start, now: now) : AgendaText.when(event.start, now: now))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 96, alignment: .leading)
                    Text(event.title).font(.subheadline).lineLimit(1)
                    Spacer(minLength: 8)
                    if event.joinLink != nil, event.shape() != .allDay, event.end > now {
                        CalendarJoinButton(controller: controller, event: event)
                    }
                }
                .accessibilityElement(children: .contain)
            }
            if listed.count > 6 {
                Text("and \(listed.count - 6) more").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// The scrub (NS-CAL-004): a slider with a stop at 15 minutes back, now, and 15, 30, 45 and 60 minutes ahead.
struct CalendarScrubber: View {
    let controller: CalendarController

    private var index: Binding<Double> {
        Binding {
            Double(AgendaScrub.sliderIndex(forMinutes: controller.scrubMinutes))
        } set: { newValue in
            controller.scrubMinutes = AgendaScrub.minutes(forSliderIndex: Int(newValue.rounded()))
        }
    }

    var body: some View {
        VStack(spacing: 2) {
            Slider(value: index, in: 0 ... Double(AgendaScrub.stops.count - 1), step: 1)
                .accessibilityLabel("Time")
                .accessibilityValue(label(for: controller.scrubMinutes))
            HStack {
                ForEach(AgendaScrub.stops, id: \.self) { stop in
                    Text(shortLabel(stop)).font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
            }
            .accessibilityHidden(true)
        }
    }

    private func shortLabel(_ stop: Int) -> String {
        stop == 0 ? "Now" : (stop > 0 ? "+\(stop)" : "\(stop)")
    }

    private func label(for stop: Int) -> String {
        stop == 0 ? "Now" : (stop > 0 ? "\(stop) minutes ahead" : "\(-stop) minutes back")
    }
}

/// What the page says when it has nothing to list, with a button to System Settings after a decline.
struct CalendarStateMessage: View {
    let state: CalendarEmptyState
    let openSystemSettings: () -> Void
    var ask: () -> Void = { /* Only the waiting state offers it. */ }
    var isAsking = false

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.title2).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(state.title).font(.headline)
            Text(state.detail).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if state.offersSystemSettings {
                Button("Open System Settings", action: openSystemSettings)
                    .controlSize(.small)
            }
            if state.offersAsk {
                Button("Ask for access", action: ask)
                    .controlSize(.small)
                    .disabled(isAsking)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }

    private var symbol: String {
        switch state {
        case .nothingComing: "calendar"
        case .waitingForAccess: "hourglass"
        case .noAccess: "lock.slash"
        case .managed: "lock.shield"
        case .noCalendarsChosen, .chosenCalendarsGone: "calendar.badge.minus"
        }
    }
}

/// Calendar's settings under its switch (NS-CAL-002, 003, 005, 006, 012). Each control saves only its own key.
struct CalendarSettingsView: View {
    let controller: CalendarController

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let state = controller.access.emptyState {
                CalendarStateMessage(
                    state: state,
                    openSystemSettings: { controller.openSystemSettings() },
                    ask: { controller.askForAccess() },
                    isAsking: controller.isAsking
                )
                Divider()
            }
            Toggle("Show every calendar", isOn: Binding(
                get: { controller.settings.showsAllCalendars },
                set: { value in controller.update(.showsAllCalendars) { $0.showsAllCalendars = value } }
            ))
            if !controller.settings.showsAllCalendars {
                ForEach(controller.calendars) { calendar in
                    Toggle(isOn: Binding(
                        get: { controller.settings.chosenCalendars.contains(calendar.id) },
                        set: { value in
                            controller.update(.chosenCalendars) {
                                if value { $0.chosenCalendars.insert(calendar.id) } else { $0.chosenCalendars.remove(calendar.id) }
                            }
                        }
                    )) {
                        HStack(spacing: 6) {
                            CalendarDot(color: calendar.color, showsColor: true)
                            Text(calendar.title)
                            if !calendar.account.isEmpty {
                                Text(calendar.account).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.leading, 16)
                }
            }
            Toggle("Draw events in their calendar's colour", isOn: Binding(
                get: { controller.settings.showsCalendarColors },
                set: { value in controller.update(.showsCalendarColors) { $0.showsCalendarColors = value } }
            ))
            Toggle("Show the meeting in progress and the time left", isOn: Binding(
                get: { controller.settings.showsCurrentMeeting },
                set: { value in controller.update(.showsCurrentMeeting) { $0.showsCurrentMeeting = value } }
            ))
            Toggle("Show progress through it", isOn: Binding(
                get: { controller.settings.showsMeetingProgress },
                set: { value in controller.update(.showsMeetingProgress) { $0.showsMeetingProgress = value } }
            ))
            .disabled(!controller.settings.showsCurrentMeeting)
            Toggle("Warn before an event starts", isOn: Binding(
                get: { controller.settings.warnsBeforeEvents },
                set: { value in controller.update(.warnsBeforeEvents) { $0.warnsBeforeEvents = value } }
            ))
            Picker("Warn this long before", selection: Binding(
                get: { controller.settings.warningLeadMinutes },
                set: { value in controller.update(.warningLeadMinutes) { $0.warningLeadMinutes = MeetingWarning.validLead(value) } }
            )) {
                ForEach(MeetingWarning.leadChoices, id: \.self) { minutes in
                    Text(minutes == 1 ? "1 minute" : "\(minutes) minutes").tag(minutes)
                }
            }
            .disabled(!controller.settings.warnsBeforeEvents)
            Picker("Show the warning as a banner for", selection: Binding(
                get: { controller.settings.warningBannerSeconds },
                set: { value in controller.update(.warningBannerSeconds) { $0.warningBannerSeconds = value } }
            )) {
                ForEach(NotchBannerDuration.choices, id: \.self) { seconds in
                    Text(NotchBannerDuration.label(seconds)).tag(seconds)
                }
            }
            // In this plain list the picker's title is drawn apart from it: name it for VoiceOver.
            .accessibilityLabel("Show the warning as a banner for")
            .disabled(!controller.settings.warnsBeforeEvents)
        }
        // The access may have changed in System Settings since: a revocation clears what is shown, a late Allow starts reading.
        .onAppear { controller.refreshAccess() }
    }
}
