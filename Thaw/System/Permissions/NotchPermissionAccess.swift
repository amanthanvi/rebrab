//
//  NotchPermissionAccess.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import CoreBluetooth
import CoreLocation
import CoreServices
import EventKit
import IOKit.hid
import NotchCore
import ThawCapture

// MARK: - NotchPermissionKind

/// A kind of notch permission, one per Privacy row. Automation is one kind however many apps it
/// covers, because macOS asks for it once for each app.
nonisolated enum NotchPermissionKind: CaseIterable, Hashable, Sendable {
    case accessibility
    case screenRecording
    case automation
    case location
    case calendars
    case bluetooth
    case inputMonitoring
    case pasteboard

    /// Nil for the keys that aren't notch permissions.
    init?(_ key: AppPermissions.PermissionKey) {
        switch key {
        case .accessibility: self = .accessibility
        case .screenRecording: self = .screenRecording
        case .automation: self = .automation
        case .location: self = .location
        case .calendars: self = .calendars
        case .bluetooth: self = .bluetooth
        case .inputMonitoring: self = .inputMonitoring
        case .pasteboard: self = .pasteboard
        case .fullDiskAccess, .controlCenterAppList: return nil
        }
    }

    /// The permission to read, or nil for Automation, which has no answer without an app.
    var permission: NotchPermission? {
        switch self {
        case .accessibility: .accessibility
        case .screenRecording: .screenRecording
        case .automation: nil
        case .location: .location
        case .calendars: .calendars
        case .bluetooth: .bluetooth
        case .inputMonitoring: .inputMonitoring
        case .pasteboard: .pasteboard
        }
    }

    /// The name System Settings gives it.
    var title: String {
        switch self {
        case .accessibility: String(localized: "Accessibility")
        case .screenRecording: String(localized: "Screen Recording")
        case .automation: String(localized: "Automation")
        case .location: String(localized: "Location")
        case .calendars: String(localized: "Calendars")
        case .bluetooth: String(localized: "Bluetooth")
        case .inputMonitoring: String(localized: "Input Monitoring")
        case .pasteboard: String(localized: "Paste from Other Apps")
        }
    }

    /// What the notch does with it, in one sentence.
    var purpose: String {
        switch self {
        case .accessibility:
            String(localized: "Pastes a Clipboard History item into the app you were using.")
        case .screenRecording:
            String(localized: "Shows pictures of the items macOS folds under the notch, if already allowed.")
        case .automation:
            String(localized: "Controls Music and Spotify from the notch.")
        case .location:
            String(localized: "Finds the weather where you are.")
        case .calendars:
            String(localized: "Shows your next events and their Join links in the notch.")
        case .bluetooth:
            String(localized: "Shows when your AirPods, Beats or other Bluetooth devices connect or disconnect.")
        case .inputMonitoring:
            String(localized: "Sees the volume and brightness keys, so the notch can show its own HUD.")
        case .pasteboard:
            String(localized: "Lets Clipboard History read what you copy in other apps.")
        }
    }

    /// Its page in Privacy & Security. Each anchor is one System Settings lists on macOS 27.2.
    var settingsURL: URL? {
        let anchor = switch self {
        case .accessibility: "Privacy_Accessibility"
        case .screenRecording: "Privacy_ScreenCapture"
        case .automation: "Privacy_Automation"
        case .location: "Privacy_LocationServices"
        case .calendars: "Privacy_Calendars"
        case .bluetooth: "Privacy_Bluetooth"
        case .inputMonitoring: "Privacy_ListenEvent"
        case .pasteboard: "Privacy_Pasteboard"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")
    }
}

// MARK: - NotchPermissionAccess

/// Reads and asks for the permissions notch modules declare (ADR 0016 §3). Reading never prompts,
/// so Privacy, which may run in the settings process, only reads. Only modules ask, from a user
/// action or when a feature that needs the permission is switched on.
enum NotchPermissionAccess {
    /// How long a request waits for an answer before it reports no grant.
    static let answerTimeout: Duration = .seconds(60)

    /// Where the permission stands. Never prompts. Automation asks the system about one app, so it
    /// is unknown while that app isn't running.
    static func status(_ permission: NotchPermission) -> NotchPermissionStatus {
        switch permission {
        case .accessibility:
            status(granted: AXHelpers.isProcessTrusted())
        case .screenRecording:
            status(granted: ScreenCapture.checkPermissions())
        case let .automation(bundleIdentifier):
            status(automation: automationAnswer(bundleIdentifier, askUserIfNeeded: false))
        case .location:
            status(location: locationReader.authorizationStatus)
        case .calendars:
            status(calendars: EKEventStore.authorizationStatus(for: .event))
        case .bluetooth:
            status(bluetooth: CBManager.authorization)
        case .inputMonitoring:
            status(inputMonitoring: IOHIDCheckAccess(kIOHIDRequestTypeListenEvent))
        case .pasteboard:
            status(pasteboard: NSPasteboard.general.accessBehavior)
        }
    }

    /// Whether a notch permission key is granted. Automation is never granted as a whole.
    static func isGranted(_ key: AppPermissions.PermissionKey) -> Bool {
        guard let permission = NotchPermissionKind(key)?.permission else { return false }
        return status(permission) == .granted
    }

    /// Asks for the permission and reports whether it is granted. Call it only from a user action or
    /// when a module that needs it is switched on. Each wait ends after `answerTimeout`, reporting
    /// no grant; a late answer still lands in System Settings.
    ///
    /// - Parameter screenRecording: The app's Screen Recording permission, so its rows follow the
    ///   request. Without it the request goes to ScreenCapture directly.
    static func request(
        _ permission: NotchPermission,
        screenRecording: ScreenRecordingPermission? = nil
    ) async -> Bool {
        if status(permission) == .granted { return true }
        switch permission {
        case .accessibility:
            // Onboarding owns this prompt; the notch only reads it.
            return false
        case .screenRecording:
            return await requestScreenRecording(through: screenRecording)
        case let .automation(bundleIdentifier):
            // The call blocks until the person answers, so it runs off the main thread.
            let answer = await bounded(fallback: OSStatus(procNotFound)) {
                automationAnswer(bundleIdentifier, askUserIfNeeded: true)
            }
            return status(automation: answer) == .granted
        case .location:
            return await LocationAuthorizationRequest().run(timeout: answerTimeout)
        case .calendars:
            return await bounded(fallback: false) {
                (try? await EKEventStore().requestFullAccessToEvents()) ?? false
            }
        case .bluetooth:
            return await BluetoothAuthorizationRequest().run(timeout: answerTimeout)
        case .inputMonitoring:
            return await bounded(fallback: false) {
                IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
            }
        case .pasteboard:
            // macOS shows no prompt for this one; only System Settings can set it to Allow.
            if let url = NotchPermissionKind.pasteboard.settingsURL {
                NSWorkspace.shared.open(url)
            }
            return false
        }
    }

    // MARK: Mapping

    /// Accessibility and Screen Recording report only granted or not, so not granted reads as not
    /// asked: asking again is harmless, and macOS shows no second prompt.
    nonisolated static func status(granted: Bool) -> NotchPermissionStatus {
        granted ? .granted : .notAsked
    }

    nonisolated static func status(location: CLAuthorizationStatus) -> NotchPermissionStatus {
        switch location {
        case .notDetermined: .notAsked
        case .restricted, .denied: .denied
        // On macOS a When In Use grant reads as authorizedAlways.
        case .authorizedAlways: .granted
        @unknown default: .unknown
        }
    }

    /// Write-only access returns no events, so it counts as denied.
    nonisolated static func status(calendars: EKAuthorizationStatus) -> NotchPermissionStatus {
        switch calendars {
        case .notDetermined: .notAsked
        case .fullAccess: .granted
        case .restricted, .denied, .writeOnly: .denied
        @unknown default: .unknown
        }
    }

    nonisolated static func status(bluetooth: CBManagerAuthorization) -> NotchPermissionStatus {
        switch bluetooth {
        case .notDetermined: .notAsked
        case .allowedAlways: .granted
        case .restricted, .denied: .denied
        @unknown default: .unknown
        }
    }

    /// IOKit's unknown means the person hasn't been asked yet.
    nonisolated static func status(inputMonitoring: IOHIDAccessType) -> NotchPermissionStatus {
        if inputMonitoring == kIOHIDAccessTypeGranted { return .granted }
        if inputMonitoring == kIOHIDAccessTypeDenied { return .denied }
        if inputMonitoring == kIOHIDAccessTypeUnknown { return .notAsked }
        return .unknown
    }

    /// Only Allow counts. Ask and the default (never alerted) both still need System Settings.
    nonisolated static func status(pasteboard: NSPasteboard.AccessBehavior) -> NotchPermissionStatus {
        switch pasteboard {
        case .alwaysAllow: .granted
        case .alwaysDeny: .denied
        case .default, .ask: .notAsked
        @unknown default: .unknown
        }
    }

    /// The answer of AEDeterminePermissionToAutomateTarget. A target that isn't running, or any
    /// other error, says nothing about the grant.
    nonisolated static func status(automation answer: OSStatus) -> NotchPermissionStatus {
        switch answer {
        case noErr: .granted
        case OSStatus(errAEEventNotPermitted): .denied
        case OSStatus(errAEEventWouldRequireUserConsent): .notAsked
        default: .unknown
        }
    }

    // MARK: System calls

    /// Read for status only; it never asks and has no delegate.
    private static let locationReader = CLLocationManager()

    /// Asks about every event to the app, so one grant covers whatever the module sends it.
    private nonisolated static func automationAnswer(_ bundleIdentifier: String, askUserIfNeeded: Bool) -> OSStatus {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleIdentifier)
        return withExtendedLifetime(target) {
            guard let address = target.aeDesc else { return OSStatus(procNotFound) }
            return AEDeterminePermissionToAutomateTarget(
                address,
                AEEventClass(typeWildCard),
                AEEventID(typeWildCard),
                askUserIfNeeded
            )
        }
    }

    /// Through the app's permission when given, so Privacy and onboarding see the request.
    private static func requestScreenRecording(through permission: ScreenRecordingPermission?) async -> Bool {
        guard let permission else {
            return await withCheckedContinuation { continuation in
                ScreenCapture.requestPermissions { granted, _ in continuation.resume(returning: granted) }
            }
        }
        // The system call answers before performRequest returns, so the grant is already stored.
        permission.performRequest()
        return permission.hasPermission
    }

    /// Runs operation off the main thread and waits at most `answerTimeout` for it. After a
    /// timeout the operation keeps running and its answer is dropped.
    private static func bounded<Value: Sendable>(
        fallback: Value,
        _ operation: @escaping @Sendable () async -> Value
    ) async -> Value {
        let wait = AnswerWait<Value>()
        return await wait.value(timeout: answerTimeout, fallback: fallback) {
            Task.detached {
                let value = await operation()
                await wait.finish(value)
            }
        }
    }
}

