//
//  ControlItemPressRecord.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// The Option press behind a control item's action (ADR 0014, M2 notes). A divider MenuBarAgent hosts gets its
/// action with no mouse event of its own, so HIDEventManager records an Option mouse-down that lands on a control
/// item, and the action takes the record once, within half a second. With none it is a plain click. The live
/// keyboard state is never read: VoiceOver presses with Control and Option held.
enum ControlItemPressRecord {
    nonisolated struct Press: Equatable {
        var identifier: ControlItem.Identifier
        var modifierFlags: NSEvent.ModifierFlags
        /// The event's timestamp, in seconds since boot.
        var timestamp: TimeInterval
        /// The pointer at the press, in Core Graphics space.
        var location: CGPoint
    }

    /// The last Option press on a control item. Any other mouse-down replaces it, except the one MenuBarAgent
    /// forwards for it (isForwarded); the action it explains takes it.
    @MainActor static var last: Press?

    /// How long a record explains an action.
    nonisolated static let window: TimeInterval = 0.5

    /// The modifiers of record, when it is identifier's and from the last half second; nil otherwise.
    nonisolated static func modifiers(_ record: Press?, for identifier: ControlItem.Identifier, now: TimeInterval) -> NSEvent.ModifierFlags? {
        guard let record, record.identifier == identifier, now - record.timestamp >= 0, now - record.timestamp < window else { return nil }
        return record.modifierFlags
    }

    /// Takes the record, once, and returns its modifiers when it explains an action on identifier.
    @MainActor
    static func take(for identifier: ControlItem.Identifier) -> NSEvent.ModifierFlags? {
        defer { last = nil }
        let flags = modifiers(last, for: identifier, now: ProcessInfo.processInfo.systemUptime)
        if let last { log.debug("action on \(identifier.rawValue): press record of \(last.identifier.rawValue) gives \(String(describing: flags))") }
        return flags
    }

    /// Forgets the record (the HID manager stopped, or an action was dropped).
    @MainActor
    static func clear() {
        last = nil
    }

    /// Whether a mouse-down is MenuBarAgent handing the recorded press to a hosted item: posted by this process, with
    /// no modifiers, within 100 ms and 4 pt of the record (seen live: about 20 ms after the real press).
    nonisolated static func isForwarded(
        of record: Press?,
        sourcePID: Int64?,
        ownPID: Int64 = Int64(ProcessInfo.processInfo.processIdentifier),
        modifierFlags: NSEvent.ModifierFlags,
        timestamp: TimeInterval,
        location: CGPoint
    ) -> Bool {
        guard let record, sourcePID == ownPID, modifierFlags.isDisjoint(with: [.shift, .control, .option, .command]) else { return false }
        let age = timestamp - record.timestamp
        return age >= 0 && age < 0.1 && hypot(location.x - record.location.x, location.y - record.location.y) <= 4
    }

    /// The divider whose drawn frame holds point (Core Graphics space), if any. Checked before the Thaw icon, whose
    /// listed frame can take in a 1 pt divider beside it (seen live). A frame reported on another display is moved
    /// onto point's display first: macOS 27 draws Rebrab's items on every bar but reports one display's geometry.
    nonisolated static func divider(at point: CGPoint, among items: [MenuBarItem], displays: [CGRect]) -> ControlItem.Identifier? {
        [ControlItem.Identifier.hidden, .alwaysHidden].first { identifier in
            items.contains { item in
                guard item.isControlItem, item.tag.title == identifier.rawValue, item.bounds.width > 0 else { return false }
                return frame(item.bounds, onDisplayOf: point, displays: displays).contains(point)
            }
        }
    }

    /// frame on the display holding point, rebased from the display it was reported on.
    nonisolated static func frame(_ frame: CGRect, onDisplayOf point: CGPoint, displays: [CGRect]) -> CGRect {
        guard let target = displays.first(where: { $0.contains(point) }),
              let reported = displays.first(where: { $0.contains(CGPoint(x: frame.midX, y: frame.midY)) }),
              reported != target
        else { return frame }
        return MirroredBarGeometry.rebasedFrame(frame, from: reported, to: target)
    }

    private static let log = DiagLog(category: "ControlItemPress")
}
