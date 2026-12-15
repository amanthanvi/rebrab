//
//  NativeOverflowSignals+Testing.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarModel
@testable import Thaw

extension NativeOverflowSignals {
    /// Runs operation with the probe seam answering probe, each memo stamped as walked just now, and lastStampedRead
    /// answering lastRead (no read unless given), so no hosted test reads the live store's cache (#306).
    @MainActor
    static func withProbe<R>(
        _ probe: @escaping @MainActor @Sendable (CGDirectDisplayID) -> NativeOverflowReading?,
        lastRead: @escaping @MainActor @Sendable () -> StampedRead? = { nil },
        operation: () throws -> R
    ) rethrows -> R {
        try $lastStampedRead.withValue(lastRead) {
            try $probe.withValue({ display in probe(display).map { ($0, .now) } }, operation: operation)
        }
    }

    /// withProbe(_:lastRead:operation:) for an async operation.
    @MainActor
    static func withProbe<R>(
        _ probe: @escaping @MainActor @Sendable (CGDirectDisplayID) -> NativeOverflowReading?,
        lastRead: @escaping @MainActor @Sendable () -> StampedRead? = { nil },
        operation: () async throws -> R
    ) async rethrows -> R {
        try await $lastStampedRead.withValue(lastRead) {
            try await $probe.withValue({ display in probe(display).map { ($0, .now) } }, operation: operation)
        }
    }
}
