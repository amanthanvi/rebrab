//
//  TriggersWindowSections.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI
import TriggersCore

/// The switch above every trigger, and the profile to switch to when they are all off.
struct AllTriggersSection: View {
    let manager: TriggersManager
    let profileSource: ThawProfileSource

    private var choices: [TriggersManager.ProfileChoice] {
        var choices = profileSource.profiles.map { TriggersManager.ProfileChoice(id: $0.id, name: $0.name) }
        if let chosen = manager.offProfile, !choices.contains(where: { $0.id == chosen.id }) {
            choices.append(chosen)
        }
        return choices
    }

    var body: some View {
        ThawSection {
            Toggle("Triggers", isOn: Binding(get: { manager.areTriggersOn }, set: { manager.setTriggersOn($0) }))
                .accessibilityLabel("All triggers")
                .accessibilityValue(manager.areTriggersOn ? "On" : "Off")
            if !manager.areTriggersOn {
                Picker("When off, switch to", selection: Binding(
                    get: { manager.offProfile?.id },
                    set: { id in manager.setOffProfile(id.flatMap { id in choices.first { $0.id == id } }) }
                )) {
                    Text("Don't switch").tag(UUID?.none)
                    ForEach(choices, id: \.id) { choice in
                        Text(choice.name).tag(UUID?.some(choice.id))
                    }
                }
                .accessibilityLabel("Profile to switch to when all triggers are off")
            }
        } footer: {
            if manager.isPausedForZen {
                Text("Zen Mode pauses triggers. Profile changes you request here during the pause are skipped.")
            } else if manager.waitingForHost {
                Text("Waiting for Rebrab. Profile changes you request here while disconnected are skipped.")
            } else if manager.areTriggersOn {
                Text("Switch every trigger off at once without removing any. The whole module can also be turned off in Modules.")
            } else {
                Text("Triggers are off. When connected, turning them off restores the previous profile or applies your choice here. Skipped changes are never replayed.")
            }
        }
    }
}

/// The last few things that happened, kept in memory only and cleared when the module quits.
struct ActivitySection: View {
    let manager: TriggersManager

    private func title(for event: TriggerEvent) -> String {
        switch event.kind {
        case .allOff, .allOn: String(localized: "All triggers")
        default:
            event.triggerID.map { id in manager.triggers.first { $0.id == id }?.activityTitle ?? String(localized: "A trigger") }
                ?? String(localized: "A trigger being edited")
        }
    }

    var body: some View {
        ThawSection {
            Text("Recent Activity")
                .font(ThawType.heading)
                .accessibilityAddTraits(.isHeader)
            if manager.events.isEmpty {
                Text("Nothing yet. Starts, stops and test runs show here.")
                    .foregroundStyle(ThawInk.supporting)
            }
            ForEach(manager.events) { event in
                LabeledContent {
                    Text(event.date, style: .time)
                        .foregroundStyle(ThawInk.supporting)
                } label: {
                    Text(title(for: event))
                    Text(event.summary)
                        .foregroundStyle(ThawInk.supporting)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(title(for: event)): \(event.summary), at \(event.date.formatted(date: .omitted, time: .shortened))")
            }
            if !manager.events.isEmpty {
                Button("Clear Activity", role: .destructive) { manager.clearLog() }
                    .accessibilityLabel("Clear recent activity")
            }
        } footer: {
            Text("The last 50 events, with no network names, places, devices or script output. Kept in memory only.")
        }
    }
}
