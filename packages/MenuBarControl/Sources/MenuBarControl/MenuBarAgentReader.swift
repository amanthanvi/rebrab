import AppKit
import ApplicationServices
import MenuBarControlCore

public enum AXReadError: Error, Equatable, CustomStringConvertible {
    case notTrusted
    case agentNotRunning
    case noBarWindow

    public var description: String {
        switch self {
        case .notTrusted: "this process is not trusted for Accessibility"
        case .agentNotRunning: "MenuBarAgent is not running"
        case .noBarWindow: "MenuBarAgent has no readable bar window"
        }
    }
}

/// Reads what MenuBarAgent's own bar window says is drawn: one child per item, Apple's and other apps' alike.
/// The element inside each child belongs to the app that owns the item, which gives the owner PID. Hidden
/// items are absent. The owning app's own AX frames are not trusted for visibility.
public struct MenuBarAgentReader: Sendable {
    public static let agentBundleID = "com.apple.MenuBarAgent"
    public let messagingTimeout: Float

    public init(messagingTimeout: Float = 1.0) {
        self.messagingTimeout = messagingTimeout
    }

    public static var isTrusted: Bool { AXIsProcessTrusted() }

    public static func agentPID() -> pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: agentBundleID).first?.processIdentifier
    }

    /// The bar of the display with the menu bar (the main display), or the agent's first window.
    public func snapshot() throws -> MenuBarSnapshot {
        let (agentPID, window, barFrame) = try barWindow()
        var items: [DrawnItem] = []
        for (index, child) in children(of: window).enumerated() {
            let frame = Self.frame(of: child) ?? .zero
            let (owner, element) = ownerElement(of: child, agentPID: agentPID)
            let identifier = Self.string(child, "AXIdentifier") ?? element.flatMap { Self.string($0, "AXIdentifier") }
            let subrole = Self.string(child, kAXSubroleAttribute)
            let label = element.flatMap { Self.string($0, kAXDescriptionAttribute) ?? Self.string($0, kAXTitleAttribute) }
                ?? Self.string(child, kAXDescriptionAttribute)
            var item = DrawnItem(kind: .other, frame: frame, ownerPID: owner, identifier: identifier, label: label, childIndex: index)
            if identifier == ItemResolver.overflowIndicatorIdentifier {
                item.kind = .overflowIndicator
            } else if subrole == "AXLiveActivity" || identifier?.hasPrefix("live-activity") == true {
                item.kind = .liveActivity
            } else if owner == agentPID {
                item.kind = element == nil ? .other : .systemItem
            } else {
                item.kind = .statusItem
                if let app = NSRunningApplication(processIdentifier: owner) {
                    item.bundleID = app.bundleIdentifier
                    item.bundlePath = app.bundleURL?.path
                    item.executableName = app.executableURL?.lastPathComponent
                } else {
                    item.executableName = Self.executableName(pid: owner)
                }
            }
            items.append(item)
        }
        return MenuBarSnapshot(agentPID: agentPID, barFrame: barFrame, items: items)
    }

    /// Reads until two consecutive settled snapshots agree, or the timeout passes (then returns the last read).
    public func settledSnapshot(timeout: TimeInterval = 1.5, interval: TimeInterval = 0.05) throws -> MenuBarSnapshot {
        let deadline = Date().addingTimeInterval(timeout)
        var previous: MenuBarSnapshot?
        while true {
            let current = try snapshot()
            if current.isSettled, let previous, previous == current { return current }
            if Date() >= deadline { return current }
            previous = current
            Thread.sleep(forTimeInterval: interval)
        }
    }

    public enum PressResult: Sendable, Equatable {
        case pressed
        /// The press was delivered but the app did not answer in time, as when it starts tracking a menu
        /// (AXPress returns only when the menu closes).
        case sentAppBusy
        /// The element at that place now belongs to another item; nothing was pressed.
        case mismatched
        case failed(Int32)
    }

    /// AX-presses an item through MenuBarAgent's window (the owner's element inside the child). Returns quickly:
    /// pressing an item with a menu blocks the owner until the menu closes.
    public func press(_ item: DrawnItem, timeout: Float = 0.25) throws -> PressResult {
        let (agentPID, window, _) = try barWindow()
        let kids = children(of: window)
        let candidates = kids.indices.filter { Self.frame(of: kids[$0]).map { Self.close($0, item.frame) } ?? false }
        guard let index = candidates.first(where: { $0 == item.childIndex }) ?? candidates.first else { return .failed(AXError.noValue.rawValue) }
        let (owner, element) = ownerElement(of: kids[index], agentPID: agentPID)
        // The element found again must be the same item: same owner and, when it has one, the same label.
        let label = element.flatMap { Self.string($0, kAXDescriptionAttribute) ?? Self.string($0, kAXTitleAttribute) }
        guard owner == item.ownerPID, item.label == nil || label == item.label else { return .mismatched }
        let target = element ?? kids[index]
        AXUIElementSetMessagingTimeout(target, timeout)
        switch AXUIElementPerformAction(target, kAXPressAction as CFString) {
        case .success: return .pressed
        case .cannotComplete: return .sentAppBusy
        case let error: return .failed(error.rawValue)
        }
    }

    // MARK: - AX helpers

    func barWindow() throws -> (pid_t, AXUIElement, CGRect?) {
        guard Self.isTrusted else { throw AXReadError.notTrusted }
        guard let agentPID = Self.agentPID() else { throw AXReadError.agentNotRunning }
        let agent = AXUIElementCreateApplication(agentPID)
        AXUIElementSetMessagingTimeout(agent, messagingTimeout)
        guard let windows = Self.copy(agent, kAXWindowsAttribute) as? [AXUIElement] else { throw AXReadError.noBarWindow }
        let selected = try Self.selectBarWindow(windows, mainDisplay: { CGDisplayBounds(CGMainDisplayID()) }, frameOf: Self.frame(of:))
        return (agentPID, selected.window, selected.frame)
    }

    func children(of element: AXUIElement) -> [AXUIElement] {
        Self.copy(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    /// The first element under a child that belongs to another process, else the innermost agent element.
    func ownerElement(of child: AXUIElement, agentPID: pid_t) -> (pid_t, AXUIElement?) {
        var element = child
        var lastAgentElement: AXUIElement?
        for _ in 0..<6 {
            var pid: pid_t = 0
            guard AXUIElementGetPid(element, &pid) == .success else { break }
            if pid != agentPID { return (pid, element) }
            if Self.string(element, "AXIdentifier")?.hasPrefix("com.apple.menuextra") == true
                || Self.string(element, kAXSubroleAttribute) == "AXMenuExtra" {
                lastAgentElement = element
            }
            guard let next = children(of: element).first else { break }
            element = next
        }
        return (agentPID, lastAgentElement)
    }

    /// A frame read asks MenuBarAgent. Stop at the first match and keep the first reading for fallback.
    static func selectBarWindow<Window>(
        _ windows: [Window], mainDisplay: () -> CGRect, frameOf: (Window) -> CGRect?
    ) throws -> (window: Window, frame: CGRect?) {
        guard let first = windows.first else { throw AXReadError.noBarWindow }
        let main = mainDisplay()
        var firstFrame: CGRect?
        for (index, window) in windows.enumerated() {
            let frame = frameOf(window)
            if index == 0 { firstFrame = frame }
            if let frame, main.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                return (window, frame)
            }
        }
        return (first, firstFrame)
    }

    static func copy(_ element: AXUIElement, _ attribute: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        (copy(element, attribute) as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    static func frame(of element: AXUIElement) -> CGRect? {
        guard let value = copy(element, "AXFrame"), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        return AXValueGetValue(value as! AXValue, .cgRect, &rect) ? rect : nil
    }

    static func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 1 && abs(a.width - b.width) <= 1
    }

    static func executableName(pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return (String(decoding: bytes, as: UTF8.self) as NSString).lastPathComponent
    }
}

/// Whether an app currently shows a menu or popover from the menu bar, read from the window list
/// (no Screen Recording needed for bounds, layer and owner).
public enum MenuPresence {
    public struct Window: Sendable, Equatable {
        public var layer: Int
        public var frame: CGRect
    }

    /// The owner's on-screen windows that are not status-item windows and hang from the menu bar.
    public static func openWindows(ownerPID: pid_t, barHeight: CGFloat = 40) -> [Window] {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return info.compactMap { entry in
            guard (entry[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == ownerPID,
                  let layer = entry[kCGWindowLayer as String] as? Int, layer != 25, layer != 0,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds), rect.minY <= barHeight, rect.height > 4
            else { return nil }
            return Window(layer: layer, frame: rect)
        }
    }

    /// An open AXMenu under the app, if any (NSMenu tracking from a status item).
    public static func openMenu(ownerPID: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(ownerPID)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let bar = MenuBarAgentReader.copy(app, "AXExtrasMenuBar") else { return nil }
        for item in MenuBarAgentReader.copy(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            for child in MenuBarAgentReader.copy(item, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                if MenuBarAgentReader.string(child, kAXRoleAttribute) == kAXMenuRole as String { return child }
            }
        }
        return nil
    }
}
