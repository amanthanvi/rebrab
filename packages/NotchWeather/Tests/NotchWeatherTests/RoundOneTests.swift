//
//  RoundOneTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
import NotchModuleTestSupport
@testable import NotchWeather
import Testing

private let utc = TimeZone(secondsFromGMT: 0) ?? .gmt

/// An Open-Meteo-shaped report whose hourly entries start at midnight of the place's day, as the answer's do.
private func midnightReport(zone: TimeZone = utc) -> WeatherReport {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let midnight = calendar.startOfDay(for: now0)
    let hours = (0 ..< 48).map { index in
        WeatherReport.Hour(
            time: midnight.addingTimeInterval(TimeInterval(index) * 3600),
            temperature: 5,
            code: .overcast,
            // The chance grows through the day, so the hour that is read is the one that shows.
            precipitationChance: index
        )
    }
    return WeatherReport(
        fetchedAt: now0,
        utcOffset: 0,
        timeZoneIdentifier: zone.identifier,
        current: .init(
            time: now0, temperature: 5, apparentTemperature: nil, humidity: nil, code: .overcast, isDay: true,
            windSpeed: nil, windDirection: nil, pressure: nil, cloudCover: nil, uvIndex: nil
        ),
        hourly: hours,
        daily: []
    )
}

@Suite("The hour that holds now, and the day and night of a place")
struct ReportHoursTests {
    @Test("The rain chance is the hour that holds now's, not the first entry, which is midnight")
    func hourHolding() {
        let report = midnightReport()
        #expect(report.hourly.first?.precipitationChance == 0, "the first entry is midnight's")
        // now0 is 12:30 UTC: the 12:00 hour, whose chance is 12.
        #expect(report.hour(holding: now0)?.precipitationChance == 12)
        #expect(report.hour(holding: hour0)?.precipitationChance == 12, "an hour's own start belongs to it")
        #expect(report.hour(holding: hour0.addingTimeInterval(3599))?.precipitationChance == 12)
        #expect(report.hour(holding: hour0.addingTimeInterval(3600))?.precipitationChance == 13)
        #expect(report.hour(holding: now0.addingTimeInterval(-86400 * 3)) == nil, "no hour for a moment the report doesn't cover")
    }

    @Test("The place's time zone is the answer's identifier, so a clock change inside the forecast is right; the offset is only the fallback")
    func timeZone() {
        var report = midnightReport()
        report.timeZoneIdentifier = "America/New_York"
        report.utcOffset = -18000
        #expect(report.timeZone.identifier == "America/New_York")
        // 2026-03-08 06:00 UTC is 01:00 EST; 08:00 UTC is 04:00 EDT, after the clock change at 07:00 UTC.
        let before = Date(timeIntervalSince1970: 1_772_949_600)
        let after = Date(timeIntervalSince1970: 1_772_956_800)
        #expect(report.timeZone.secondsFromGMT(for: before) == -18000)
        #expect(report.timeZone.secondsFromGMT(for: after) == -14400)
        report.timeZoneIdentifier = nil
        #expect(report.timeZone.secondsFromGMT() == -18000, "no identifier: the fixed offset")
        report.timeZoneIdentifier = "Not/AZone"
        #expect(report.timeZone.secondsFromGMT() == -18000, "a name that isn't a zone is the fallback too")
    }

    @Test("The parser keeps the zone identifier the answer gives, and drops one that isn't a zone")
    func parserKeepsTheZone() throws {
        let report = try OpenMeteoParser.forecast(from: Data(Fixtures.forecastJSON.utf8), fetchedAt: now0)
        #expect(report.timeZoneIdentifier == "Europe/Zurich")
        let bad = #"{"timezone": "Mars/Olympus", "current": {"time": 1795609800, "temperature_2m": 1}}"#
        #expect(try OpenMeteoParser.forecast(from: Data(bad.utf8), fetchedAt: now0).timeZoneIdentifier == nil)
    }

