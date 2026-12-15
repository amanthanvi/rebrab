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

    /// Requests authorization to allow user notifications for the app.
    func requestAuthorization() {
        Task {
            do {
                try await notificationCenter.requestAuthorization(options: [.badge, .alert, .sound])
            } catch {
                diagLog.error("Failed to request notification authorization: \(error)")
            }
            refreshAlertPermission()
        }
    }

    /// Schedules the delivery of a local notification.
    func addRequest(with identifier: UserNotificationIdentifier, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body

        let request = UNNotificationRequest(
            identifier: identifier.rawValue,
            content: content,
            trigger: nil
        )

        notificationCenter.add(request)
    }
}
