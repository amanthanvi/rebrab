//
//  SetupPreferenceTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
import UserNotifications
@testable import Thaw

@MainActor
@Suite("Notification and preview preferences", .serialized, .scratchDefaults)
struct SetupPreferenceTests {
    @Test("Muting notifications suppresses shortcut feedback even before the app reloads Settings")
    func mutedNotifications() throws {
        let settings = GeneralSettings()
        settings.loadInitialState()
        #expect(settings.showNotifications)
        let request = try #require(UserNotificationManager.request(with: .hotkeyToggleFeedback, title: "Title", body: "Details"))
        #expect(request.content.title == "Title")
        #expect(request.content.body == "Details")
        settings.showNotifications = false
        #expect(UserNotificationManager.request(with: .hotkeyToggleFeedback, title: "Muted", body: "") == nil)
        let reloaded = GeneralSettings()
        reloaded.loadInitialState()
        #expect(!reloaded.showNotifications)
        reloaded.handleExternalSettingsChange(Notification(name: .settingsDidChangeViaURI, userInfo: [
            "key": "showNotifications", "value": true,
        ]))
        #expect(UserNotificationManager.request(with: .hotkeyToggleFeedback, title: "Again", body: "") != nil)
    }

    @Test("A forecast notification needs existing permission and the local master switch")
    func forecastRequiresPriorConsent() throws {
        Defaults.set(true, forKey: .showNotifications)
        for access in [NotificationAuthorization.notAsked, .off] {
            #expect(UserNotificationManager.forecastRequest("Details", authorization: access) == nil)
        }
        let allowed = try #require(UserNotificationManager.forecastRequest("Details", authorization: .allowed))
        #expect(allowed.identifier == UserNotificationIdentifier.forecast.rawValue)
        #expect(allowed.content.body == "Details" && allowed.content.userInfo.isEmpty)
        #expect(allowed.trigger == nil)
        Defaults.set(false, forKey: .showNotifications)
        #expect(UserNotificationManager.forecastRequest("Details", authorization: .allowed) == nil)
    }

    @Test("Stored intervals retain their value even when the refresh minimum makes them equivalent",
          arguments: [0.0, 0.25, 1.0, 2.5, 3.0, 3.5, 4.0, 5.0])
    func intervalRoundTrip(seconds: Double) {
        let layout = LayoutSettings()
        layout.iconRefreshInterval = seconds
        let loaded = LayoutSettings()
        loaded.loadInitialState()
        #expect(loaded.iconRefreshInterval == seconds)
        let selected = PreviewRefreshInterval.selection(for: loaded.iconRefreshInterval)
        #expect(PreviewRefreshInterval.options(including: selected).contains(selected))
        if seconds > 0, seconds <= 2.5 {
            #expect(selected == Defaults.DefaultValue.iconRefreshInterval)
        } else {
            #expect(selected == seconds)
        }
    }

    @Test("Off or invalid intervals cannot schedule captures or overflow the timer conversion",
          arguments: [0.0, -1, 5.01, Double.nan, .infinity, .greatestFiniteMagnitude])
    func invalidIntervals(seconds: Double) {
        #expect(PreviewRefreshInterval.selection(for: seconds) == 0)
        #expect(PreviewRefreshInterval.milliseconds(for: seconds) == nil)
    }

    @Test("A slower choice never speeds up after several unchanged images")
    func backoff() throws {
        for (interval, active, idle) in [(0.25, 2500, 4000), (3.5, 3500, 4000), (5, 5000, 5000)] {
            let base = try #require(PreviewRefreshInterval.milliseconds(for: interval))
            #expect(MenuBarItemImageCache.backedOffTickMilliseconds(baseMilliseconds: base, changelessStreak: 0) == active)
            #expect(MenuBarItemImageCache.backedOffTickMilliseconds(baseMilliseconds: base, changelessStreak: 50) == idle)
        }
    }

    @Test("Settings search opens the notification row and the preview interval under Layout options")
    func search() throws {
        let notifications = try #require(SearchIndex.entries.first { $0.id == "general.showNotifications" })
        #expect(notifications.pane == .general)
        #expect(notifications.property == .general("showNotifications"))
        let organize = try #require(SearchIndex.entries.first { $0.id == "layout.organize" })
        #expect(organize.pane == .menuBarLayout)
        #expect(organize.disclosure == nil)
        let previews = try #require(SearchIndex.entries.first { $0.id == "layout.iconRefreshInterval" })
        #expect(previews.pane == .menuBarLayout)
        #expect(previews.disclosure == .layoutOptions)
        #expect(previews.property == .layout("iconRefreshInterval"))
    }
}
