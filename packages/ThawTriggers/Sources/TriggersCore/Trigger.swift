//
//  Trigger.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// A menu bar item one trigger shows, by the identifier rebrab://list-items gives it.
public struct ItemTarget: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// What a trigger does while its condition holds.
public enum TriggerAction: Codable, Equatable, Sendable {
    /// Keeps the hidden section open.
    case showHiddenSection
    /// Shows every menu bar item of an app.
    case showApp(bundleID: String, name: String)
    /// Shows chosen items.
    case showItems([ItemTarget])
    /// Switches to a profile, and optionally back to the one before once the condition ends.
    case switchProfile(profileID: UUID, name: String, restorePrevious: Bool)

    var isValid: Bool {
        switch self {
        case .showHiddenSection: true
        case let .showApp(bundleID, name): !bundleID.isEmpty && !name.isEmpty
        case let .showItems(targets):
            !targets.isEmpty && targets.allSatisfy { !$0.id.isEmpty && !$0.name.isEmpty } && Set(targets.map(\.id)).count == targets.count
        case let .switchProfile(_, name, _): !name.isEmpty
        }
    }

    var profileSwitch: (id: UUID, restorePrevious: Bool)? {
        if case let .switchProfile(id, _, restore) = self { return (id, restore) }
        return nil
    }
}

/// How long what a trigger shows stays shown. It applies to items and the hidden section, not to a profile switch,
/// which has its own "switch back when the condition ends".
public enum RevealDuration: Codable, Equatable, Sendable {
    /// Until the condition stops holding.
    case untilClears
    /// For this many seconds after the trigger acts, whether or not the condition still holds.
    case forTime(seconds: Double)
    /// Until the trigger is switched off, changed or removed, even after the condition stops holding.
    case forever

    public static let secondsRange: ClosedRange<Double> = 1 ... 3600

    var isValid: Bool {
        if case let .forTime(seconds) = self { return Self.secondsRange.contains(seconds) }
        return true
    }
}

/// One rule: when the condition holds, do the actions. A trigger higher in the list wins a conflict
/// over which profile applies.
public struct Trigger: Codable, Equatable, Identifiable, Sendable {
    public static let maximumDelay: Double = 300
    public static let maximumCooldown: Double = 3600

    public var id: UUID
    /// A name of the user's own; empty uses a description of the condition.
    public var name: String
    public var isEnabled: Bool
    public var condition: Condition
    public var actions: [TriggerAction]
    /// Seconds the condition has to keep holding before the actions apply. Even at 0 a condition
    /// has to hold a moment, so one that flickers does nothing.
    public var delaySeconds: Double
    public var revealDuration: RevealDuration
    /// The least time between one start and the next, so a condition that keeps coming and going can't
    /// open a section again and again. 0 for no limit.
    public var cooldownSeconds: Double

    public init(
        id: UUID = UUID(),
        name: String = "",
        isEnabled: Bool = true,
        condition: Condition,
        actions: [TriggerAction],
        delaySeconds: Double = 0,
        revealDuration: RevealDuration = .untilClears,
        cooldownSeconds: Double = 0
    ) {
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
        self.condition = condition
        self.actions = actions
        self.delaySeconds = delaySeconds
        self.revealDuration = revealDuration
        self.cooldownSeconds = cooldownSeconds
    }

    /// Triggers saved before reveal duration and cooldown existed read as until-the-condition-clears and no cooldown.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            id: container.decode(UUID.self, forKey: .id),
            name: container.decode(String.self, forKey: .name),
            isEnabled: container.decode(Bool.self, forKey: .isEnabled),
            condition: container.decode(Condition.self, forKey: .condition),
            actions: container.decode([TriggerAction].self, forKey: .actions),
            delaySeconds: container.decode(Double.self, forKey: .delaySeconds),
            revealDuration: container.decodeIfPresent(RevealDuration.self, forKey: .revealDuration) ?? .untilClears,
            cooldownSeconds: container.decodeIfPresent(Double.self, forKey: .cooldownSeconds) ?? 0
        )
    }

    public var isValid: Bool {
        condition.isValid && !actions.isEmpty && actions.allSatisfy(\.isValid)
            && (0 ... Self.maximumDelay).contains(delaySeconds)
            && revealDuration.isValid && (0 ... Self.maximumCooldown).contains(cooldownSeconds)
            && actions.compactMap(\.profileSwitch).count <= 1
    }

    /// The permissions this trigger can't work without.
    public var requiredPermissions: Set<TriggerPermission> {
        condition.requiredPermissions
    }

    /// Whether the trigger shows items or the hidden section, which is what reveal duration is about.
    public var holdsItems: Bool {
        actions.contains { action in
            if case .switchProfile = action { return false }
            return true
        }
    }

    var profileSwitch: (id: UUID, restorePrevious: Bool)? {
        actions.lazy.compactMap(\.profileSwitch).first
    }
}
