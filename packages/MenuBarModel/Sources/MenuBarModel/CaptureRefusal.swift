//
//  CaptureRefusal.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import os.lock

/// A testing switch that refuses every screen capture as if Screen Recording were missing, so a live check can reveal
/// items without starting ScreenCaptureKit, which can raise macOS's capture prompts.
///
/// The app turns it on once at launch for `-RebrabNoItemCaptureForTesting YES`, which only Debug builds read. It is
/// checked at the lowest points a capture passes: ThawCapture's capture ticket, its shareable-content fetch and its
/// permission probe, and Bridging's two window-image captures. A refused capture returns no image, as without the
/// grant, so callers fall back as they already do.
public enum CaptureRefusal {
    private static let diagLog = DiagLog(category: "CaptureRefusal")

    private struct State {
        var isOn = false
        var refused = 0
        /// When the count was last logged.
        var lastLogged: ContinuousClock.Instant?
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    /// Set by tests to turn the refusal on or off for one task, leaving the process's switch alone.
    @TaskLocal public static var overrideForTesting: Bool?

    /// Whether captures are refused now.
    public static var isOn: Bool {
        overrideForTesting ?? state.withLock { $0.isOn }
    }

    /// How many captures have been refused.
    public static var refusedCount: Int {
        state.withLock { $0.refused }
    }

    /// Turns the refusal on for the rest of the process. It is turned on before the diagnostic file opens, where a line
    /// would be lost, so announceIfOn() says so once the file is open.
    public static func turnOn() {
        state.withLock { $0.isOn = true }
    }

    /// Logs that captures are refused, if they are: call once the diagnostic file is open. Returns whether it logged.
    @discardableResult
    public static func announceIfOn() -> Bool {
        guard isOn else { return false }
        diagLog.info("Captures are refused for testing (-RebrabNoItemCaptureForTesting): every capture returns no image")
        return true
    }

    /// Whether the capture at site is refused. Each refusal is counted, and the running count is logged, not once per
    /// refusal: see logsCount(_:sinceLastLine:).
    public static func refuses(_ site: StaticString) -> Bool {
        guard isOn else { return false }
        let now = ContinuousClock.now
        let (count, logs) = state.withLock { state in
            state.refused += 1
            let logs = logsCount(state.refused, sinceLastLine: state.lastLogged.map { now - $0 })
            if logs { state.lastLogged = now }
            return (state.refused, logs)
        }
        if logs {
            diagLog.info("Captures refused for testing: \(count) so far (latest: \(site))")
        }
        return true
    }

    /// Whether the running count is logged at count: at 1 and each power of ten, and otherwise when a second or more has
    /// passed since the last count line, so at most once a second and each check a second or more apart sees the count
    /// rise. sinceLastLine is nil before the first line.
    static func logsCount(_ count: Int, sinceLastLine: Duration?) -> Bool {
        var power = 1
        while power < count {
            power *= 10
        }
        guard power != count else { return true }
        guard let sinceLastLine else { return true }
        return sinceLastLine >= .seconds(1)
    }
}
