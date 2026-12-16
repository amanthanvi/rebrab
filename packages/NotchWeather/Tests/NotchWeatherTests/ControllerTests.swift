//
//  ControllerTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
@testable import NotchWeather
import Testing

@MainActor
@Suite("Weather asks nothing and requests nothing until there is a place and the network switch is on")
struct ControllerStartTests {
    @Test("With no place there is nothing to read, and no request")
    func needsPlace() {
        let source = StubSource()
        let controller = Recorder().controller(source: source, settings: settings(home: nil))
        controller.start()
        #expect(controller.status == .needsPlace)
        #expect(source.forecasts.isEmpty)
        #expect(controller.timersSet == 0)
    }

    @Test("With the network switch off nothing is requested, from the start, a refresh, a wake or a search")
    func switchOff() async {
        let source = StubSource()
        source.available = false
        let recorder = Recorder()
        let timer = ManualTimer()
        let controller = recorder.controller(source: source, timer: timer)
        controller.start()
        #expect(controller.status == .networkOff)
        controller.refresh()
        controller.refreshByRequest()
        controller.didWake()
        controller.search("Zurich")
        controller.update(.unit) { $0.unit = .fahrenheit }
        await Task.yield()
        #expect(source.forecasts.isEmpty)
        #expect(source.searches.isEmpty)
        #expect(controller.searchState == .failed(.networkOff))
        #expect(!timer.isSet, "no retry timer either")
        #expect(recorder.published.isEmpty)
    }

    @Test("Turning the switch on reads at once; turning it off cancels the request in flight and shows it")
    func switchChanges() async {
        let source = StubSource()
        source.available = false
        let recorder = Recorder()
        let timer = ManualTimer()
        let controller = recorder.controller(source: source, timer: timer)
        controller.start()
        #expect(controller.status == .networkOff)
        source.available = true
        controller.networkSwitchMayHaveChanged()
        await eventually { controller.status == .ready }
        #expect(source.forecasts.count == 1)
        // A request in flight when the switch goes off is dropped, and its answer is never shown.
        source.holds = true
        controller.refresh()
        await eventually { source.forecasts.count == 2 }
        source.available = false
        controller.networkSwitchMayHaveChanged()
        #expect(controller.status == .networkOff)
        #expect(!timer.isSet)
        source.holds = false
        source.release()
        for _ in 0 ..< 20 { await Task.yield() }
        #expect(controller.status == .networkOff)
        #expect(recorder.ended.contains(WeatherActivity.conditions), "the ear stops showing a forecast that can't be kept current")
    }
}

@MainActor
@Suite("Refreshing: a good report stands for 30 minutes, a failure backs off, and nothing loops")
struct RefreshTests {
    @Test("A report is shown, published for the ear, and the next read is set 30 minutes ahead by one timer")
    func success() async {
        let source = StubSource()
        let recorder = Recorder()
        let timer = ManualTimer()
        let controller = recorder.controller(source: source, timer: timer)
        controller.start()
        await eventually { controller.status == .ready }
        #expect(controller.report?.current.temperature == 9.4)
        #expect(source.forecasts.first == zurich.coordinate)
        let ear = recorder.published.last { $0.id.key == WeatherActivity.conditions }
        #expect(ear?.lanes == [.trailing, .center])
        #expect(ear?.interruption == .passive)
        #expect(timer.delays == [30 * 60])
        #expect(controller.timerDelay == WeatherController.refreshInterval)
        #expect(controller.timersSet == 1)
    }

    @Test("When the timer fires the place is read again, and again 30 minutes later")
    func timerRefreshes() async {
        let source = StubSource()
        let timer = ManualTimer()
        let controller = Recorder().controller(source: source, timer: timer)
        controller.start()
        await eventually { controller.status == .ready }
        timer.fire()
        await eventually { source.forecasts.count == 2 }
        await eventually { controller.status == .ready }
        #expect(timer.delays == [1800, 1800])
    }

