//
//  WeatherModule.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI
import SwiftUI

/// The Weather module (S5): Open-Meteo forecasts for a searched city, behind Rebrab's network switch, with forecast-based
/// rain, snow and ice alerts. Location is asked for only when the person picks "Use my location" (ADR 0016 §3).
///
/// Creating the module reads nothing and requests nothing. Started, it makes no request while Rebrab's network switch for
/// Weather is off, refreshes every 30 minutes and on wake, and sets one timer. Only while a read has failed does it listen for the
/// Mac losing its network or getting one back.
@MainActor
public final class WeatherModule: NotchModule {
    public static let moduleID: ModuleID = "weather"
    public static let networkHosts = OpenMeteoClient.hosts
    /// Open-Meteo's terms (CC BY 4.0) ask for this credit, which the tray shows beside the data too.
    public static let acknowledgement: NotchAcknowledgement? = NotchAcknowledgement(
        text: String(localized: "Weather data by Open-Meteo.com, licensed CC BY 4.0"),
        url: URL(string: "https://open-meteo.com/")
    )
    public let permissions: [NotchPermission] = [.location]

    private let makeSource: @MainActor (NotchModuleContext) -> any WeatherDataSource
    private let makeLocation: @MainActor () -> any WeatherLocationSource
    private var context: NotchModuleContext?
    private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    private var stopNetworkWatch: (() -> Void)?

    /// What Weather knows, nil while the module is off.
    public private(set) var controller: WeatherController?

    /// The module over Open-Meteo through Rebrab's gate and CoreLocation.
    public convenience init() {
        self.init(
            source: { context in OpenMeteoClient(gate: { context.network }) },
            location: { CoreLocationSource() }
        )
    }

    init(
        source: @escaping @MainActor (NotchModuleContext) -> any WeatherDataSource,
        location: @escaping @MainActor () -> any WeatherLocationSource
    ) {
        makeSource = source
        makeLocation = location
    }

    public func start(context: NotchModuleContext) throws {
        self.context = context
        var source = makeSource(context)
        var settings = WeatherSettings(reading: context.defaults)
        #if DEBUG
            // A Debug build can be started with a forecast that has rain, snow or ice coming (-RebrabWeatherFixture). It makes
            // no request, and its place isn't stored.
            if let fixture = WeatherFixtureSource(arguments: ProcessInfo.processInfo.arguments) {
                source = fixture
                if settings.home == nil, let coordinate = WeatherCoordinate(latitude: 47.38, longitude: 8.54) {
                    settings.home = WeatherPlace(name: "Fixture City", coordinate: coordinate)
                }
                context.log(.notice, "using the Debug forecast fixture")
            }
        #endif
        let services = WeatherServices(
            source: source,
            location: makeLocation,
            permissionStatus: { context.permissionStatus($0) },
            requestPermission: { await context.requestPermission($0) },
            publish: { context.publish($0) },
            end: { context.end(key: $0) },
            activityID: { context.activityID($0) },
            clock: { context.now },
            observeNetworkRoute: { context.observeNetworkRoute($0) },
            log: { context.log($0, $1) }
        )
        let defaults = context.defaults
        let controller = WeatherController(services: services, settings: settings) { settings, setting in
            settings.save(setting, to: defaults)
        }
        self.controller = controller
        observe(context)
        controller.start()
        context.log(.notice, "started")
    }

    public func stop() {
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
        stopNetworkWatch?()
        stopNetworkWatch = nil
        controller?.stop()
        controller = nil
        context = nil
    }

    // MARK: Views

    public func compactView(for activity: ActivityID, lane _: ActivityLane) -> AnyView? {
        guard activity.module == id else { return nil }
        switch activity.key {
        case WeatherActivity.conditions:
            guard let controller else { return nil }
            return AnyView(WeatherCompactView(controller: controller))
        case WeatherActivity.demo:
            // The suite's Debug demo activity (-RebrabNotchDemoActivity weather).
            return AnyView(Image(systemName: "cloud.sun").foregroundStyle(.white))
        default:
            return nil
        }
    }

    public func bannerView(for activity: ActivityID) -> AnyView? {
        guard activity.module == id, activity.key == WeatherActivity.alert, let controller else { return nil }
        return AnyView(WeatherBannerView(controller: controller))
    }

    /// The preview while the pointer rests on the ear (NS-SURF-018): the conditions, the place
    /// and today's range, drawn as the widget is, on its day or night sky.
    public func previewView(for activity: ActivityID) -> AnyView? {
        guard activity.module == id, [WeatherActivity.conditions, WeatherActivity.demo].contains(activity.key), let controller else { return nil }
        return AnyView(WeatherWidget(controller: controller, style: NotchTrayWidgetStyle(showsGradient: true, showsSimpleTitle: false, showsControls: false)))
    }

    /// The weather widget for a side of the tray's Widgets page.
    public var trayWidgets: [NotchTrayWidget] {
        guard let controller else { return [] }
        let weather = NotchTrayWidget(key: WeatherModule.weatherWidget, title: String(localized: "Weather"), systemImage: "cloud.sun") { style in
            AnyView(WeatherWidget(controller: controller, style: style))
        }
        return [weather]
    }

    /// What a profile's notch part may carry: the unit, what shows and the alerts, never a place
    /// or the local choice to post alerts to Notification Center.
    public static var profileKeys: [String] {
        WeatherSetting.allCases.filter { ![.home, .away, .activeSlot, .postsForecastNotifications].contains($0) }.map(\.rawValue)
    }

    /// The widget's key, as stored in the user's choice.
    public static let weatherWidget = "weather"

    public var trayPage: NotchTrayPage? {
        guard let controller else { return nil }
        return NotchTrayPage(id: id, title: String(localized: "Weather"), systemImage: "cloud.sun") {
            AnyView(WeatherTrayView(controller: controller))
        }
    }

    public func settingsView() -> AnyView? {
        guard let controller else { return nil }
        return AnyView(WeatherSettingsView(controller: controller))
    }

    // MARK: Waking and the network switch

    /// A wake reads an old report again. The network switch is watched through the context, which delivers a change made in
    /// another process (Settings › Privacy) too: off drops the request in flight and clears the ear, on reads at once.
    private func observe(_ context: NotchModuleContext) {
        let workspace = NSWorkspace.shared.notificationCenter
        observers = [
            (workspace, workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.controller?.didWake() }
            }),
        ]
        stopNetworkWatch = context.observeNetwork { [weak self] in self?.controller?.networkSwitchMayHaveChanged() }
    }
}
