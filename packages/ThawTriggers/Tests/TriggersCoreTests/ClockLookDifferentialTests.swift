//
//  ClockLookDifferentialTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
import ThawModuleKit
@testable import TriggersCore

/// Two Macs live through the same random events. One searches for the next clock change again after every event, and the
/// other keeps the answer. What they ask of their sources, and when, show and do has to be the same.
@MainActor
@Suite("Keeping the next clock change does what searching every time does")
struct ClockLookDifferentialTests {
    @Test("Random triggers and events, across clock, zone and calendar changes, sleep, Zen and edits", arguments: 0 ..< 16)
    func sameAsSearchingEveryTime(seed: Int) throws {
        var events = RandomEvents(seed: seed)
        let calendar = events.calendar()
        // Three runs in four are inside Rebrab, as the app's always are.
        let macs = try [false, true].map {
            try SimulatedMac(at: events.start, calendar: calendar, isInRebrab: seed % 4 != 0, searchesEveryTime: $0)
        }
        defer { macs.forEach { $0.shutDown() } }
        let keeping = macs[0], searching = macs[1]
        let triggers = (0 ..< 6).map { _ in events.trigger(near: events.start) }
        for mac in macs {
            triggers.forEach { mac.manager.save($0) }
            mac.start()
        }
        var starts = 0
        for step in 0 ..< 120 {
            let event = events.next(on: keeping)
            for mac in macs {
                mac.begin()
                event.happen(mac)
                mac.settle()
            }
            let place = "seed \(seed), step \(step): \(event.name), at \(keeping.now) in \(keeping.calendar.timeZone.identifier)"
            try #require(keeping.log == searching.log, "\(place)")
            try #require(keeping.manager.statuses == searching.manager.statuses, "\(place)")
            // Paused, it holds nothing but the moment it was cleared.
            if keeping.manager.engine?.canAct == true {
                try #require(keeping.manager.environment == searching.manager.environment, "\(place)")
            }
            try #require(keeping.outputs.events == searching.outputs.events, "\(place)")
            starts += keeping.manager.statuses.values.count { $0 == .active }
        }
        #expect(keeping.searches * 2 < searching.searches, "It has to have kept answers for this to compare anything")
        #expect(starts > 0)
    }
}

/// Everything that can happen to a Mac running Triggers, in an order `seed` decides.
@MainActor
struct RandomEvents {
    typealias Event = (name: String, happen: @MainActor (SimulatedMac) -> Void)

