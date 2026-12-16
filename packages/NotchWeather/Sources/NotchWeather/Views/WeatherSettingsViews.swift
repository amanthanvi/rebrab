//
//  WeatherSettingsViews.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import NotchCoreUI
import SwiftUI

/// The module's settings: the unit, what to show, the alerts and the two places.
struct WeatherSettingsView: View {
    let controller: WeatherController

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Temperature", selection: Binding(get: { controller.settings.unit }, set: { value in controller.update(.unit) { $0.unit = value } })) {
                ForEach(WeatherUnit.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            ForEach(WeatherSlot.allCases) { slot in
                WeatherPlaceRow(controller: controller, slot: slot)
            }
            Divider()
            toggle("Feels-like temperature", .showsFeelsLike, \.showsFeelsLike)
            toggle("Humidity", .showsHumidity, \.showsHumidity)
            toggle("Chance of precipitation", .showsPrecipitationChance, \.showsPrecipitationChance)
            toggle("UV index", .showsUV, \.showsUV)
            toggle("Wind", .showsWind, \.showsWind)
            toggle("Pressure", .showsPressure, \.showsPressure)
            toggle("Cloud cover", .showsCloudCover, \.showsCloudCover)
            toggle("Sunrise and sunset", .showsSun, \.showsSun)
            toggle("Moon phase", .showsMoon, \.showsMoon)
            Divider()
            Text("Forecast-based alerts").font(.subheadline)
            toggle("Rain expected", .alertsRain, \.alertsRain)
            toggle("Snow expected", .alertsSnow, \.alertsSnow)
            toggle("Icy conditions expected", .alertsIce, \.alertsIce)
            toggle("Send forecast alerts to Notification Center", .postsForecastNotifications, \.postsForecastNotifications)
            if controller.settings.postsForecastNotifications {
                Text("Allow notifications in Rebrab’s Privacy settings and turn on Show notifications in General. Alerts use your Mac’s time and omit the place name.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Picker("Show an alert as a banner for", selection: Binding(
                get: { controller.settings.alertBannerSeconds },
                set: { value in controller.update(.alertBannerSeconds) { $0.alertBannerSeconds = value } }
            )) {
                ForEach(NotchBannerDuration.choices, id: \.self) { seconds in
                    Text(NotchBannerDuration.label(seconds)).tag(seconds)
                }
            }
            // In this plain list the picker's title is drawn apart from it: name it for VoiceOver.
            .accessibilityLabel("Show an alert as a banner for")
            Text("Open-Meteo has no official weather warnings, so these alerts come from the forecast and say so.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func toggle(_ title: LocalizedStringKey, _ setting: WeatherSetting, _ keyPath: WritableKeyPath<WeatherSettings, Bool>) -> some View {
        Toggle(title, isOn: Binding(
            get: { controller.settings[keyPath: keyPath] },
            set: { value in controller.update(setting) { $0[keyPath: keyPath] = value } }
        ))
    }
}

/// One place (Home or Away): its city, a search for another, and the optional "Use my location".
private struct WeatherPlaceRow: View {
    let controller: WeatherController
    let slot: WeatherSlot
    @State private var query = ""

    private var isActive: Bool { controller.settings.activeSlot == slot }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(slot.title).font(.subheadline)
                Text(controller.settings.place(in: slot)?.displayName ?? String(localized: "Not set")).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if isActive {
                    Text("Showing").font(.caption).foregroundStyle(.secondary)
                } else {
                    Button("Show") { controller.show(slot) }.disabled(controller.settings.place(in: slot) == nil)
                }
            }
            HStack {
                TextField("Search for a city", text: $query)
                    .onChange(of: query) { _, text in controller.queryChanged(text, for: slot) }
                    .onSubmit { controller.search(query, for: slot) }
                Button("Search") { controller.search(query, for: slot) }
                    .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Use my location") { controller.useCurrentLocation(for: slot) }
                if controller.settings.place(in: slot) != nil {
                    Button("Clear") { controller.clearPlace(in: slot) }
                }
            }
            if controller.matchesSearch(query, for: slot) {
                results
            }
            if let note = controller.locationNotes[slot] {
                Text(note == .denied
                    ? String(localized: "Location access wasn't allowed. Search for a city instead.")
                    : String(localized: "Your location couldn't be read."))
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder
    private var results: some View {
        switch controller.searchState {
        case .idle:
            EmptyView()
        case .searching:
            ProgressView().controlSize(.small)
        case .noMatches:
            Text("No city by that name.").font(.caption).foregroundStyle(.secondary)
        case let .failed(failure):
            Text(WeatherText.message(for: failure)).font(.caption).foregroundStyle(.orange)
        case .results:
            ForEach(controller.searchResults) { place in
                Button {
                    if controller.chooseResult(place, query: query, for: slot) { query = "" }
                } label: {
                    Text(place.displayName)
                }
                .buttonStyle(.link)
            }
        }
    }
}
