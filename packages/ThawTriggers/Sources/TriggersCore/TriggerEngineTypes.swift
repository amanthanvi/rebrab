//
//  TriggerEngineTypes.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation

/// The identity of one apply and the winning condition that initiated it.
public struct TriggerProfileRequest: Equatable, Sendable {
    public let profileID: UUID
    public let requestID: UUID
    public let episodeGeneration: UUID
    /// The switch being undone. A fresh activation or the explicit All Off choice has none.
    public let restoringRequest: UUID?
}

/// What the engine asks of Rebrab, as closures so tests see each request.
public struct TriggerOutputs: Sendable {
    public var holdItem: @MainActor (String) -> Void
    public var releaseItem: @MainActor (String) -> Void
    public var holdHiddenSection: @MainActor () -> Void
    public var releaseHiddenSection: @MainActor () -> Void
    public var applyProfile: @MainActor (TriggerProfileRequest) -> Void
    /// The identifiers of the menu bar items an app has right now.
    public var itemIDs: @MainActor (_ bundleID: String) -> [String]

    public init(
        holdItem: @escaping @MainActor (String) -> Void,
        releaseItem: @escaping @MainActor (String) -> Void,
        holdHiddenSection: @escaping @MainActor () -> Void,
        releaseHiddenSection: @escaping @MainActor () -> Void,
        applyProfile: @escaping @MainActor (TriggerProfileRequest) -> Void,
        itemIDs: @escaping @MainActor (String) -> [String]
    ) {
        self.holdItem = holdItem
        self.releaseItem = releaseItem
        self.holdHiddenSection = holdHiddenSection
        self.releaseHiddenSection = releaseHiddenSection
        self.applyProfile = applyProfile
        self.itemIDs = itemIDs
    }
}

/// Runs something later and returns how to cancel it. Tests replace it with a clock they move by hand.
public struct TriggerClock: Sendable {
    public var after: @MainActor (_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> @MainActor () -> Void
    /// The time now, for what is measured from one moment to a later one, such as a cooldown.
    public var now: @MainActor () -> Date
    /// System-wide elapsed nanoseconds, including sleep. Hold deadlines use the same origin in both processes.
    public var continuousNanoseconds: @MainActor () -> UInt64

    public init(
        now: @escaping @MainActor () -> Date = { .now },
        continuousNanoseconds: @escaping @MainActor () -> UInt64 = {
            var scale = mach_timebase_info_data_t()
            guard mach_timebase_info(&scale) == KERN_SUCCESS, scale.denom > 0 else { return .max }
            return UInt64(clamping: UInt128(mach_continuous_time()) * UInt128(scale.numer) / UInt128(scale.denom))
        },
        after: @escaping @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> @MainActor () -> Void
    ) {
        self.after = after
        self.now = now
        self.continuousNanoseconds = continuousNanoseconds
    }

    public static let live = TriggerClock { seconds, action in
        let task = Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            action()
        }
        return { task.cancel() }
    }
}

public enum TriggerStatus: Equatable, Sendable {
    case disabled
    case needsPermission(TriggerPermission, PermissionState)
    /// The condition doesn't hold, or can't be read yet.
    case notMet
    case unknown
    /// The condition's script couldn't run or kept failing, so the trigger can't tell.
    case scriptFailed
    /// The condition holds and the trigger is about to act, or is waiting out its delay.
    case starting
    /// The condition holds, but the trigger acted less than its cooldown ago, so it waits.
    case coolingDown
    case active
    /// Active, but you switched profile yourself, so the profile is left alone until the condition changes.
    case yieldedToYou
    /// The condition has stopped holding, but what the trigger shows stays shown for the time it was given.
    case holding
    /// Every trigger is switched off from the top of the window.
    case allOff
}

/// A profile a trigger switched to, kept so it can be switched back, even after the module restarts.
public struct TriggerProfileSession: Codable, Equatable, Sendable {
    public var owner: UUID
    public var applied: UUID
    public var restoreTo: UUID?
    public var restores: Bool
    /// You switched profile yourself while the trigger's condition held.
    public var overridden = false
    /// When a stop asked Rebrab to switch back. Kept so a start soon after can try again if Rebrab quit first.
    public var restoreRequestedAt: Date?
    /// A partial apply owns its settings for restore, but has no active profile to show.
    public var settingsOnly: Bool?
    /// Only active in a synchronized engine. Never used to adopt a saved session.
    var confirmingRequest: UUID?

    public init(owner: UUID, applied: UUID, restoreTo: UUID?, restores: Bool, overridden: Bool = false, restoreRequestedAt: Date? = nil) {
        self.owner = owner
        self.applied = applied
        self.restoreTo = restoreTo
        self.restores = restores
        self.overridden = overridden
        self.restoreRequestedAt = restoreRequestedAt
    }
}