    private struct Generator: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }

    /// Zones that change at 02:00, by half an hour, at midnight and never. Greenland isn't here: in the hour before a midnight
    /// it skips the next evening, searching every time finds a later change than the right one (ClockLookTests.skippedLastHour).
    private static let zones = [
        "America/New_York", "Europe/London", "Australia/Lord_Howe", "Africa/Cairo", "America/Santiago", "Asia/Kolkata", "Pacific/Kiritimati", "UTC",
    ]
    /// Shortly before a change of clocks somewhere in `zones`, or an ordinary week.
    private static let starts: [TimeInterval] = [
        1_804_968_000, 1_825_531_200, 1_806_177_600, 1_824_926_400, 1_809_021_600, 1_822_471_200, 1_812_542_400,
    ]

    let start: Date
    private var random: Generator

    init(seed: Int) {
        random = Generator(state: UInt64(seed) &* 7919 &+ 1)
        start = Date(timeIntervalSince1970: Self.starts[seed % Self.starts.count])
    }

    private mutating func number(_ range: ClosedRange<Int>) -> Int {
        Int.random(in: range, using: &random)
    }

    private mutating func flip() -> Bool {
        Bool.random(using: &random)
    }

    // MARK: Triggers

    mutating func calendar() -> Calendar {
        // The test's own is what Triggers starts from when it samples again. Not Greenland's, the one place where searching again
        // gives a worse answer than keeping it (ClockLookTests.skippedLastHour).
        let isGreenland = ["America/Nuuk", "America/Godthab", "America/Scoresbysund"].contains(TimeZone.current.identifier)
        if number(1 ... 4) == 1, !isGreenland { return .current }
        let identifiers: [Calendar.Identifier] = [.gregorian, .gregorian, .gregorian, .iso8601, .buddhist]
        var calendar = Calendar(identifier: identifiers.randomElement(using: &random) ?? .gregorian)
        calendar.timeZone = Self.zones.randomElement(using: &random).flatMap(TimeZone.init(identifier:)) ?? .gmt
        calendar.firstWeekday = number(1 ... 7)
        return calendar
    }

    private mutating func schedule() -> Condition {
        let minutes = [0, 1, 60, 90, 120, 150, 1380, 1439, number(0 ... 1439), number(0 ... 1439)]
        let start = minutes.randomElement(using: &random) ?? 0
        let end = minutes.filter { $0 != start }.randomElement(using: &random) ?? (start + 1) % 1440
        var weekdays = Set<Int>()
        for day in 1 ... 7 where flip() { weekdays.insert(day) }
        return .schedule(.init(startMinute: start, endMinute: end, weekdays: weekdays.isEmpty ? Set(1 ... 7) : weekdays))
    }

    private mutating func condition(near date: Date) -> Condition {
        let day = date + Double(number(-2 ... 4)) * 86400
        let days = Condition.dateRange(.init(start: day, end: flip() ? day + 86400 : nil))
        let icon = Condition.itemImage(.init(item: .init(id: "icon.\(number(1 ... 3))", name: "Icon")))
        switch number(0 ... 11) {
        case 0: return days
        case 1: return .appFrontmost(.init(bundleID: "app.1", name: "App"))
        case 2: return .display(.init(kind: .countAtLeast, count: 1))
        case 3: return .all([schedule(), .batteryLevel(.init())])
        case 4: return .any([schedule(), days, schedule()])
        case 5: return .any([icon, schedule()])
        case 6: return .all([schedule(), .wifi(.init(kind: flip() ? .connectedElsewhere : .anyNetwork, networks: ["Home"]))])
        case 7: return .any([.screenWidth(.init(minimumWidth: 1728, comparison: flip() ? .wider : .narrower)), schedule()])
        default: return schedule()
        }
    }

    mutating func trigger(near date: Date, id known: UUID? = nil) -> Trigger {
        let bits = random.next()
        let id = known ?? withUnsafeBytes(of: (bits, ~bits)) { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
        return Trigger(
            id: id, isEnabled: number(1 ... 5) > 1, condition: condition(near: date),
            actions: [.showItems([.init(id: "test:\(id)", name: "Item")])], delaySeconds: flip() ? 0 : 45
        )
    }

    // MARK: Events

    mutating func next(on mac: SimulatedMac) -> Event {
        // Nothing is sampled while any of these lasts, so none of them lasts long.
        if number(1 ... 5) == 1 {
            if !mac.isRebrabAnswering { return ("Rebrab answers", { $0.isRebrabAnswering = true }) }
            if mac.manager.isPausedForZen || mac.manager.currentWire == nil { return ("out of Zen", { $0.setZen(false) }) }
            if !mac.manager.areTriggersOn { return ("all on", { $0.manager.setTriggersOn(true) }) }
        }
        return switch number(0 ... 25) {
        case 0 ... 5: reading()
        case 6 ... 12: time()
        case 13, 14: zone()
        case 15 ... 19: rebrab()
        default: edit(on: mac)
        }
    }

    private mutating func reading() -> Event {
        let app = "app.\(number(0 ... 2))", level = number(1 ... 40), width = Double(number(1000 ... 2400)), icon = UInt8(number(1 ... 2))
        let wifi: WiFiReading = [.off, .notConnected, .connected(ssid: "Home"), .connected(ssid: "Cafe")].randomElement(using: &random) ?? .off
        switch number(0 ... 3) {
        case 0: return ("network", { $0.send { $0.wifi = wifi } })
        case 1: return ("width", { $0.seeWidth(width) })
        case 2:
            return ("icons for 15 s", { mac in
                for sample in 0 ..< 3 {
                    mac.pass(5)
                    mac.seeIcons(sample == 1 ? icon : 1)
                }
            })
        default:
            return ("app switch and battery", { mac in
                mac.switchApp(to: app)
                mac.send { $0.battery = .present(level: level, source: .battery, isCharging: false) }
            })
        }
    }

    private mutating func time() -> Event {
        let short = Double(number(1 ... 5400)), long = Double(number(1 ... 40)) * 3600
        // A reading can come before macOS says that the clock changed or the Mac woke.
        let isReadFirst = flip()
        func jump(_ name: String, _ change: @escaping @MainActor (SimulatedMac) -> Void) -> Event {
            (name, { mac in
                change(mac)
                if isReadFirst { mac.switchApp(to: "app.1") }
                mac.notice()
            })
        }
        switch number(0 ... 6) {
        case 0: return jump("clock back \(short) s") { $0.setClock(by: -short) }
        case 1: return jump("clock back \(long) s") { $0.setClock(by: -long) }
        case 2: return jump("clock forward \(short) s") { $0.setClock(by: short) }
        case 3: return jump("clock forward \(long) s") { $0.setClock(by: long) }
        case 4: return jump("sleep \(long) s") { $0.sleep(long) }
        case 5: return ("\(long) s awake", { $0.pass(long) })
        default: return ("\(short) s awake", { $0.pass(short) })
        }
    }

    private mutating func zone() -> Event {
        let calendar = calendar()
        return ("calendar changed", { mac in
            mac.calendar = calendar
            mac.notice()
        })
    }

    /// Zen and the connection, with time and edits falling in between.
    private mutating func rebrab() -> Event {
        let away = Double(number(1 ... 30)) * 1800
        func back(_ mac: SimulatedMac) {
            mac.settle()
            mac.pass(away)
            mac.setZen(false)
        }
        switch number(0 ... 5) {
        case 0, 1:
            return ("Zen for \(away) s", { mac in
                mac.setZen(true)
                back(mac)
            })
        case 2: return ("into Zen", { $0.setZen(true) })
        case 3: return ("out of Zen", { $0.setZen(false) })
        case 4:
            return ("Rebrab away for \(away) s", { mac in
                mac.loseConnection()
                back(mac)
            })
        default: return ("Rebrab stops answering", { $0.isRebrabAnswering = false })
        }
    }

    private mutating func edit(on mac: SimulatedMac) -> Event {
        let new = trigger(near: mac.now), known = mac.manager.triggers.randomElement(using: &random)
        let changed = known.map { trigger(near: mac.now, id: $0.id) }
        let preview: Condition? = flip() ? .any([.display(.init()), .itemImage(.init(item: .init(id: "icon.4", name: "Icon")))]) : nil
        switch number(0 ... 10) {
        case 0: return ("saved", { $0.manager.save(new) })
        case 1, 2: return ("changed", { mac in changed.map { _ = mac.manager.save($0) } })
        case 3: return ("removed", { mac in known.map { mac.manager.remove(id: $0.id) } })
        case 4, 5: return ("switched on or off", { mac in known.map { mac.manager.setEnabled(!$0.isEnabled, id: $0.id) } })
        case 6: return ("all off or on", { $0.manager.setTriggersOn(!$0.manager.areTriggersOn) })
        case 7:
            return ("preview", { mac in
                mac.manager.previewSources(for: preview)
                if preview != nil { mac.manager.previewImage(.init(id: "icon.4", name: "Icon")) }
            })
        case 8: return ("run now", { mac in mac.manager.runChoices.first.map { _ = mac.manager.runNow($0) } })
        case 9: return ("drafts imported", { Self.importDraft(new.id, into: $0.manager) })
        default:
            return ("restarted", { mac in
                mac.manager.stop()
                mac.pass(60)
                mac.start()
            })
        }
    }

    /// Rebrab's defaults holding one import, kept in memory: a suite of its own each time takes most of the test's time.
    private final class HostDefaults: UserDefaults {
        var drafts: Data?

        override func data(forKey _: String) -> Data? {
            drafts
        }

        override func removeObject(forKey _: String) {
            drafts = nil
        }
    }

    private static func importDraft(_ id: UUID, into manager: TriggersManager) {
        let draft = ImportedTriggerDraft(id: id, appBundleID: "app.one", appName: "App", targets: [.init(id: "test:x", name: "Item")])
        guard let host = HostDefaults(suiteName: nil) else { return }
        host.drafts = try? JSONEncoder().encode(ImportedTriggerDraftBatch(rules: [draft]))
        manager.adoptImportedDrafts(from: host)
    }
}
