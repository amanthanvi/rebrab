import CoreGraphics
import Foundation
import MenuBarControlCore

public enum DragError: Error, Equatable, CustomStringConvertible {
    case notPermitted
    case eventCreation
    case notVisible(String)

    public var description: String {
        switch self {
        case .notPermitted: "this process may not post events (Accessibility)"
        case .eventCreation: "could not create mouse events"
        case .notVisible(let what): "\(what) is not visible on the bar (⌘-drag needs both items on screen)"
        }
    }
}

/// Reorders by synthesizing a ⌘-drag on the menu bar, as a user would. Only for an explicit user request:
/// it moves the pointer, and dragging off the bar would remove the item. The pointer is put back afterwards.
public enum CommandDrag {
    /// Where to drop `item` so it lands `placement` `anchor`: inside the anchor's near quarter.
    public static func dropPoint(for placement: Placement, anchor: CGRect) -> CGPoint {
        let x = placement == .before ? anchor.minX + anchor.width * 0.25 : anchor.maxX - anchor.width * 0.25
        return CGPoint(x: x, y: anchor.midY)
    }

    public static func drag(from start: CGPoint, to end: CGPoint, steps: Int = 20) throws {
        guard CGPreflightPostEventAccess() else { throw DragError.notPermitted }
        guard let saved = CGEvent(source: nil)?.location else { throw DragError.eventCreation }
        let source = CGEventSource(stateID: .hidSystemState)
        func post(_ type: CGEventType, _ point: CGPoint, command: Bool = true) throws {
            guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else {
                throw DragError.eventCreation
            }
            if command { event.flags = .maskCommand }
            event.post(tap: .cghidEventTap)
        }
        defer { try? post(.mouseMoved, saved, command: false) }
        let y = start.y
        try post(.mouseMoved, start, command: false)
        usleep(80_000)
        try post(.leftMouseDown, start)
        var last = start
        // However the drag ends, the button is released, so no drag is left in progress.
        defer {
            try? post(.leftMouseUp, last)
            usleep(100_000)
        }
        usleep(150_000)
        for step in 1...steps {
            let t = Double(step) / Double(steps)
            last = CGPoint(x: start.x + (end.x - start.x) * t, y: y)
            try post(.leftMouseDragged, last)
            usleep(25_000)
        }
        usleep(200_000)
    }
}
