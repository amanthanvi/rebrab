//
//  WeatherPlaceContextTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
@testable import NotchWeather
import Testing

@MainActor
@Suite("Weather keeps each choice with its own city")
struct WeatherPlaceContextTests {
    @Test func submittedCityIsBoundToOneFieldAndOneResultSet() async {
        let source = StubSource()
        source.places = [oslo]
        let controller = Recorder().controller(source: source)
        controller.search("  Oslo\n", for: .away)
        await controller.searchTask?.value
        #expect(controller.matchesSearch("Oslo", for: .away))
        #expect(!controller.matchesSearch("Oslo", for: .home))
        #expect(!controller.chooseResult(oslo, query: "Oslo", for: .home))
        #expect(!controller.chooseResult(oslo, query: "Zurich", for: .away))
        #expect(!controller.chooseResult(zurich, query: "Oslo", for: .away))
        controller.queryChanged("Os", for: .home)
        controller.clearPlace(in: .home)
        #expect(controller.searchResults == [oslo])
        #expect(controller.chooseResult(oslo, query: " Oslo ", for: .away))
        #expect(controller.settings.home == nil)
        #expect(controller.settings.away == oslo)
        #expect(controller.searchResults.isEmpty)
        #expect(controller.searchState == .idle)
        #expect(!controller.chooseResult(oslo, query: "Oslo", for: .away))
    }

    @Test func editedOrClearedCityCannotReturnLate() async throws {
        let source = StubSource()
        source.places = [oslo]
        source.holdsSearches = true
        let controller = Recorder().controller(source: source)
        controller.search("Oslo", for: .away)
        let first = try #require(controller.searchTask)
        await eventually { !source.searches.isEmpty }
        controller.queryChanged("Os", for: .away)
        #expect(first.isCancelled)
        source.release()
        await first.value
        #expect(controller.searchState == .idle)
        #expect(controller.searchResults.isEmpty)
        source.holdsSearches = false
        controller.search("Oslo", for: .away)
        await controller.searchTask?.value
        #expect(controller.searchResults == [oslo])
        controller.clearPlace(in: .away)
        #expect(!controller.matchesSearch("Oslo", for: .away))
        #expect(controller.searchResults.isEmpty)
    }

    @Test func oldRequestCannotReplaceTheOtherCity() async throws {
        let source = StubSource()
        source.holdsSearches = true
        let controller = Recorder().controller(source: source)
        controller.search("Oslo", for: .away)
        let first = try #require(controller.searchTask)
        await eventually { source.searches.count == 1 }
        source.holdsSearches = false
        source.places = [zurich]
        controller.search("Zurich", for: .home)
        await controller.searchTask?.value
        source.places = [oslo]
        source.release()
        await first.value
        #expect(controller.searchResults == [zurich])
        #expect(controller.matchesSearch("Zurich", for: .home))
        #expect(!controller.matchesSearch("Oslo", for: .away))
        #expect(!controller.chooseResult(oslo, query: "Oslo", for: .away))
    }

    @Test func changingTheForecastRetiresItsPreviousAlertImmediately() async {
        let source = StubSource()
        source.report = Fixtures.report(hours: [.partlyCloudy, .partlyCloudy, .moderateRain])
        let recorder = Recorder()
        let controller = recorder.controller(source: source, settings: settings(away: oslo))
        controller.start()
        defer { controller.stop() }
        await eventually { !controller.alerts.isEmpty }
        #expect(!controller.alerts.isEmpty)
        controller.show(.away)
        #expect(controller.alerts.isEmpty)
        #expect(recorder.ended.contains(WeatherActivity.alert))
        #expect(controller.report == nil)
        #expect(source.forecasts == [zurich.coordinate])
    }

    @Test func disablingNetworkRetiresSearchAndForecastActivities() async {
        let source = StubSource()
        source.report = Fixtures.report(hours: [.partlyCloudy, .partlyCloudy, .moderateRain])
        let recorder = Recorder()
        let controller = recorder.controller(source: source)
        controller.start()
        defer { controller.stop() }
        await eventually { !controller.alerts.isEmpty }
        source.places = [oslo]
        controller.search("Oslo", for: .away)
        await controller.searchTask?.value
        source.available = false
        controller.networkSwitchMayHaveChanged()
        #expect(controller.searchState == .failed(.networkOff))
        #expect(controller.searchResults.isEmpty)
        #expect(controller.alerts.isEmpty)
        #expect(recorder.ended.contains(WeatherActivity.alert))
        #expect(recorder.ended.contains(WeatherActivity.conditions))
        #expect(!controller.chooseResult(oslo, query: "Oslo", for: .away))
    }

    @Test func conditionsFitTheCapsuleButYieldToHigherPriority() async throws {
        let recorder = Recorder()
        let controller = recorder.controller(source: StubSource())
        controller.start()
        defer { controller.stop() }
        await eventually { !recorder.published.isEmpty }
        let weather = try #require(recorder.published.first { $0.id.key == WeatherActivity.conditions })
        let inputs = ArbitrationInputs(now: now0)
        let pill = SurfaceSlots.capsule(id: "pill")
        let notch = SurfaceSlots.notch(id: "bar", leadingEarAvailable: false)
        let floating = SurfaceArbiter.arbitrate([weather], on: [pill], inputs: inputs)
        let notched = SurfaceArbiter.arbitrate([weather], on: [notch], inputs: inputs)
        #expect(floating.activities(in: .center, on: pill.id) == [weather.id])
        #expect(notched.activities(in: .trailing, on: notch.id) == [weather.id])
        let meeting = Activity(id: ActivityID(module: "calendar", key: "soon"), priority: 5, lanes: [.center], createdAt: now0)
        let busy = SurfaceArbiter.arbitrate([weather, meeting], on: [pill], inputs: inputs)
        #expect(busy.activities(in: .center, on: pill.id) == [meeting.id])
        #expect(busy.unplaced[weather.id] == .laneFull)
    }
}
