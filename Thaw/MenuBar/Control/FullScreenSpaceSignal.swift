//
//  FullScreenSpaceSignal.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import ApplicationServices
import CoreGraphics
import MenuBarModel
import ThawAXCore

/// Whether a display shows a full-screen Space, from public API only, for the drawn-bar check (isSystemMenuBarDrawn).
///
/// In a full-screen Space macOS keeps the bar's window on screen at the display's top while it draws nothing there, so the
/// window server reads the bar as drawn when it isn't (seen live on 27.2.1 with "In Full Screen Only", the default). On a
/// notched display the full-screen window's frame is the maximized window's frame, below the notch, so the window list
/// alone can't tell them apart. What can is the window's own `AXFullScreen`, true only in full screen (research,
/// 2026-11-29: a normal, a maximized and a full-screen fixture window, with Rebrab not running). `AXFullScreen` is an
/// undocumented attribute name (AppKit gives it to windows; the Accessibility headers have no constant for it), read
/// through the public `AXUIElementCopyAttributeValue`; no private framework call is made.
///
/// A full-screen Space shows the active app's window, so only the frontmost app is asked, and only when one of its
/// on-screen layer-0 windows spans the display, from the bar's band to its bottom edge: a background app's maximized
/// window is never asked about. From the window list only bounds, layer and pid are read, never a name or title. The
/// answer is cached by display, frontmost pid and that window's bounds for a second, and dropped at once when the active
/// Space or the frontmost app changes (FullScreenSpaceCache), so the polls and the check before each write cost a window
/// list read, not an app's answer. Nothing is written and no event is posted.
///
/// It fails closed: a full-screen Space counts as "bar not drawn" unless the pointer is in the display's top band, where
/// macOS slides the bar down; that part is read live each time. Without Accessibility, or when the app doesn't answer
/// within 0.1 s, it reads as no full-screen Space, which is the window server's answer as before.
enum FullScreenSpaceSignal {
    /// One on-screen window, as the window list gives it.
    nonisolated struct Window: Equatable {
        var pid: pid_t
        var bounds: CGRect
    }

    /// How far below the display's top a full-screen window may start: the notch's band, which macOS keeps black.
    nonisolated static let topBandAllowance: CGFloat = 44
    /// How long the frontmost app may take to answer each message, so a hung app can't hold the main thread up.
    nonisolated static let messagingTimeout: Float = 0.1
    /// How long an answer is reused for the same display, frontmost app and window.
    nonisolated static let cacheLifetime: Duration = .seconds(1)
    /// How long a read the app didn't answer is kept for the same key, so a hung frontmost app costs the main thread one
    /// timeout every ten seconds, not every second.
    nonisolated static let failedReadLifetime: Duration = .seconds(10)

    /// Whether a window spans the display as a full-screen or a maximized window does: its full width, down to the bottom
    /// edge, from the top or from within the notch's band below it. CG global coordinates, origin top left.
    nonisolated static func spans(_ bounds: CGRect, _ display: CGRect) -> Bool {
        let tolerance: CGFloat = 1
        return abs(bounds.minX - display.minX) <= tolerance && abs(bounds.width - display.width) <= tolerance
            && abs(bounds.maxY - display.maxY) <= tolerance
            && bounds.minY >= display.minY - tolerance && bounds.minY - display.minY <= topBandAllowance
    }

    nonisolated static func isSameFrame(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1 && abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
    }

    /// The one window worth asking about: the frontmost app's window that spans the display, unless the frontmost app is
    /// Rebrab. Nil means no app is asked.
    nonisolated static func candidate(display: CGRect, windows: [Window], frontmostPID: pid_t?, ownPID: pid_t) -> Window? {
        guard let frontmostPID, frontmostPID != ownPID else { return nil }
        return windows.first { $0.pid == frontmostPID && spans($0.bounds, display) }
    }

    /// The decision, pure so it is tested without a window server: with the pointer out of the display's top band, the
    /// frontmost app's spanning window, if there is one, reports full screen.
    static func hidesBar(
        display: CGRect,
        windows: [Window],
        frontmostPID: pid_t?,
        ownPID: pid_t,
        pointerInTopBand: Bool,
        isFullScreen: (Window) -> Bool
    ) -> Bool {
        guard !pointerInTopBand, let window = candidate(display: display, windows: windows, frontmostPID: frontmostPID, ownPID: ownPID)
        else { return false }
        return isFullScreen(window)
    }

    /// The drawn-bar answer with the full-screen Space taken into account: a bar the window server reads as drawn isn't,
    /// while the display shows a full-screen Space. Unknown and hidden stay as they are.
    static func drawn(windowServer: Bool?, fullScreenHidesBar: @autoclosure () -> Bool) -> Bool? {
        guard windowServer == true else { return windowServer }
        return !fullScreenHidesBar()
    }

    // MARK: Live

