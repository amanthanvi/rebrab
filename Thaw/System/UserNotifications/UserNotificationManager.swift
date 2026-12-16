//
//  UserNotificationManager.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import UserNotifications

@MainActor
final class UserNotificationManager {
    private let diagLog = DiagLog(category: "UserNotificationManager")
    private var activationTask: Task<Void, Never>?

    let permission = NotificationPermission()

    var notificationCenter: UNUserNotificationCenter {
        .current()
    }

    func performSetup() {
        permission.request = { [weak self] in self?.requestAuthorization() }
        refreshAlertPermission()
        activationTask?.cancel()
        activationTask = NotificationCenter.default.eventsTask(named: NSApplication.didBecomeActiveNotification) { [weak self] in
            self?.refreshAlertPermission()
        }
    }

    private func refreshAlertPermission() {
        Task {
            let settings = await notificationCenter.notificationSettings()
            permission.update(NotificationAuthorization(status: settings.authorizationStatus, alertSetting: settings.alertSetting))
        }
    }

    /// Privacy requests permission alone. A shortcut waits for the answer before posting its first notification.
    private func requestAuthorization(thenDeliver request: UNNotificationRequest? = nil) {
        Task {
            do {
                let granted = try await notificationCenter.requestAuthorization(options: [.badge, .alert, .sound])
                if granted, let request, Defaults.bool(forKey: .showNotifications) {
                    try await notificationCenter.add(request)
                }
            } catch {
                diagLog.error("Notification authorization or delivery failed: \(DiagnosticLogger.errorCode(error))")
            }
            refreshAlertPermission()
        }
    }

    /// A muted shortcut must not trigger the system's permission prompt.
    func addRequest(with identifier: UserNotificationIdentifier, title: String, body: String) {
        guard let request = Self.request(with: identifier, title: title, body: body) else { return }
        requestAuthorization(thenDeliver: request)
    }

    /// Weather never asks for permission from a background refresh. macOS checks
    /// authorization again when accepting the immediate request.
    func postForecast(_ details: String) {
        guard let request = Self.forecastRequest(details, authorization: permission.authorization) else { return }
        notificationCenter.add(request) { [weak self] error in
            guard error != nil else { return }
            Task { @MainActor in self?.refreshAlertPermission() }
        }
    }

    static func forecastRequest(_ details: String, authorization: NotificationAuthorization) -> UNNotificationRequest? {
        guard authorization == .allowed else { return nil }
        return request(with: .forecast, title: String(localized: "Weather"), body: details)
    }

    /// Read the preference directly because the Settings process may have written it before the host reloads its models.
    static func request(with identifier: UserNotificationIdentifier, title: String, body: String) -> UNNotificationRequest? {
        guard Defaults.bool(forKey: .showNotifications) else { return nil }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body

        return UNNotificationRequest(
            identifier: identifier.rawValue,
            content: content,
            trigger: nil
        )
    }
}
