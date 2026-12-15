//
//  Activity.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// A notch module's stable identifier, such as "nowPlaying". Stored in defaults keys
/// and safe-mode markers, so it never changes once shipped.
public struct ModuleID: RawRepresentable, Hashable, Codable, Sendable, Comparable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        self.init(rawValue: value)
    }

    public var description: String {
        rawValue
    }

    public static func < (lhs: ModuleID, rhs: ModuleID) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// One activity's identity: the module that owns it plus a key the module chooses.
public struct ActivityID: Hashable, Codable, Sendable, Comparable, CustomStringConvertible {
    public let module: ModuleID
    public let key: String

    public init(module: ModuleID, key: String) {
        self.module = module
        self.key = key
    }

    public var description: String {
        "\(module.rawValue)/\(key)"
    }

    public static func < (lhs: ActivityID, rhs: ActivityID) -> Bool {
        (lhs.module.rawValue, lhs.key) < (rhs.module.rawValue, rhs.key)
    }
}

/// Where on a Surface an activity draws.
public enum ActivityLane: String, Codable, Sendable, CaseIterable {
    /// The left ear of the notch, drawn only while the app's menus leave room.
    case leading
    /// The right ear of the notch, which the suite reserves.
    case trailing
    /// Banners and HUDs, which drop below the bar.
    case overlay
    /// The Floating Capsule's pill.
    case center
}

/// How hard an activity asks for attention.
public enum InterruptionLevel: Int, Codable, Sendable, CaseIterable, Comparable {
    case passive
    case active
    /// The only level shown while "Quiet the notch" is on.
    case critical

    public static func < (lhs: InterruptionLevel, rhs: InterruptionLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Whether an activity shares its Surface.
public enum ActivityCoexistence: String, Codable, Sendable {
    /// Shares lanes up to their capacity.
    case cooperative
    /// Keeps its lane to itself once placed, and needs it empty to be placed.
    case exclusiveLane
    /// Keeps the whole Surface to itself once placed, and needs it empty to be placed.
    case exclusiveSurface
}

/// Content with a priority that asks for a Surface. The owning module renders it from
/// its content key; the shell never looks inside.
public struct Activity: Hashable, Codable, Sendable, Identifiable {
    public var id: ActivityID
    /// Higher wins within the user's module order.
    public var priority: Int
    public var interruption: InterruptionLevel
    /// The lanes the activity accepts, best first. Empty means the trailing ear.
    public var lanes: [ActivityLane]
    public var coexistence: ActivityCoexistence
    public var createdAt: Date
    /// When the activity ends on its own, or nil to last until ended.
    public var expiresAt: Date?
    /// Set only for a HUD (S10): the one Surface it draws on, in that Surface's overlay lane. A HUD
    /// sits above module order and above Quiet the notch, and is never placed anywhere else.
    /// Only the modules `ArbitrationInputs.hudModules` names may publish one.
    public var hudSurface: String?

    /// Whether this is a HUD.
    public var isHUD: Bool {
        hudSurface != nil
    }

    public init(
        id: ActivityID,
        priority: Int = 0,
        interruption: InterruptionLevel = .active,
        lanes: [ActivityLane] = [.trailing],
        coexistence: ActivityCoexistence = .cooperative,
        createdAt: Date,
        expiresAt: Date? = nil,
        hudSurface: String? = nil
    ) {
        self.id = id
        self.priority = priority
        self.interruption = interruption
        self.lanes = lanes
        self.coexistence = coexistence
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.hudSurface = hudSurface
    }
}

/// The kind of Surface the arbiter places activities on.
public enum SurfaceKind: String, Codable, Sendable {
    case notchIsland
    case floatingCapsule
}

/// A Surface and how many activities each lane holds.
public struct SurfaceSlots: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    public var kind: SurfaceKind
    public var capacities: [ActivityLane: Int]

    public init(id: String, kind: SurfaceKind, capacities: [ActivityLane: Int]) {
        self.id = id
        self.kind = kind
        self.capacities = capacities
    }

    /// The notch: one activity per ear and one banner.
    public static func notch(id: String, leadingEarAvailable: Bool) -> SurfaceSlots {
        SurfaceSlots(
            id: id,
            kind: .notchIsland,
            capacities: [.leading: leadingEarAvailable ? 1 : 0, .trailing: 1, .overlay: 1]
        )
    }

    /// The Capsule: one pill and one banner.
    public static func capsule(id: String) -> SurfaceSlots {
        SurfaceSlots(id: id, kind: .floatingCapsule, capacities: [.center: 1, .overlay: 1])
    }

    public func capacity(for lane: ActivityLane) -> Int {
        max(0, capacities[lane] ?? 0)
    }
}
