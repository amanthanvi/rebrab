//
//  NotchModuleContextTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCore
import Testing

/// What a context handed to the app glue, recorded for the tests.
@MainActor
private final class GlueRecorder {
    var published: [Activity] = []
    var ended: [ActivityID] = []
    var logs: [(NotchLogLevel, String)] = []
    var requested: [NotchPermission] = []
    var networkOn = false
}

/// A scratch defaults domain, removed when the test ends.
private struct ScratchDefaults {
    let suiteName = "NotchCoreTests.\(UUID().uuidString)"

    func make() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: suiteName))
    }

    func remove() {
        UserDefaults().removePersistentDomain(forName: suiteName)
    }
}

@MainActor
@Suite("Module context and defaults")
struct NotchModuleContextTests {
    private func context(
        _ module: ModuleID,
        store: UserDefaults,
        recorder: GlueRecorder,
        now: Date = Fixture.now
    ) -> NotchModuleContext {
        NotchModuleContext(
            module: module,
            defaults: NotchDefaults(store: store, module: module),
            publish: { recorder.published.append($0) },
            end: { recorder.ended.append($0) },
            permissionStatus: { $0 == .calendars ? .granted : .notAsked },
            requestPermission: { permission in
                recorder.requested.append(permission)
                return permission == .location
            },
            network: { recorder.networkOn ? NotchNetworkGate { _ in throw URLError(.notConnectedToInternet) } : nil },
            now: { now },
            log: { recorder.logs.append(($0, $1)) }
        )
    }

    // MARK: Defaults

    @Test("Keys are namespaced as Notch.<module>.<key>")
    func keyNamespacing() throws {
        let scratch = ScratchDefaults()
        defer { scratch.remove() }
        let store = try scratch.make()
        let defaults = NotchDefaults(store: store, module: "nowPlaying")
        #expect(defaults.prefix == "Notch.nowPlaying.")
        #expect(defaults.key("showArtwork") == "Notch.nowPlaying.showArtwork")

        defaults.set(true, forKey: "showArtwork")
        #expect(store.object(forKey: "Notch.nowPlaying.showArtwork") as? Bool == true)
        #expect(store.object(forKey: "showArtwork") == nil)
    }

    @Test("Each typed read and write goes through the namespace")
    func typedReadsAndWrites() throws {
        let scratch = ScratchDefaults()
        defer { scratch.remove() }
        let store = try scratch.make()
        let defaults = NotchDefaults(store: store, module: "weather")

        #expect(defaults.object(forKey: "unit") == nil)
        #expect(defaults.bool(forKey: "on") == false)
        #expect(defaults.bool(forKey: "on", default: true) == true)
        #expect(defaults.double(forKey: "lat") == 0)
        #expect(defaults.double(forKey: "lat", default: 51.5) == 51.5)
        #expect(defaults.string(forKey: "city") == nil)
        #expect(defaults.data(forKey: "blob") == nil)

        defaults.set(false, forKey: "on")
        defaults.set(40.71, forKey: "lat")
        defaults.set("New York", forKey: "city")
        defaults.set(Data([1, 2, 3]), forKey: "blob")
        #expect(defaults.bool(forKey: "on", default: true) == false)
        #expect(defaults.double(forKey: "lat", default: 51.5) == 40.71)
        #expect(defaults.string(forKey: "city") == "New York")
        #expect(defaults.data(forKey: "blob") == Data([1, 2, 3]))
        #expect(defaults.object(forKey: "city") as? String == "New York")
        #expect(store.string(forKey: "Notch.weather.city") == "New York")
        #expect(store.double(forKey: "Notch.weather.lat") == 40.71)

        defaults.removeObject(forKey: "city")
        #expect(defaults.string(forKey: "city") == nil)
        #expect(store.object(forKey: "Notch.weather.city") == nil)

        defaults.set(nil, forKey: "lat")
        #expect(defaults.object(forKey: "lat") == nil)
    }

    @Test("A value of the wrong type reads as the default")
    func wrongTypeReadsDefault() throws {
        let scratch = ScratchDefaults()
        defer { scratch.remove() }
        let store = try scratch.make()
        let defaults = NotchDefaults(store: store, module: "weather")
        defaults.set("yes", forKey: "on")
        defaults.set("far", forKey: "lat")
        #expect(defaults.bool(forKey: "on", default: true) == true)
        #expect(defaults.double(forKey: "lat", default: 3) == 3)
    }