    @Test("A failure keeps the last report, says why, and retries after 5, 10, 20 and then 30 minutes")
    func backoff() async {
        let source = StubSource()
        let timer = ManualTimer()
        let controller = Recorder().controller(source: source, timer: timer)
        controller.start()
        await eventually { controller.status == .ready }
        source.failure = .unreachable
        var expected = 1
        for _ in 0 ..< 5 {
            timer.fire()
            expected += 1
            await eventually { source.forecasts.count == expected }
            await eventually { controller.status == .failed(.unreachable) }
            #expect(controller.report?.current.temperature == 9.4, "the last report stays")
        }
        #expect(timer.delays == [1800, 300, 600, 1200, 1800, 1800])
        // A success resets the backoff.
        source.failure = nil
        timer.fire()
        await eventually { controller.status == .ready }
        source.failure = .server(500)
        timer.fire()
        await eventually { controller.status == .failed(.server(500)) }
        #expect(timer.delays.last == 300)
    }

    @Test("A wake reads again only when the report is more than ten minutes old")
    func wake() async {
        let source = StubSource()
        let recorder = Recorder()
        let controller = recorder.controller(source: source)
        controller.start()
        await eventually { controller.status == .ready }
        recorder.clock = now0.addingTimeInterval(5 * 60)
        controller.didWake()
        await Task.yield()
        #expect(source.forecasts.count == 1)
        recorder.clock = now0.addingTimeInterval(11 * 60)
        controller.didWake()
        await eventually { source.forecasts.count == 2 }
    }

    @Test("The Refresh button waits a minute between reads")
    func manualSpacing() async {
        let source = StubSource()
        let recorder = Recorder()
        let controller = recorder.controller(source: source)
        controller.start()
        await eventually { controller.status == .ready }
        controller.refreshByRequest()
        await Task.yield()
        #expect(source.forecasts.count == 1)
        recorder.clock = now0.addingTimeInterval(61)
        controller.refreshByRequest()
        await eventually { source.forecasts.count == 2 }
    }

    @Test("A read that finishes after the place changed is dropped")
    func staleAnswer() async {
        let source = StubSource()
        source.holds = true
        let recorder = Recorder()
        let controller = recorder.controller(source: source, settings: settings(away: oslo))
        controller.start()
        await eventually { source.forecasts.count == 1 }
        recorder.clock = now0.addingTimeInterval(61)
        controller.show(.away)
        await eventually { source.forecasts.count == 2 }
        source.holds = false
        source.release()
        await eventually { controller.status == .ready }
        #expect(source.forecasts == [zurich.coordinate, oslo.coordinate])
        #expect(controller.settings.activePlace == oslo)
    }

    @Test("Stopping cancels the timer and the read and ends what was published")
    func stopping() async {
        let source = StubSource()
        let recorder = Recorder()
        let timer = ManualTimer()
        let controller = recorder.controller(source: source, timer: timer)
        controller.start()
        await eventually { controller.status == .ready }
        controller.stop()
        #expect(!timer.isSet)
        #expect(recorder.ended.contains(WeatherActivity.conditions))
        controller.refresh()
        #expect(source.forecasts.count == 1, "a stopped controller reads nothing")
    }
}

@MainActor
@Suite("Places, units and what a change reads again")
struct PlaceTests {
    @Test("Choosing a place stores it, reads it, and clears the search")
    func choose() async {
        let source = StubSource()
        source.places = [oslo]
        var saved: [WeatherSetting] = []
        let controller = Recorder().controller(source: source, settings: settings(home: nil)) { saved.append($0) }
        controller.start()
        controller.search("Oslo")
        await eventually { controller.searchState == .results }
        #expect(source.searches == ["Oslo"])
        #expect(controller.searchResults == [oslo])
        controller.choose(oslo, for: .home)
        #expect(controller.searchState == .idle)
        #expect(controller.searchResults.isEmpty)
        #expect(saved == [.home])
        await eventually { controller.status == .ready }
        #expect(source.forecasts.first == oslo.coordinate)
    }

    @Test("A search with no match, and one that fails, say so")
    func searchStates() async {
        let source = StubSource()
        let controller = Recorder().controller(source: source)
        controller.search("Nowhere")
        await eventually { controller.searchState == .noMatches }
        source.failure = .unreachable
        controller.search("Zurich")
        await eventually { controller.searchState == .failed(.unreachable) }
        controller.search("   ")
        #expect(controller.searchState == .idle)
        #expect(source.searches == ["Nowhere", "Zurich"], "a blank name makes no request")
    }

