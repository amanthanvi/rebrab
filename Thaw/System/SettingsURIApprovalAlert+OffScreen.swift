//
//  SettingsURIApprovalAlert+OffScreen.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

#if DEBUG
    import AppKit
    import Synchronization

    extension SettingsURIApprovalAlert {
        /// Tests only. While above zero, every approval dialog this process runs, and any window a test hands to
        /// `keepOffScreen`, can't be seen or reached. It is fully transparent, lets mouse events through, has no shadow or
        /// title bar, and is moved off every screen once its modal session has placed it, and again whenever anything moves
        /// it back. The
        /// modal session itself is real. A count, not a task-local: the dialogs run from run-loop callouts that no
        /// task-local reaches, and a count lets two suites' scopes overlap without one uncovering the other's dialog.
        private nonisolated static let offScreenScopes = Mutex(0)

        /// Opens one scope; every `enterOffScreenScope` is paired with a `leaveOffScreenScope`, in a defer.
        nonisolated static func enterOffScreenScope() {
            offScreenScopes.withLock { $0 += 1 }
        }

        /// Closes one scope opened by `enterOffScreenScope`.
        nonisolated static func leaveOffScreenScope() {
            offScreenScopes.withLock { $0 -= 1 }
        }

        /// Whether dialogs are kept off every screen now (`offScreenScopes`).
        nonisolated static var isKeptOffScreen: Bool {
            offScreenScopes.withLock { $0 > 0 }
        }

        /// Makes window transparent and out of reach now, and keeps it off every screen until the returned timer is
        /// invalidated.
        static func keepOffScreen(_ window: NSWindow) -> Timer {
            hideSession(of: window)
            let keeper = Timer(timeInterval: 0.02, repeats: true) { [weak window] _ in
                MainActor.assumeIsolated {
                    // Again on every tick: the session may animate the window in, or place it after this ran, and it
                    // orders windows of its own (the alert's glass effect window) as it goes.
                    if let window { hideSession(of: window) }
                }
            }
            // Common modes include the modal panel mode the dialog runs in.
            RunLoop.current.add(keeper, forMode: .common)
            return keeper
        }

        /// The window and every other window of the session: its child windows and parent, and any window of this app that can
        /// be seen now. The glass window AppKit puts behind an alert is one of the last; hiding `alert.window` alone left it on
        /// the person's screen. The status items' windows (OwnStatusBar) aren't the session's and are left alone.
        private static func hideSession(of window: NSWindow) {
            let shown: (NSWindow) -> Bool = { $0.isVisible && $0.alphaValue > 0 && isOnAnyScreen($0.frame) }
            for each in windowsToHide(alert: window, candidates: NSApp.windows, isShown: shown) { hide(each) }
        }

        /// The windows the keeper hides for alert: alert, its children and parent, and every candidate that isShown, except a
        /// status item's window. Pure: a test hands it windows that were never ordered in.
        static func windowsToHide(
            alert: NSWindow,
            candidates: [NSWindow],
            isShown: (NSWindow) -> Bool,
            className: (NSWindow) -> String = { String(describing: type(of: $0)) }
        ) -> [NSWindow] {
            var chosen = [alert] + (alert.childWindows ?? [])
            if let parent = alert.parent { chosen.append(parent) }
            chosen += candidates.filter { $0 !== alert && isShown($0) && !isStatusItemWindow(className($0)) }
            var seen: [NSWindow] = []
            return chosen.filter { window in
                guard !seen.contains(where: { $0 === window }) else { return false }
                seen.append(window)
                return true
            }
        }

        /// Whether a window of this class name is a status item's.
        static func isStatusItemWindow(_ className: String) -> Bool {
            className == "NSStatusBarWindow"
        }

        /// Whether frame overlaps any screen.
        static func isOnAnyScreen(_ frame: NSRect) -> Bool {
            NSScreen.screens.contains { $0.frame.intersects(frame) }
        }

        private static func hide(_ window: NSWindow) {
            if window.alphaValue != 0 { window.alphaValue = 0 }
            if !window.ignoresMouseEvents { window.ignoresMouseEvents = true }
            if window.hasShadow { window.hasShadow = false }
            // AppKit keeps a titled window's title bar on a screen; a borderless one may sit anywhere.
            if window.styleMask.contains(.titled) { window.styleMask = .borderless }
            moveOffScreen(window)
        }

        private static func moveOffScreen(_ window: NSWindow) {
            guard isOnAnyScreen(window.frame) else { return }
            let screens = NSScreen.screens.reduce(NSRect.null) { $0.union($1.frame) }
            let corner = screens.isNull ? NSPoint(x: 100_000, y: 100_000) : NSPoint(x: screens.maxX + 4000, y: screens.maxY + 4000)
            window.setFrameOrigin(corner)
        }
    }
#endif
