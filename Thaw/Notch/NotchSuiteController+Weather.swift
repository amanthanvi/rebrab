//
//  NotchSuiteController+Weather.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchWeather

extension NotchSuiteController {
    /// No network requests or additional permissions. Only the active Weather
    /// instance can forward a forecast, while its own local switch is on.
    func connectForecastAlerts(_ module: WeatherModule, access: NotchModuleAccess) {
        guard let controller = module.controller, !TestHosting.isActive(environment: ProcessInfo.processInfo.environment) else { return }
        controller.onForecastNotification = { [weak self, weak controller] body in
            guard let self, let controller, access.isActive, isRunning, !isHoldingShows,
                  settings.isEnabled, settings.isModuleEnabled(WeatherModule.moduleID),
                  controller.settings.postsForecastNotifications,
                  NotchNetworkAccess.isAllowed(WeatherModule.moduleID, store: settings.store)
            else { return }
            appState?.userNotificationManager.postForecast(body)
        }
    }
}