    @Test("An hour is day or night by the place's sunrise and sunset; with none, by the current reading near now, else the hour of day")
    func isDay() {
        var report = midnightReport()
        report.daily = [.init(
            date: Date(timeIntervalSince1970: 1_795_564_800), code: .overcast, high: 8, low: 2, precipitationChance: 0,
            sunrise: Date(timeIntervalSince1970: 1_795_589_160), sunset: Date(timeIntervalSince1970: 1_795_620_720), uvIndexMax: 1
        )]
        #expect(report.isDay(at: Date(timeIntervalSince1970: 1_795_600_000)), "between sunrise and sunset")
        #expect(!report.isDay(at: Date(timeIntervalSince1970: 1_795_625_000)), "after sunset")
        #expect(!report.isDay(at: Date(timeIntervalSince1970: 1_795_570_000)), "before sunrise")
        // No sunrise or sunset for the day: near now it follows the current reading, elsewhere the hour of day.
        report.daily = []
        report.current.isDay = false
        #expect(!report.isDay(at: now0.addingTimeInterval(600)))
        #expect(report.isDay(at: now0.addingTimeInterval(-6 * 3600 + 45 * 60)), "06:15 is day by the hour")
        #expect(!report.isDay(at: now0.addingTimeInterval(8 * 3600)), "20:30 is night by the hour")
    }
}

@Suite("Units are converted on this Mac from the metric forecast")
struct UnitConversionTests {
    @Test("Celsius to Fahrenheit and kilometres an hour to miles an hour")
    func conversions() {
        #expect(WeatherUnit.fahrenheit.temperature(fromCelsius: 0) == 32)
        #expect(WeatherUnit.fahrenheit.temperature(fromCelsius: 100) == 212)
        #expect(WeatherUnit.fahrenheit.temperature(fromCelsius: -40) == -40)
        #expect(WeatherUnit.celsius.temperature(fromCelsius: 21.5) == 21.5)
        #expect(abs(WeatherUnit.fahrenheit.windSpeed(fromKilometresPerHour: 100) - 62.1371) < 0.001)
        #expect(WeatherUnit.celsius.windSpeed(fromKilometresPerHour: 14) == 14)
    }

    @Test("Text shows the converted number in the unit chosen, never the old unit's")
    func text() {
        #expect(WeatherText.temperature(9.4, unit: .celsius) == "9°")
        #expect(WeatherText.temperature(9.4, unit: .fahrenheit) == "49°")
        #expect(WeatherText.temperature(-0.2, unit: .fahrenheit) == "32°")
    }

    @Test("A place's clock time says whose time it is when it differs from the Mac's")
    func placeTime() {
        let zurich = TimeZone(identifier: "Europe/Zurich") ?? .gmt
        let newYork = TimeZone(identifier: "America/New_York") ?? .gmt
        let same = WeatherText.placeTime(now0, in: zurich, macZone: zurich)
        #expect(!same.contains("place time"))
        let other = WeatherText.placeTime(now0, in: zurich, macZone: newYork)
        #expect(other.contains("place time"))
        #expect(other.hasPrefix(WeatherText.time(now0, in: zurich)))
    }
}

@Suite("A place is unique, and the device's position says it is a snapshot")
struct PlaceLabelTests {
    @Test("Two cities with the same rounded position, or the same name, are different places")
    func uniqueIDs() throws {
        let position = try #require(WeatherCoordinate(latitude: 10.001, longitude: 20.002))
        let one = WeatherPlace(name: "Springfield", detail: "Illinois, United States", coordinate: position)
        let two = WeatherPlace(name: "Springfield", detail: "Missouri, United States", coordinate: position)
        let three = WeatherPlace(name: "Shelbyville", detail: "Illinois, United States", coordinate: position)
        #expect(Set([one.id, two.id, three.id]).count == 3)
        #expect(one.id == WeatherPlace(name: "Springfield", detail: "Illinois, United States", coordinate: position).id)
    }

    @Test("The current location is labelled with the date it was read, and a searched city with its region")
    func labels() throws {
        let position = try #require(WeatherCoordinate(latitude: 47.38, longitude: 8.54))
        let located = WeatherPlace(name: "Current location", coordinate: position, isCurrentLocation: true, setAt: now0)
        #expect(located.displayName.hasPrefix("My location, set "))
        #expect(WeatherPlace(name: "Current location", coordinate: position, isCurrentLocation: true).displayName == "My location")
        #expect(zurich.displayName == "Zurich, Zurich, Switzerland")
        let stored = try JSONDecoder().decode(WeatherPlace.self, from: JSONEncoder().encode(located))
        #expect(stored == located)
    }
}