    @Test("Home and away are separate places, and showing the other reads it")
    func homeAndAway() async {
        let source = StubSource()
        let recorder = Recorder()
        let controller = recorder.controller(source: source, settings: settings(away: oslo))
        controller.start()
        await eventually { controller.status == .ready }
        recorder.clock = now0.addingTimeInterval(61)
        controller.show(.away)
        await eventually { source.forecasts.count == 2 }
        #expect(source.forecasts.last == oslo.coordinate)
        #expect(controller.settings.home == zurich)
        controller.clearPlace(in: .away)
        #expect(controller.settings.away == nil)
    }

    @Test("A different unit reads nothing: the forecast is kept in metric and converted here")
    func unit() async {
        let source = StubSource()
        let controller = Recorder().controller(source: source)
        controller.start()
        await eventually { controller.status == .ready }
        controller.update(.unit) { $0.unit = .fahrenheit }
        for _ in 0 ..< 20 { await Task.yield() }
        #expect(source.forecasts.count == 1, "no request for a unit")
        #expect(controller.settings.unit == .fahrenheit)
        #expect(controller.report?.current.temperature == 9.4, "the report itself is still Celsius")
    }

    @Test("A setting that changes nothing is neither saved nor read again")
    func noChange() async {
        let source = StubSource()
        var saved: [WeatherSetting] = []
        let controller = Recorder().controller(source: source) { saved.append($0) }
        controller.start()
        await eventually { controller.status == .ready }
        controller.update(.showsWind) { $0.showsWind = $0.showsWind }
        controller.update(.unit) { $0.unit = $0.unit }
        #expect(saved.isEmpty)
        #expect(source.forecasts.count == 1)
        controller.update(.showsWind) { $0.showsWind.toggle() }
        #expect(saved == [.showsWind])
        #expect(source.forecasts.count == 1, "a display toggle doesn't read again")
    }
}

@MainActor
@Suite("Forecast-based alerts reach the notch as a banner")
struct ControllerAlertTests {
    @Test("An alert's banner lasts the chosen length")
    func bannerLength() async {
        let source = StubSource()
        source.report = Fixtures.report(hours: [.partlyCloudy, .partlyCloudy, .moderateRain])
        let recorder = Recorder()
        var settings = withHome()
        settings.alertBannerSeconds = 60
        let controller = recorder.controller(source: source, settings: settings)
        controller.start()
        await eventually { !controller.alerts.isEmpty }
        let banner = recorder.published.filter { $0.id.key == WeatherActivity.alert }
        #expect(banner.first?.expiresAt == now0.addingTimeInterval(60))
    }

    @Test("A forecast with rain coming publishes one banner, labelled forecast-based, that expires by itself")
    func rain() async {
        let source = StubSource()
        source.report = Fixtures.report(hours: [.partlyCloudy, .partlyCloudy, .moderateRain])
        let recorder = Recorder()
        let controller = recorder.controller(source: source)
        controller.start()
        await eventually { !controller.alerts.isEmpty }
        let banner = recorder.published.filter { $0.id.key == WeatherActivity.alert }
        #expect(banner.count == 1)
        #expect(banner.first?.lanes == [.overlay])
        #expect(banner.first?.interruption == .active)
        #expect(banner.first?.expiresAt == now0.addingTimeInterval(WeatherSettings.defaultAlertBannerSeconds))
        #expect(controller.alerts.map(\.category) == [.rain])
        #expect(WeatherAlert.basis.contains("Forecast-based"))
    }

    @Test("One location-free notification per new forecast episode, only after opt-in", arguments: [false, true])
    func forecastNotifications(optedIn: Bool) async throws {
        let source = StubSource()
        source.report = Fixtures.report(hours: [.partlyCloudy, .thunderstorm, .heavySnow, .heavyFreezingRain])
        var config = withHome()
        config.postsForecastNotifications = optedIn
        let place = try #require(config.activePlace)
        let recorder = Recorder()
        let timer = ManualTimer()
        var notices = [String]()
        let controller = recorder.controller(source: source, timer: timer, settings: config)
        controller.onForecastNotification = { notices.append($0) }
        controller.start()
        defer { controller.stop() }
        await eventually { controller.alerts.count == 3 }
        #expect(notices.count == (optedIn ? 1 : 0))
        if optedIn {
            let notice = try #require(notices.first)
            #expect(!notice.contains(place.name))
            #expect(notice.hasSuffix(WeatherAlert.basis))
            for alert in controller.alerts {
                #expect(notice.contains("\(alert.code.title) · \(WeatherText.time(alert.expectedAt, in: .current))"))
            }
        }
        timer.fire()
        await eventually { source.forecasts.count == 2 && controller.status == .ready }
        #expect(notices.count == (optedIn ? 1 : 0))
    }

