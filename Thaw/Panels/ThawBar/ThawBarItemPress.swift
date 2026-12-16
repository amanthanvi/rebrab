//
//  ThawBarItemPress.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import CoreGraphics

/// A press on a Thaw Bar item. It stays a click however long it's held, until the pointer moves
/// far enough to drag the panel, which is movable by its background.
nonisolated struct ThawBarItemPress: Equatable {
    static let dragDistance: CGFloat = 5

    /// A sample of the tile in screen coordinates. NSEvent timestamps use the same monotonic clock.
    struct Target: Equatable {
        let id: String
        let frame: CGRect
        let timestamp: Double
        let trust: UInt64

        /// A different tile took the press, or the original one moved clear of the pointer.
        /// A long hold, a trust transition or ordinary pointer drift never arms this guard.
        func displaced(by other: Self, at location: CGPoint) -> Bool {
            guard trust == other.trust, (0 ..< 0.5).contains(other.timestamp - timestamp) else { return false }
            return id != other.id || (frame.contains(location) && !other.frame.contains(location))
        }
    }

    private(set) var start: CGPoint?
    private var target: Target?

    var isActive: Bool {
        start != nil
    }

    mutating func began(at location: CGPoint, target: Target? = nil) {
        start = location
        self.target = target?.frame.contains(location) == true ? target : nil
    }

    mutating func ended() {
        start = nil
        target = nil
    }

    mutating func released(at location: CGPoint, target: Target?) -> Bool {
        defer { ended() }
        guard isClick(at: location) else { return false }
        guard let first = self.target, let target else { return true }
        return !first.displaced(by: target, at: location)
    }

    /// Whether the pointer is still close enough to where the press began for its release to click.
    func isClick(at location: CGPoint) -> Bool {
        guard let start else { return false }
        return location.distance(to: start) < Self.dragDistance
    }
}