@Suite("Alerts: thunderstorms, hail, the probability floor and the look-ahead edge")
struct AlertRulesTests {
    private func evaluate(_ hours: [WeatherCode?], chance: Int? = 80, at now: Date = now0) -> [WeatherAlert] {
        var engine = WeatherAlertEngine()
        return engine.evaluate(Fixtures.report(now: now, chance: chance, hours: hours), now: now, policy: WeatherAlertPolicy())
    }

    @Test("A plain thunderstorm counts as rain")
    func thunderstorm() {
        let alerts = evaluate([.partlyCloudy, .partlyCloudy, .thunderstorm])
        #expect(alerts.map(\.category) == [.rain])
        #expect(WeatherCode.thunderstorm.precipitation == .category(.rain))
    }

    @Test("Hail reads \"Hail expected\", under the ice switch, and not \"Icy conditions expected\"")
    func hail() {
        let alerts = evaluate([.partlyCloudy, .thunderstormSlightHail])
        #expect(alerts.map(\.category) == [.ice])
        #expect(alerts.first?.title == "Hail expected")
        #expect(evaluate([.partlyCloudy, .lightFreezingRain]).first?.title == "Icy conditions expected")
        #expect(evaluate([.partlyCloudy, .thunderstormHeavyHail]).first?.title == "Hail expected")
    }

    @Test("Rain or snow with under 40% chance is no alert, and 40% is; ice has no floor; an hour with no chance given counts")
    func floor() {
        #expect(evaluate([.partlyCloudy, .moderateRain], chance: 39).isEmpty)
        #expect(evaluate([.partlyCloudy, .moderateRain], chance: 40).map(\.category) == [.rain])
        #expect(evaluate([.partlyCloudy, .slightSnow], chance: 10).isEmpty)
        #expect(evaluate([.partlyCloudy, .lightFreezingRain], chance: 10).map(\.category) == [.ice])
        #expect(evaluate([.partlyCloudy, .moderateRain], chance: nil).map(\.category) == [.rain])
        #expect(WeatherAlertPolicy.probabilityFloor == 40)
    }

    @Test("The look-ahead edge: the hour that starts at the horizon counts, the next one doesn't")
    func lookAheadEdge() {
        // now0 is 12:30, so three hours ahead is 15:30. The 15:00 hour (index 3) is inside, 16:00 (index 4) is outside.
        #expect(evaluate([.partlyCloudy, .partlyCloudy, .partlyCloudy, .moderateRain]).map(\.category) == [.rain])
        #expect(evaluate([.partlyCloudy, .partlyCloudy, .partlyCloudy, .partlyCloudy, .moderateRain]).isEmpty)
        // At 12:00 sharp the horizon is 15:00 exactly: that hour's start is inside.
        #expect(evaluate([.partlyCloudy, .partlyCloudy, .partlyCloudy, .moderateRain], at: hour0).map(\.category) == [.rain])
    }
}

@MainActor
@Suite("Round one of the council: places, spacing, a stale ear and the switch")
struct ControllerRoundOneTests {
    @Test("Showing Home again after Away doesn't repeat what was said, and a replaced place starts over")
    func enginesPerPlace() async {
        let source = StubSource()
        source.report = Fixtures.report(hours: [.partlyCloudy, .partlyCloudy, .moderateRain])
        let recorder = Recorder()
        let timer = ManualTimer()
        let controller = recorder.controller(source: source, timer: timer, settings: settings(away: oslo))
        controller.start()
        await eventually { !controller.alerts.isEmpty }
        let alerts = { recorder.published.filter { $0.id.key == WeatherActivity.alert }.count }
        #expect(alerts() == 1)
        // Away is read after the minute has passed: its own first rain is an alert.
        recorder.clock = now0.addingTimeInterval(61)
        controller.show(.away)
        await eventually { source.forecasts.count == 2 }
        await eventually { alerts() == 2 }
        // Back to Home, after another minute: Home's rain was said, and isn't said again.
        recorder.clock = now0.addingTimeInterval(130)
        controller.show(.home)
        await eventually { source.forecasts.count == 3 }
        await eventually { controller.status == .ready }
        #expect(alerts() == 2)
        // Home is replaced by another city: its episodes go with it, so the new one is told its rain.
        recorder.clock = now0.addingTimeInterval(200)
        let bern = WeatherPlace(name: "Bern", detail: "Switzerland", coordinate: WeatherCoordinate(latitude: 46.95, longitude: 7.45)!)
        controller.choose(bern, for: .home)
        await eventually { source.forecasts.count == 4 }
        await eventually { alerts() == 3 }
    }

