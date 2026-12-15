//
//  ApplicationMenuFrameSettle.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics

/// Waits out an app switch's menu layout: right after the switch the application menu frame can
/// still be the outgoing app's, so it is read 100 ms apart until three reads after a change agree,
/// at most ten reads. The appearance overlay and the notch's left ear and Floating Capsule share
/// it (ADR 0016 §1). The overlay reads another display once (`readsOnce`); the notch settles
/// every display, since each display's bar shows the app in front.
nonisolated struct ApplicationMenuFrameSettle: Equatable {
    static let maximumReads = 10
    static let agreeingReads = 3
    static let interval = Duration.milliseconds(100)

    /// What one read told the settle.
    enum Step: Equatable {
        /// A frame unlike the last one; the wait for agreement starts again.
        case changed(CGRect)
        /// Nothing new: the same frame not yet agreed enough times, or no frame at all.
        case unchanged
        /// The frame agreed enough times.
        case settled(CGRect)
    }

    private(set) var candidate: CGRect?
    private(set) var agreeing = 0

    mutating func observe(_ read: CGRect?) -> Step {
        guard let read else { return .unchanged }
        guard read == candidate else {
            candidate = read
            agreeing = 0
            return .changed(read)
        }
        agreeing += 1
        return agreeing >= Self.agreeingReads ? .settled(read) : .unchanged
    }

    /// Runs a settle: `read` reads the live frame, `onChange` hears each new frame as it is read.
    /// Returns the settled frame; with `readsOnce` (a display whose bar doesn't reflow on a
    /// switch), the first frame read. Nil when it never settled, or was cancelled, which callers
    /// must treat as unknown.
    @MainActor
    static func run(
        readsOnce: Bool,
        read: () -> CGRect?,
        onChange: (CGRect) -> Void = { _ in },
        sleep: (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) async -> CGRect? {
        var settle = Self()
        for _ in 0 ..< maximumReads {
            guard !Task.isCancelled else { return nil }
            switch settle.observe(read()) {
            case let .settled(frame):
                return frame
            case let .changed(frame):
                onChange(frame)
            case .unchanged:
                break
            }
            if readsOnce {
                return settle.candidate
            }
            await sleep(interval)
        }
        return nil
    }
}