// MARK: - AnswerWait

/// One answer from a system callback, or the fallback after a timeout or cancellation, whichever
/// comes first. Later answers are dropped.
private final class AnswerWait<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, Never>?
    private var timeout: Task<Void, Never>?

    /// Calls start once waiting has begun, so a callback that answers at once isn't missed.
    func value(timeout duration: Duration, fallback: Value, start: () -> Void) async -> Value {
        // A cancelled caller never starts the prompt.
        guard !Task.isCancelled else { return fallback }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                timeout = Task { [weak self] in
                    try? await Task.sleep(for: duration)
                    guard !Task.isCancelled else { return }
                    self?.finish(fallback)
                }
                start()
            }
        } onCancel: {
            Task { @MainActor in self.finish(fallback) }
        }
    }

    func finish(_ value: Value) {
        timeout?.cancel()
        timeout = nil
        continuation?.resume(returning: value)
        continuation = nil
    }
}

// MARK: - Location

/// Asks for When In Use location access and waits for the answer. The caller holds it until then,
/// which keeps the manager and its delegate alive.
private final class LocationAuthorizationRequest: NSObject, @preconcurrency CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private let answer = AnswerWait<Bool>()

    func run(timeout: Duration) async -> Bool {
        guard manager.authorizationStatus == .notDetermined else {
            return NotchPermissionAccess.status(location: manager.authorizationStatus) == .granted
        }
        let granted = await answer.value(timeout: timeout, fallback: false) {
            manager.delegate = self
            manager.requestWhenInUseAuthorization()
        }
        manager.delegate = nil
        return granted
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        // Setting the delegate reports the current status at once; only an answer ends the wait.
        guard status != .notDetermined else { return }
        answer.finish(NotchPermissionAccess.status(location: status) == .granted)
    }
}

// MARK: - Bluetooth

/// Creating a central manager is what asks for Bluetooth. This one lives only until the answer
/// arrives, so the app keeps no Bluetooth session open.
private final class BluetoothAuthorizationRequest: NSObject, @preconcurrency CBCentralManagerDelegate {
    private var central: CBCentralManager?
    private let answer = AnswerWait<Bool>()

    func run(timeout: Duration) async -> Bool {
        guard CBManager.authorization == .notDetermined else {
            return NotchPermissionAccess.status(bluetooth: CBManager.authorization) == .granted
        }
        let granted = await answer.value(timeout: timeout, fallback: false) {
            // No alert about Bluetooth being off: the request is about permission only.
            central = CBCentralManager(
                delegate: self,
                queue: nil,
                options: [CBCentralManagerOptionShowPowerAlertKey: false]
            )
        }
        central?.delegate = nil
        central = nil
        return granted
    }

    func centralManagerDidUpdateState(_: CBCentralManager) {
        let authorization = CBManager.authorization
        guard authorization != .notDetermined else { return }
        answer.finish(NotchPermissionAccess.status(bluetooth: authorization) == .granted)
    }
}