    @Test("Several alerts in one reading are one banner with all of them")
    func combinedBanner() async {
        let source = StubSource()
        source.report = Fixtures.report(hours: [.partlyCloudy, .moderateRain, .lightFreezingRain])
        let recorder = Recorder()
        let controller = recorder.controller(source: source)
        controller.start()
        await eventually { controller.alerts.count == 2 }
        #expect(Set(controller.alerts.map(\.category)) == [.rain, .ice])
        #expect(recorder.published.filter { $0.id.key == WeatherActivity.alert }.count == 1, "one banner")
    }

    @Test("A request a minute ago, failed or not, holds the Refresh button and a flip of place; after the minute they go")
    func spacing() async {
        let source = StubSource()
        source.failure = .unreachable
        let recorder = Recorder()
        let timer = ManualTimer()
        let controller = recorder.controller(source: source, timer: timer, settings: settings(away: oslo))
        controller.start()
        await eventually { controller.status == .failed(.unreachable) }
        #expect(source.forecasts.count == 1)
        controller.refreshByRequest()
        for _ in 0 ..< 10 { await Task.yield() }
        #expect(source.forecasts.count == 1, "the failed request counts")
        controller.show(.away)
        for _ in 0 ..< 10 { await Task.yield() }
        #expect(source.forecasts.count == 1, "so does a flip of place")
        #expect(timer.isSet, "what is waiting is read when the minute is up")
        recorder.clock = now0.addingTimeInterval(61)
        source.failure = nil
        controller.refreshByRequest()
        await eventually { source.forecasts.count == 2 }
        #expect(source.forecasts.last == oslo.coordinate, "the place showing now")
    }

    @Test("A wake does nothing while a request is loading, and after a failure retries once the minute is up")
    func wakeRules() async {
        let source = StubSource()
        source.holds = true
        let recorder = Recorder()
        let controller = recorder.controller(source: source)
        controller.start()
        await eventually { source.forecasts.count == 1 }
        controller.didWake()
        for _ in 0 ..< 10 { await Task.yield() }
        #expect(source.forecasts.count == 1, "loading: nothing more is started")
        source.holds = false
        source.failure = .unreachable
        source.release()
        await eventually { controller.status == .failed(.unreachable) }
        recorder.clock = now0.addingTimeInterval(30)
        controller.didWake()
        for _ in 0 ..< 10 { await Task.yield() }
        #expect(source.forecasts.count == 1, "inside the minute")
        recorder.clock = now0.addingTimeInterval(65)
        source.failure = nil
        controller.didWake()
        await eventually { controller.status == .ready }
        #expect(source.forecasts.count == 2, "\(source.forecasts.count) reads, status \(controller.status)")
    }

