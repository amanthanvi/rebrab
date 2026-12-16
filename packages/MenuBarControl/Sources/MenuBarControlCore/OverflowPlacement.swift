//
//  OverflowPlacement.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics

/// Decisions for temporarily making room, without editing any position or assignment.
public enum OverflowPlacement {
    public struct Item: Sendable, Equatable {
        public let key: String
        public let width: CGFloat

        public init(key: String, width: CGFloat) {
            self.key = key
            self.width = width
        }
    }

    /// One measurement per folded entry, including entries that share a frame. An absent
    /// or unsettled observation of this display provides no evidence either way.
    public static func foldedWidths(in snapshot: MenuBarSnapshot, on display: CGRect) -> [CGFloat]? {
        guard snapshot.isSettled, NativeOverflow.state(of: snapshot, on: display) != nil else { return nil }
        let cut = ItemResolver.overflowCut(of: snapshot)
        return snapshot.items.filter { ItemResolver.isInOverflow($0, overflowCut: cut) }.map(\.frame.width)
    }

    /// The owner's fresh AX frame must agree with exactly one seat on this display's
    /// bar, clear of the overflow control and the notch. No folded frame is a target.
    public static func hasSeat(
        owner: Int32, frame: CGRect, on display: CGRect, after boundary: CGFloat, in snapshot: MenuBarSnapshot
    ) -> Bool {
        guard owner > 0, boundary.isFinite, !frame.isEmpty, display.contains(frame),
              snapshot.isSettled, NativeOverflow.state(of: snapshot, on: display) != nil
        else { return false }
        let edge = snapshot.items.filter { $0.kind == .overflowIndicator }.map(\.frame.maxX).max() ?? display.minX
        let left = max(boundary, edge)
        guard frame.minX >= left else { return false }
        let seats = snapshot.items.filter { entry in
            entry.isTableItem && entry.frame.contains(CGPoint(x: frame.midX, y: frame.midY))
        }
        guard seats.count == 1, let seat = seats.first else { return false }
        return seat.ownerPID == owner && seat.frame.minX >= left && display.contains(seat.frame)
            && abs(frame.midX - seat.frame.midX) < min(frame.width, seat.frame.width) / 2
    }

    /// Take whole units from the leading edge of the eligible row. An incomplete,
    /// overlapping or ambiguous group cannot safely be collapsed.
    public static func room(for width: CGFloat, in row: [Item], groups: [[String]]) -> Set<String> {
        guard width.isFinite, width > 0 else { return [] }
        let entries = Dictionary(grouping: row, by: \.key)
        var membership: [String: [[String]]] = [:]
        for group in groups {
            for key in group { membership[key, default: []].append(group) }
        }
        var chosen = Set<String>()
        var freed: CGFloat = 0
        for item in row where !chosen.contains(item.key) {
            let unit = membership[item.key]?.first ?? [item.key]
            let widths = unit.compactMap { key -> CGFloat? in
                guard (membership[key]?.count ?? 0) <= 1,
                      let matches = entries[key], matches.count == 1, let width = matches.first?.width,
                      width.isFinite, width > 0
                else { return nil }
                return width
            }
            guard widths.count == unit.count else { continue }
            chosen.formUnion(unit)
            freed += widths.reduce(0, +)
            if freed >= width { break }
        }
        return chosen
    }
}
