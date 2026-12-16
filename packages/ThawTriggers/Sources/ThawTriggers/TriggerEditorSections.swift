//
//  TriggerEditorSections.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI
import TriggersCore

/// Whether each condition holds right now, from what Rebrab reads, and a test run that says what the trigger
/// would do without doing it.
struct RightNowSection: View {
    let draft: TriggerDraft
    let manager: TriggersManager
    @Binding var testRun: TriggerTestRun?

    var body: some View {
        let live = manager.liveRun(draft.trigger)
        ThawSection {
            Text("Right now")
                .font(ThawType.heading)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(live.parts.enumerated()), id: \.offset) { _, part in
                LabeledContent {
                    TruthBadge(truth: part.truth)
                } label: {
                    Text(part.condition.summary())
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(part.condition.summary()): \(part.truth.title)")
            }
            if live.parts.count > 1 {
                LabeledContent {
                    TruthBadge(truth: live.overall)
                } label: {
                    Text(draft.combine == .all ? "All of these together" : "Any of these together")
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(draft.combine == .all
                    ? String(localized: "All of these: \(live.overall.title)")
                    : String(localized: "Any of these: \(live.overall.title)"))
            }
            ControlRow(title: "Test run") {
                Button("Test Run") { testRun = manager.testRun(draft.trigger) }
                    .accessibilityLabel("Test run this trigger without acting")
            }
            if let testRun {
                Text(testRun.outcome)
                    .accessibilityLabel("Test run result: \(testRun.outcome)")
            }
        } footer: {
            Text("A test run only reads the Mac. It shows nothing and switches no profile, and it adds a line to Recent Activity in the Triggers window.")
        }
    }
}

struct TruthBadge: View {
    let truth: Truth

    var body: some View {
        ThawBadge(LocalizedStringResource(stringLiteral: truth.title), tone: truth == .yes ? .tinted(.green) : .neutral)
            .accessibilityHidden(true)
    }
}

extension Truth {
    var title: String {
        switch self {
        case .yes: String(localized: "Holds now")
        case .no: String(localized: "Doesn't hold")
        case .unknown: String(localized: "Can't tell yet")
        }
    }
}

/// How long the condition has to hold, how long what it shows stays shown, and how often it may start.
struct TimingSection: View {
    @Binding var draft: TriggerDraft

    private enum RevealMode: String, CaseIterable {
        case untilClears
        case forTime
        case forever
    }

    private var mode: Binding<RevealMode> {
        Binding(
            get: {
                switch draft.revealDuration {
                case .untilClears: .untilClears
                case .forTime: .forTime
                case .forever: .forever
                }
            },
            set: { mode in
                switch mode {
                case .untilClears: draft.revealDuration = .untilClears
                case .forTime:
                    if case .forTime = draft.revealDuration { return }
                    draft.revealDuration = .forTime(seconds: 30)
                case .forever: draft.revealDuration = .forever
                }
            }
        )
    }

    private var seconds: Binding<Double> {
        Binding(
            get: {
                if case let .forTime(seconds) = draft.revealDuration { return seconds }
                return 30
            },
            set: { draft.revealDuration = .forTime(seconds: $0) }
        )
    }

    var body: some View {
        ThawSection {
            Text("Timing")
                .font(ThawType.heading)
                .accessibilityAddTraits(.isHeader)
            Stepper(value: $draft.delaySeconds, in: 0 ... Trigger.maximumDelay, step: 5) {
                Text(draft.delaySeconds == 0 ? "Act as soon as the condition holds" : "Wait \(Int(draft.delaySeconds)) seconds first")
            }
            .accessibilityLabel("Seconds the condition has to hold before acting")
            .accessibilityValue("\(Int(draft.delaySeconds)) seconds")
            if draft.trigger.holdsItems {
                Picker("Keep it shown", selection: mode) {
                    Text("Until the condition clears").tag(RevealMode.untilClears)
                    Text("For a set time").tag(RevealMode.forTime)
                    Text("Until this trigger is switched off").tag(RevealMode.forever)
                }
                .accessibilityLabel("How long what the trigger shows stays shown")
                if mode.wrappedValue == .forTime {
                    Stepper(value: seconds, in: RevealDuration.secondsRange, step: 5) {
                        Text("Show for \(Int(seconds.wrappedValue)) seconds")
                    }
                    .accessibilityLabel("Seconds to keep it shown")
                    .accessibilityValue("\(Int(seconds.wrappedValue)) seconds")
                }
            }
            Stepper(value: $draft.cooldownSeconds, in: 0 ... Trigger.maximumCooldown, step: 15) {
                Text(draft.cooldownSeconds == 0 ? "No cooldown" : "At least \(Int(draft.cooldownSeconds)) seconds between starts")
            }
            .accessibilityLabel("Least seconds between one start and the next")
            .accessibilityValue(draft.cooldownSeconds == 0 ? "No cooldown" : "\(Int(draft.cooldownSeconds)) seconds")
        } footer: {
            Text("A condition has to hold for a moment either way, so one that flickers does nothing. A cooldown also keeps one that comes and goes from opening a section again and again: the next start waits until the cooldown is over, if the condition still holds.")
        }
    }
}
