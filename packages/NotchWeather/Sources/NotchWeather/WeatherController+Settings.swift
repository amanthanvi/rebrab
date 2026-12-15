//
//  WeatherController+Settings.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI

extension WeatherController {
    // MARK: Settings

    /// What the ear shows for the report of the place now showing: that report while it is under two hours old, nothing else. A
    /// place with no report, or an old one, has no ear.
    func showEarForReport() {
        // Nothing is shown for a place nothing may be requested for (the bar is blocked, or the module isn't running).
        guard isRunning, let place = settings.activePlace, reasonNotToRequest(for: place) == nil,
              let report, services.clock().timeIntervalSince(report.fetchedAt) < Self.staleAfter else {
            endConditions()
            return
        }
        publishConditions(report)
    }

    /// Changes a setting, stores it, and applies what it changes: a different place reads again. A different unit reads nothing:
    /// the forecast is kept in metric and converted here. An alert switch takes effect at the next reading.
    public func update(_ setting: WeatherSetting, _ change: (inout WeatherSettings) -> Void) {
        let before = settings
        change(&settings)
        guard settings != before else { return }
        saveSetting(settings, setting)
        switch setting {
        case .home, .away:
            // A place that was replaced or cleared takes its episodes of rain with it.
            let slot: WeatherSlot = setting == .home ? .home : .away
            // The episodes go when no slot still holds a place with that id (the same city in both slots, or "Use my location"
            // pressed again at the same spot, keeps them). A cleared slot keeps its report for a moment, so choosing the same city
            // again shows it; filling a slot forgets every cached report no slot holds.
            let held = Set([settings.home, settings.away].compactMap { $0?.id })
            if let old = before.place(in: slot), !held.contains(old.id) { engines[old.id] = nil }
            if settings.place(in: slot) != nil { reports = reports.filter { held.contains($0.key) } }
            guard settings.activePlace != before.activePlace else { return }
            report = settings.activePlace.flatMap { reports[$0.id] }
            showEarForReport()
            refreshRespectingSpacing(placeChanged: true)
        case .activeSlot:
            guard settings.activePlace != before.activePlace else { return }
            report = settings.activePlace.flatMap { reports[$0.id] }
            showEarForReport()
            refreshRespectingSpacing(placeChanged: true)
        default:
            break
        }
    }

    /// Picks a searched place for the home or away slot, and clears the search.
    public func choose(_ place: WeatherPlace, for slot: WeatherSlot) {
        locationTasks.removeValue(forKey: slot)?.cancel()
        locationNotes[slot] = nil
        update(slot == .home ? .home : .away) { $0.setPlace(place, in: slot) }
        searchResults = []
        searchState = .idle
    }

    public func clearPlace(in slot: WeatherSlot) {
        locationTasks.removeValue(forKey: slot)?.cancel()
        locationNotes[slot] = nil
        update(slot == .home ? .home : .away) { $0.setPlace(nil, in: slot) }
    }

    public func show(_ slot: WeatherSlot) {
        update(.activeSlot) { $0.activeSlot = slot }
    }
}

// MARK: - Search and location

extension WeatherController {
    // MARK: Search

    /// Looks a city up. A request goes out only for a typed name, and not while the network switch is off.
    public func search(_ query: String) {
        searchTask?.cancel()
        let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            searchResults = []
            searchState = .idle
            return
        }
        guard services.source.isAvailable else {
            searchResults = []
            searchState = .failed(.networkOff)
            return
        }
        searchState = .searching
        // Searches go at least a second apart, and a newer one replaces the one waiting, so a held Return sends about one a second
        // and the latest query. A clock set back never makes the wait longer than the spacing.
        let wait = lastSearchAt.map { min(Self.searchSpacing, max(0, Self.searchSpacing - services.clock().timeIntervalSince($0))) } ?? 0
        searchTask = Task { @MainActor [weak self, source = services.source] in
            do {
                if wait > 0 { try await self?.services.wait(wait) }
                guard let self, !Task.isCancelled else { return }
                lastSearchAt = services.clock()
                let places = try await source.search(name)
                guard !Task.isCancelled else { return }
                searchResults = places
                searchState = places.isEmpty ? .noMatches : .results
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled else { return }
                searchResults = []
                searchState = .failed((error as? WeatherFailure) ?? .unreachable)
            }
        }
    }

    // MARK: Location

    /// "Use my location", for a slot. The only place Weather ever asks for Location, and only because the person chose it.
    public func useCurrentLocation(for slot: WeatherSlot) {
        guard isRunning else { return }
        locationTasks[slot]?.cancel()
        locationNotes[slot] = nil
        locationTasks[slot] = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer {
                if !Task.isCancelled { locationTasks[slot] = nil }
            }
            if services.permissionStatus(.location) != .granted {
                let granted = await services.requestPermission(.location)
                guard !Task.isCancelled else { return }
                guard granted, services.permissionStatus(.location) == .granted else {
                    locationNotes[slot] = .denied
                    return
                }
            }
            let coordinate = await services.location().currentCoordinate()
            guard !Task.isCancelled else { return }
            guard services.permissionStatus(.location) == .granted else {
                locationNotes[slot] = .denied
                return
            }
            guard let coordinate else {
                locationNotes[slot] = .unavailable
                return
            }
            choose(
                WeatherPlace(name: "Current location", coordinate: coordinate, isCurrentLocation: true, setAt: services.clock()),
                for: slot
            )
        }
    }
}