    @Test("Reading the same forecast again doesn't alert twice")
    func once() async {
        let source = StubSource()
        source.report = Fixtures.report(hours: [.partlyCloudy, .partlyCloudy, .moderateRain])
        let recorder = Recorder()
        let timer = ManualTimer()
        let controller = recorder.controller(source: source, timer: timer)
        controller.start()
        await eventually { !controller.alerts.isEmpty }
        timer.fire()
        await eventually { source.forecasts.count == 2 }
        await eventually { controller.status == .ready }
        #expect(recorder.published.filter { $0.id.key == WeatherActivity.alert }.count == 1)
    }

    @Test("A switched-off alert raises nothing")
    func off() async {
        let source = StubSource()
        source.report = Fixtures.report(hours: [.partlyCloudy, .partlyCloudy, .slightSnow])
        var config = settings()
        config.alertsSnow = false
        let recorder = Recorder()
        let controller = recorder.controller(source: source, settings: config)
        controller.start()
        await eventually { controller.status == .ready }
        #expect(controller.alerts.isEmpty)
        #expect(recorder.published.allSatisfy { $0.id.key != WeatherActivity.alert })
    }

    @Test("A different place starts the alerts over")
    func newPlace() async {
        let source = StubSource()
        source.report = Fixtures.report(hours: [.partlyCloudy, .partlyCloudy, .moderateRain])
        let recorder = Recorder()
        recorder.clock = now0
        let controller = recorder.controller(source: source, settings: settings(away: oslo))
        controller.start()
        await eventually { !controller.alerts.isEmpty }
        recorder.clock = now0.addingTimeInterval(61)
        controller.show(.away)
        await eventually { source.forecasts.count == 2 }
        await eventually { recorder.published.filter { $0.id.key == WeatherActivity.alert }.count == 2 }
        #expect(recorder.published.filter { $0.id.key == WeatherActivity.alert }.count == 2)
    }
}

@MainActor
@Suite("Use my location asks only because the person chose it, and stores a rounded position")
struct LocationTests {
    @Test("Nothing asks for Location until the button is used, and a start never does")
    func neverUnprompted() async {
        let recorder = Recorder()
        let location = StubLocation()
        let controller = recorder.controller(source: StubSource(), location: location)
        controller.start()
        await eventually { controller.status == .ready }
        #expect(recorder.requests.isEmpty)
        #expect(location.reads == 0)
    }

    @Test("A granted answer reads the position once and stores it rounded, as the current location")
    func granted() async {
        let recorder = Recorder()
        recorder.permission = .notAsked
        recorder.requestResult = true
        let location = StubLocation()
        location.coordinate = WeatherCoordinate(latitude: 47.376888, longitude: 8.541694)
        let source = StubSource()
        let controller = recorder.controller(source: source, location: location, settings: settings(home: nil))
        controller.start()
        controller.useCurrentLocation(for: .home)
        await eventually { controller.settings.home != nil }
        #expect(recorder.requests == [.location])
        #expect(location.reads == 1)
        #expect(controller.settings.home?.isCurrentLocation == true)
        #expect(controller.settings.home?.coordinate.latitude == 47.38)
        await eventually { controller.status == .ready }
        #expect(source.forecasts.first?.latitudeQuery == "47.38")
    }

    @Test("Location already granted isn't asked again, and a refusal says so and keeps the place")
    func alreadyGrantedAndDenied() async {
        let granted = Recorder()
        granted.permission = .granted
        let location = StubLocation()
        location.coordinate = WeatherCoordinate(latitude: 1, longitude: 2)
        let controller = granted.controller(source: StubSource(), location: location)
        controller.start()
        controller.useCurrentLocation(for: .away)
        await eventually { controller.settings.away != nil }
        #expect(granted.requests.isEmpty)

        let denied = Recorder()
        denied.requestResult = false
        let refused = denied.controller(source: StubSource(), location: StubLocation())
        refused.start()
        refused.useCurrentLocation(for: .home)
        await eventually { refused.locationNotes[.home] != nil }
        #expect(refused.locationNotes[.home] == .denied)
        #expect(refused.settings.home == zurich, "the place stays")
    }

