//
//  PrivacyConnectionStatusTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

@MainActor
@Suite("Privacy's Local connection status names everything that asks macOS about the connection")
struct PrivacyConnectionStatusTests {
    private typealias Reader = PrivacySettingsPane.ConnectionReader

    private func active(hasWidgets: Bool, suite isEnabled: Bool, modules: Set<String>) throws -> [Reader] {
        let name = "PrivacyConnectionStatusTests.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        let notch = NotchSettings(store: store)
        notch.isEnabled = isEnabled
        notch.enabledModules = Set(modules.map { .init(rawValue: $0) })
        return Reader.active(hasWidgets: hasWidgets, notch: notch)
    }

    @Test("Weather alone shows its line, Widgets alone its own, and both show both")
    func eachReader() throws {
        #expect(try active(hasWidgets: false, suite: true, modules: ["weather"]) == [.weather])
        #expect(try active(hasWidgets: true, suite: false, modules: []) == [.widgets])
        #expect(try active(hasWidgets: true, suite: true, modules: ["weather", "calendar"]) == [.widgets, .weather])
    }

    @Test("With both off nothing is shown: another notch module doesn't count, nor Weather with the notch off")
    func nothingReads() throws {
        #expect(try active(hasWidgets: false, suite: true, modules: ["calendar"]).isEmpty)
        #expect(try active(hasWidgets: false, suite: false, modules: ["weather"]).isEmpty)
    }

    @Test("Each line speaks of its own feature")
    func explanations() {
        let weather = String(localized: Reader.weather.explanation)
        let widgets = String(localized: Reader.widgets.explanation)
        #expect(weather != widgets)
        #expect(!weather.isEmpty && !widgets.isEmpty)
    }
}