    /// The answers the live check reuses, dropped when the active Space or the frontmost app changes.
    static let cache: FullScreenSpaceCache = {
        let cache = FullScreenSpaceCache()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { cache.invalidate() }
            })
        }
        return cache
    }()

    private static var observers: [NSObjectProtocol] = []

    /// The Accessibility messages sent to apps so far, for the Debug measurement (AppDelegate+Testing). A frame read counts
    /// as one message, though it may take up to three.
    private(set) static var messagesSent = 0

    /// Whether the screen shows a full-screen Space with the pointer out of its top band, read now.
    @MainActor
    static func hidesBar(on screen: NSScreen) -> Bool {
        let pointer = NSEvent.mouseLocation
        let pointerInTopBand = NSMouseInRect(pointer, screen.frame, false) && SystemMenuBarVisibility.isInTopBand(
            pointerY: pointer.y, displayMaxY: screen.frame.maxY, barHeight: screen.getMenuBarHeightEstimate()
        )
        let displayID = screen.displayID
        let hides = hidesBar(
            display: CGDisplayBounds(displayID),
            windows: pointerInTopBand ? [] : onScreenWindows(),
            frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
            ownPID: ProcessInfo.processInfo.processIdentifier,
            pointerInTopBand: pointerInTopBand
        ) { window in
            cache.answer(for: .init(displayID: displayID, pid: window.pid, bounds: window.bounds)) { reportsFullScreen(window) }
        }
        noteChange(hides, on: displayID)
        return hides
    }

    /// Like hidesBar(on:), but sends no Accessibility message: a frontmost spanning window without a fresh cached answer
    /// gives nil, unknown. For a read made while the repair lane is held, which must not wait on another app (PRF-019).
    @MainActor
    static func cachedHidesBar(on screen: NSScreen) -> Bool? {
        let pointer = NSEvent.mouseLocation
        let pointerInTopBand = NSMouseInRect(pointer, screen.frame, false) && SystemMenuBarVisibility.isInTopBand(
            pointerY: pointer.y, displayMaxY: screen.frame.maxY, barHeight: screen.getMenuBarHeightEstimate()
        )
        let displayID = screen.displayID
        guard !pointerInTopBand, let window = candidate(
            display: CGDisplayBounds(displayID),
            windows: onScreenWindows(),
            frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
            ownPID: ProcessInfo.processInfo.processIdentifier
        ) else { return false }
        return cache.cachedAnswer(for: .init(displayID: displayID, pid: window.pid, bounds: window.bounds))
    }

    private static let diagLog = DiagLog(category: "FullScreenSpaceSignal")
    /// The last answer for each display, so only a change is logged: the check runs before every write and in polls.
    private static var lastAnswers: [CGDirectDisplayID: Bool] = [:]

    private static func noteChange(_ hides: Bool, on displayID: CGDirectDisplayID) {
        guard lastAnswers.updateValue(hides, forKey: displayID) != hides else { return }
        diagLog.notice("Display \(displayID): \(hides ? "a full-screen Space hides the bar" : "the bar isn't hidden by a full-screen Space")")
    }

    /// The on-screen layer-0 windows: bounds and pid only.
    private static func onScreenWindows() -> [Window] {
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        return list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dictionary)
            else { return nil }
            return Window(pid: pid, bounds: bounds)
        }
    }

    /// Whether the window's app has an Accessibility window with the same frame that reports `AXFullScreen`, or nil when
    /// the app didn't answer in time (`.cannotComplete`, which a timeout returns).
    private static func reportsFullScreen(_ window: Window) -> Bool? {
        let app = AXUIElementCreateApplication(window.pid)
        AXUIElementSetMessagingTimeout(app, messagingTimeout)
        var value: CFTypeRef?
        messagesSent += 1
        let listed = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
        guard listed != .cannotComplete else { return nil }
        guard listed == .success, let windows = value as? [AXUIElement] else { return false }
        for element in windows {
            AXUIElementSetMessagingTimeout(element, messagingTimeout)
            var fullScreen: CFTypeRef?
            messagesSent += 1
            let asked = AXUIElementCopyAttributeValue(element, "AXFullScreen" as CFString, &fullScreen)
            guard asked != .cannotComplete else { return nil }
            guard asked == .success, (fullScreen as? Bool) == true else { continue }
            messagesSent += 1
            if AXPrimitives.frame(of: element).map({ isSameFrame($0, window.bounds) }) == true { return true }
        }
        return false
    }
}

/// The full-screen answers FullScreenSpaceSignal reuses: one per display, for the same frontmost app and spanning window,
/// for up to `lifetime`, or `failedLifetime` when the app didn't answer (taken as no full-screen Space meanwhile). A change
/// of the active Space or of the frontmost app drops them all (invalidate).
@MainActor
final class FullScreenSpaceCache {
    struct Key: Equatable {
        var displayID: CGDirectDisplayID
        var pid: pid_t
        var bounds: CGRect
    }

    private struct Entry {
        var key: Key
        var answer: Bool
        var at: ContinuousClock.Instant
        var lifetime: Duration
    }

    private var entries: [CGDirectDisplayID: Entry] = [:]
    private let lifetime: Duration
    private let failedLifetime: Duration
    private let now: () -> ContinuousClock.Instant
    /// How many times an app was asked, for tests and the Debug measurement.
    private(set) var reads = 0

    init(
        lifetime: Duration = FullScreenSpaceSignal.cacheLifetime,
        failedLifetime: Duration = FullScreenSpaceSignal.failedReadLifetime,
        now: @escaping () -> ContinuousClock.Instant = { .now }
    ) {
        self.lifetime = lifetime
        self.failedLifetime = failedLifetime
        self.now = now
    }

    /// The cached answer for key while it's fresh, else read's, which is kept. A read that returns nil (the app didn't
    /// answer) counts as false and is kept for failedLifetime.
    func answer(for key: Key, read: () -> Bool?) -> Bool {
        let time = now()
        if let entry = entries[key.displayID], entry.key == key, entry.at.duration(to: time) < entry.lifetime {
            return entry.answer
        }
        reads += 1
        let answer = read()
        entries[key.displayID] = Entry(key: key, answer: answer ?? false, at: time, lifetime: answer == nil ? failedLifetime : lifetime)
        return answer ?? false
    }

    /// The fresh cached answer for key, or nil without one. Never asks the app, and doesn't count as a read.
    func cachedAnswer(for key: Key) -> Bool? {
        guard let entry = entries[key.displayID], entry.key == key, entry.at.duration(to: now()) < entry.lifetime else { return nil }
        return entry.answer
    }

    func invalidate() {
        entries.removeAll()
    }
}