    @Test("A city or clear picked while a coordinate is pending wins", arguments: [true, false])
    func newerPlaceWins(clears: Bool) async throws {
        let recorder = Recorder()
        recorder.permission = .granted
        let location = heldLocation()
        let controller = recorder.controller(source: StubSource(), location: location)
        controller.start()
        defer {
            controller.stop()
            location.releaseReads()
        }
        controller.useCurrentLocation(for: .home)
        let request = try #require(controller.locationTasks[.home])
        await eventually { location.reads == 1 }
        try #require(location.reads == 1)
        if clears {
            controller.clearPlace(in: .home)
        } else {
            controller.choose(oslo, for: .home)
        }
        location.releaseReads()
        await request.value
        #expect(controller.settings.home == (clears ? nil : oslo))
        #expect(controller.locationNotes[.home] == nil)
    }

    @Test("Each slot can finish its own request")
    func requestsInDifferentSlotsAreIndependent() async throws {
        let recorder = Recorder()
        recorder.permission = .granted
        let location = heldLocation()
        let controller = recorder.controller(source: StubSource(), location: location, settings: settings(home: nil))
        controller.start()
        defer {
            controller.stop()
            location.releaseReads()
        }
        controller.useCurrentLocation(for: .home)
        let home = try #require(controller.locationTasks[.home])
        await eventually { location.reads == 1 }
        controller.useCurrentLocation(for: .away)
        let away = try #require(controller.locationTasks[.away])
        await eventually { location.reads == 2 }
        location.releaseReads()
        await home.value
        await away.value
        #expect(controller.settings.home?.isCurrentLocation == true)
        #expect(controller.settings.away?.isCurrentLocation == true)
    }

    @Test("A coordinate arriving after access is revoked stays out of settings")
    func revokedLocationDoesNotStore() async throws {
        let recorder = Recorder()
        recorder.permission = .granted
        let location = heldLocation()
        let controller = recorder.controller(source: StubSource(), location: location)
        controller.start()
        defer {
            controller.stop()
            location.releaseReads()
        }
        controller.useCurrentLocation(for: .home)
        let request = try #require(controller.locationTasks[.home])
        await eventually { location.reads == 1 }
        recorder.permission = .denied
        location.releaseReads()
        await request.value
        #expect(controller.settings.home == zurich)
        #expect(controller.locationNotes[.home] == .denied)
    }

    @Test("A grant that is no longer effective does not start a coordinate read")
    func staleAuthorizationDoesNotStartCoordinateRead() async throws {
        let recorder = Recorder()
        recorder.permissionAfterRequest = .denied
        let location = StubLocation()
        let controller = recorder.controller(source: StubSource(), location: location)
        controller.start()
        defer { controller.stop() }
        controller.useCurrentLocation(for: .home)
        let request = try #require(controller.locationTasks[.home])
        await request.value
        #expect(location.reads == 0)
        #expect(controller.locationNotes[.home] == .denied)
    }

    @Test("A stopped controller does not take a location request")
    func stoppedControllerDoesNotStartLocationRequest() {
        let recorder = Recorder()
        let controller = recorder.controller(source: StubSource())
        controller.start()
        controller.stop()
        controller.useCurrentLocation(for: .home)
        #expect(controller.locationTasks.isEmpty)
    }

    private func heldLocation() -> StubLocation {
        let location = StubLocation()
        location.coordinate = WeatherCoordinate(latitude: 23.5, longitude: 78.5)
        location.holdsReads = true
        return location
    }

    @Test("An unavailable position belongs only to the row that requested it")
    func unavailable() async throws {
        let recorder = Recorder()
        recorder.permission = .granted
        let location = StubLocation()
        let controller = recorder.controller(source: StubSource(), location: location)
        controller.start()
        defer { controller.stop() }
        controller.useCurrentLocation(for: .home)
        let home = try #require(controller.locationTasks[.home])
        await home.value
        #expect(controller.locationNotes[.home] == .unavailable)
        #expect(controller.locationNotes[.away] == nil)

        location.coordinate = WeatherCoordinate(latitude: 1, longitude: 2)
        controller.useCurrentLocation(for: .away)
        let away = try #require(controller.locationTasks[.away])
        await away.value
        #expect(controller.settings.away?.isCurrentLocation == true)
        #expect(controller.locationNotes[.home] == .unavailable)
        #expect(controller.locationNotes[.away] == nil)

        controller.choose(zurich, for: .home)
        #expect(controller.locationNotes.isEmpty)
    }
}
