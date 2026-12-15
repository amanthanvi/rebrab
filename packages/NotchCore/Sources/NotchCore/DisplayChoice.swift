//
//  DisplayChoice.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

/// Which displays the Island draws on (NS-SURF-011). Stored by raw value; never rename one.
public enum NotchDisplayChoice: String, CaseIterable, Sendable {
    /// The display with the notch, and nothing anywhere else.
    case notchOnly
    /// The display with the notch; without one, the main display's Floating Capsule.
    case preferNotch
    /// Every display with a notch.
    case everyNotch
    /// Every display: the notch where there is one, the Floating Capsule elsewhere.
    case every
    /// Only the display whose menu bar is active, following it as it moves.
    case followActive

    public static let `default` = NotchDisplayChoice.preferNotch
}

/// A display the choice picks from, named by its machine-local identity (ADR 0009), never by
/// a hardware hash that would follow it to another Mac.
public struct DisplayCandidate: Hashable, Sendable {
    public var identity: String
    public var hasNotch: Bool
    public var isMain: Bool

    public init(identity: String, hasNotch: Bool, isMain: Bool) {
        self.identity = identity
        self.hasNotch = hasNotch
        self.isMain = isMain
    }
}

public extension NotchDisplayChoice {
    /// The identities of the displays to draw on. A display without a notch gets the Floating
    /// Capsule only while `showsWithoutNotch` (NS-CAP-002) is on. With several notched displays,
    /// "the" notch display is the main one if it has a notch, else the first.
    func displays(
        among candidates: [DisplayCandidate],
        active: String?,
        showsWithoutNotch: Bool
    ) -> [String] {
        let notched = candidates.filter(\.hasNotch)
        let primaryNotch = notched.first(where: \.isMain) ?? notched.first
        let main = candidates.first(where: \.isMain) ?? candidates.first
        let allowed: (DisplayCandidate) -> Bool = { $0.hasNotch || showsWithoutNotch }
        let chosen: [DisplayCandidate] = switch self {
        case .notchOnly:
            primaryNotch.map { [$0] } ?? []
        case .preferNotch:
            primaryNotch.map { [$0] } ?? main.map { allowed($0) ? [$0] : [] } ?? []
        case .everyNotch:
            notched
        case .every:
            candidates.filter(allowed)
        case .followActive:
            (candidates.first { $0.identity == active } ?? main).map { allowed($0) ? [$0] : [] } ?? []
        }
        return chosen.map(\.identity)
    }
}
