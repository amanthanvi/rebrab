//
//  Bridging+CaptureFailure.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

public extension Bridging {
    /// Told of each failed ScreenCaptureKit call here. The app sets it to ThawCapture's check for the person's refusal of
    /// Screen Recording (ONB-016), which this package can't reach.
    nonisolated(unsafe) static var onCaptureFailure: (@Sendable (any Error) -> Void)?

    /// Logs a failed ScreenCaptureKit call and tells onCaptureFailure.
    internal static func captureFailed(_ error: any Error, _ context: String) {
        captureFailureLog.error("\(context): \(error)")
        onCaptureFailure?(error)
    }

    private static let captureFailureLog = DiagLog(category: "Bridging")
}
