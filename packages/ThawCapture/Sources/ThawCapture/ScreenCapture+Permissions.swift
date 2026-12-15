//
//  ScreenCapture+Permissions.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import CoreGraphics
import MenuBarModel
import ScreenCaptureKit

public extension ScreenCapture {
    // MARK: Permissions

    /// logs: false reads without a log line, for a check that repeats (the app's watcher reads the preflight itself).
    static func checkPermissions(logs: Bool = true) -> Bool {
        // Status items have no windows or titles to probe; only preflight signals permission.
        // Keep permissionGranted as the tested decision point.
        let preflightResult = preflightScreenRecording()
        let result = permissionGranted(
            windowTitles: [],
            preflightResult: preflightResult
        )
        if logs { diagLog.debug("checkPermissions: CGPreflightScreenCaptureAccess()=\(preflightResult) → \(result)") }
        return result
    }

    /// An untitled window must not mask a later titled window proving access.
    internal static func permissionGranted(
        windowTitles: [String?],
        preflightResult: Bool
    ) -> Bool {
        preflightResult || windowTitles.contains { $0 != nil }
    }

    /// Cache the initial result; recomputeCachedScreenRecordingPermission refreshes it.
    static var hasCachedScreenRecordingPermission: Bool {
        if let result = cachedPermissionResult.withLock({ $0 }) {
            return result
        }
        return recomputeCachedScreenRecordingPermission()
    }

    @discardableResult
    static func recomputeCachedScreenRecordingPermission(logs: Bool = true) -> Bool {
        let result = checkPermissions(logs: logs)
        guard logs else {
            cachedPermissionResult.withLock { $0 = result }
            return result
        }
        diagLog.debug("recomputeCachedScreenRecordingPermission: computed fresh result = \(result) (wasCached=\(cachedPermissionResult.withLock { $0 != nil }))")
        cachedPermissionResult.withLock { $0 = result }
        return result
    }

    private static func setCachedPermissionResult(_ result: Bool?) {
        cachedPermissionResult.withLock { $0 = result }
    }

    /// ScreenCaptureKit can detect a System Settings grant without restarting the process.
    static func refreshPermissions() async -> Bool {
        let preflightResult = preflightScreenRecording()
        if preflightResult {
            setCachedPermissionResult(true)
            return true
        }
        // The probe is a ScreenCaptureKit call that can raise the prompt; refused, it reads as no grant.
        guard !CaptureRefusal.refuses("permission probe") else {
            setCachedPermissionResult(false)
            return false
        }

        do {
            _ = try await SCShareableContent.excludingDesktopWindows(
                false,
                onScreenWindowsOnly: true
            )
            setCachedPermissionResult(true)
            return true
        } catch {
            diagLog.debug("refreshPermissions: ScreenCaptureKit probe failed: \(error)")
            setCachedPermissionResult(false)
            return false
        }
    }

    static func restoreActivationPolicyAfterScreenCapturePrompt(
        currentPolicy: NSApplication.ActivationPolicy,
        setActivationPolicy: @escaping (NSApplication.ActivationPolicy) -> Bool,
        activate: () -> Void
    ) -> (() -> Void)? {
        guard currentPolicy != .regular else {
            activate()
            return nil
        }

        _ = setActivationPolicy(.regular)
        activate()

        return {
            _ = setActivationPolicy(currentPolicy)
        }
    }

    /// Complete exactly once with granted/prompted flags. CGRequestScreenCaptureAccess returns at once
    /// while its alert stays up, so an ungranted request always reports prompted: opening Settings here
    /// would put it behind the alert. When macOS answers without an alert, the next poll tick records a
    /// decline and permission surfaces offer Settings instead.
    /// On macOS 27 this registers the app; an extra SCShareableContent request would prompt again after Deny.
    @MainActor
    static func requestPermissions(
        completion: @escaping @MainActor @Sendable (Bool, Bool) -> Void = { _, _ in }
    ) {
        diagLog.debug("requestPermissions: requesting screen capture access")
        setCachedPermissionResult(nil)

        // Leave LSUIElement agent mode temporarily: prompts and Settings registration require a normal frontmost app.
        let restoreActivationPolicy = restoreActivationPolicyAfterScreenCapturePrompt(
            currentPolicy: NSApp.activationPolicy(),
            setActivationPolicy: { NSApp.setActivationPolicy($0) },
            activate: { NSApp.activate(ignoringOtherApps: true) }
        )

        let cgResult = CGRequestScreenCaptureAccess()
        setCachedPermissionResult(cgResult)
        diagLog.debug("requestPermissions: CGRequestScreenCaptureAccess()=\(cgResult)")

        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            restoreActivationPolicy?()
        }
        completion(cgResult, !cgResult)
    }
}