    @Test("The ear goes once the report is two hours old, however the reads are going, and the timer wakes for that moment")
    func staleEar() async {
        let source = StubSource()
        let recorder = Recorder()
        let timer = ManualTimer()
        let controller = recorder.controller(source: source, timer: timer)
        controller.start()
        await eventually { controller.status == .ready }
        #expect(recorder.published.contains { $0.id.key == WeatherActivity.conditions })
        source.failure = .unreachable
        // Reads fail from here on. The next timer is the refresh interval; it never sleeps past the moment the ear goes stale.
        for step in 1 ... 6 {
            recorder.clock = now0.addingTimeInterval(TimeInterval(step) * 25 * 60)
            timer.fire()
            await eventually { controller.status == .failed(.unreachable) }
            if step * 25 * 60 < 2 * 3600 { #expect(!recorder.ended.contains(WeatherActivity.conditions), "not yet, at \(step * 25) minutes") }
        }
        #expect(recorder.ended.contains(WeatherActivity.conditions), "after two hours")
        #expect(controller.report != nil, "the tray still has the last report, with its age")
        #expect(timer.delays.allSatisfy { $0 <= WeatherController.refreshInterval })
    }

    @Test("A cancellation nobody asked for is a failure, not a request that never ends")
    func strayCancellation() async {
        let source = StubSource()
        source.rawError = CancellationError()
        let controller = Recorder().controller(source: source)
        controller.start()
        await eventually { controller.status == .failed(.unreachable) }
        #expect(controller.status == .failed(.unreachable))
    }

    @Test("Revoked Location: the stored current location isn't fetched, the page says so, and allowing it again reads")
    func locationRevoked() async {
        let source = StubSource()
        let recorder = Recorder()
        recorder.permission = .denied
        let located = WeatherPlace(name: "Current location", coordinate: zurich.coordinate, isCurrentLocation: true, setAt: now0)
        let controller = recorder.controller(source: source, settings: settings(home: located))
        controller.start()
        #expect(controller.status == .locationOff)
        controller.refresh()
        controller.didWake()
        controller.refreshByRequest()
        for _ in 0 ..< 10 { await Task.yield() }
        #expect(source.forecasts.isEmpty, "nothing is sent for it")
        #expect(recorder.requests.isEmpty, "and Location isn't asked for")
        #expect(!recorder.published.contains { $0.id.key == WeatherActivity.conditions })
        #expect(WeatherText.locationOffMessage.contains("Location Services"))
        // Allowed again in System Settings: the next read goes out.
        recorder.permission = .granted
        controller.refresh()
        await eventually { controller.status == .ready }
        #expect(source.forecasts.count == 1)
        // A searched city is never held up by Location.
        recorder.permission = .denied
        let searched = recorder.controller(source: StubSource(), settings: settings())
        searched.start()
        await eventually { searched.status == .ready }
    }

    @Test("The Location answer arriving after the module stopped places nothing")
    func locationAfterStop() async {
        let recorder = Recorder()
        recorder.permission = .notAsked
        recorder.holdsPermission = true
        let location = StubLocation()
        location.coordinate = WeatherCoordinate(latitude: 1, longitude: 2)
        let controller = recorder.controller(source: StubSource(), location: location, settings: settings(home: nil))
        controller.start()
        controller.useCurrentLocation(for: .home)
        await eventually { recorder.isWaitingForPermission }
        controller.stop()
        recorder.releasePermission()
        for _ in 0 ..< 20 { await Task.yield() }
        #expect(controller.settings.home == nil)
        #expect(location.reads == 0, "the position isn't even read")
    }
}

@MainActor
@Suite("The network switch is watched through the context")
struct NetworkWatchTests {
    private func gate() -> NotchNetworkGate {
        NotchNetworkGate { request in
            (Data(Fixtures.forecastJSON.utf8), HTTPURLResponse(url: request.url ?? URL(fileURLWithPath: "/"), statusCode: 200, httpVersion: nil, headerFields: nil) ?? URLResponse())
        }
    }

    @Test("Turned off, the ear clears; turned on, a read goes out; stopping stops watching")
    func switchWatch() async throws {
        let recorder = try ContextRecorder(module: "weather", networkGate: gate())
        defer { recorder.tearDown() }
        var config = WeatherSettings()
        config.home = zurich
        config.save(.home, to: recorder.context.defaults)
        let module = WeatherModule()
        try module.start(context: recorder.context)
        #expect(recorder.networkWatchers == 1)
        await eventually { module.controller?.status == .ready }
        #expect(recorder.published.contains { $0.id.key == WeatherActivity.conditions })
        // The switch is turned off in Settings.
        recorder.setNetwork(nil)
        #expect(module.controller?.status == .networkOff)
        #expect(recorder.ended.contains { $0.key == WeatherActivity.conditions }, "the ear is cleared")
        // And on again.
        recorder.setNetwork(gate())
        await eventually { module.controller?.status == .ready }
        module.stop()
        #expect(recorder.networkWatchers == 0)
    }
}