    @Test("Two modules with the same key don't clobber each other or the app")
    func modulesAreIsolated() throws {
        let scratch = ScratchDefaults()
        defer { scratch.remove() }
        let store = try scratch.make()
        store.set("app", forKey: "enabled")
        let music = NotchDefaults(store: store, module: "music")
        let weather = NotchDefaults(store: store, module: "weather")
        music.set("music", forKey: "enabled")
        weather.set("weather", forKey: "enabled")

        #expect(music.string(forKey: "enabled") == "music")
        #expect(weather.string(forKey: "enabled") == "weather")
        #expect(store.string(forKey: "enabled") == "app")

        music.removeObject(forKey: "enabled")
        #expect(music.string(forKey: "enabled") == nil)
        #expect(weather.string(forKey: "enabled") == "weather")
        #expect(store.string(forKey: "enabled") == "app")
    }

    @Test("The context's defaults use the context's module")
    func contextDefaults() throws {
        let scratch = ScratchDefaults()
        defer { scratch.remove() }
        let store = try scratch.make()
        let context = context("calendar", store: store, recorder: GlueRecorder())
        #expect(context.module == "calendar")
        #expect(context.defaults.prefix == "Notch.calendar.")
        context.defaults.set(15.0, forKey: "leadMinutes")
        #expect(store.double(forKey: "Notch.calendar.leadMinutes") == 15)
    }

    // MARK: Context

    @Test("publish passes the module's own activity through")
    func publishOwnActivity() throws {
        let scratch = ScratchDefaults()
        defer { scratch.remove() }
        let recorder = GlueRecorder()
        let context = try context("music", store: scratch.make(), recorder: recorder)
        let item = Fixture.activity("music", "track")
        context.publish(item)
        #expect(recorder.published == [item])
        #expect(recorder.logs.isEmpty)
    }

    @Test("publish refuses another module's activity and logs an error")
    func publishRefusesOtherModule() throws {
        let scratch = ScratchDefaults()
        defer { scratch.remove() }
        let recorder = GlueRecorder()
        let context = try context("music", store: scratch.make(), recorder: recorder)
        context.publish(Fixture.activity("weather", "rain"))
        #expect(recorder.published.isEmpty)
        #expect(recorder.logs.count == 1)
        #expect(recorder.logs.first?.0 == .error)
        #expect(recorder.logs.first?.1.contains("weather") == true)
    }

    @Test("end(key:) and activityID route the module's own ActivityID")
    func endRoutesOwnID() throws {
        let scratch = ScratchDefaults()
        defer { scratch.remove() }
        let recorder = GlueRecorder()
        let context = try context("music", store: scratch.make(), recorder: recorder)
        context.end(key: "track")
        context.end(key: "volume")
        #expect(recorder.ended == [ActivityID(module: "music", key: "track"), ActivityID(module: "music", key: "volume")])
        #expect(context.activityID("track") == ActivityID(module: "music", key: "track"))
    }

    @Test("Permissions, the network, the clock and the log pass through to the glue")
    func passThroughs() async throws {
        let scratch = ScratchDefaults()
        defer { scratch.remove() }
        let recorder = GlueRecorder()
        let later = Fixture.now.addingTimeInterval(90)
        let context = try context("weather", store: scratch.make(), recorder: recorder, now: later)

        #expect(context.permissionStatus(.calendars) == .granted)
        #expect(context.permissionStatus(.location) == .notAsked)
        #expect(await context.requestPermission(.location))
        #expect(await !context.requestPermission(.automation(bundleIdentifier: "com.apple.Music")))
        #expect(recorder.requested == [.location, .automation(bundleIdentifier: "com.apple.Music")])

        #expect(context.network == nil)
        recorder.networkOn = true
        #expect(context.network != nil)

        #expect(context.now == later)

        context.log(.info, "hello")
        #expect(recorder.logs.count == 1)
        #expect(recorder.logs.first?.0 == .info)
        #expect(recorder.logs.first?.1 == "hello")
    }
}
