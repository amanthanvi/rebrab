//
//  SettingsURIApprovalAlert+OwnedModal.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

/// Stopping only the approval dialog's own modal session (#414, §2.3).
///
/// `NSApp.stopModal` ends whichever modal session is current. While another window's modal session runs on top of the
/// approval dialog (an open or save panel, another alert), a stop meant for the dialog would end that one instead. Every
/// stop of the dialog (Escape, a quit, a withdrawal, the Intent bound) comes through `stopOwned`: it stops the session
/// only while the dialog's window is the modal one, and otherwise keeps the stop until the dialog is current again.
extension SettingsURIApprovalAlert {
    /// The dialog that is running and a stop that waits for it to be current.
    final class OwnedModal {
        let window: NSWindow
        var pending: NSApplication.ModalResponse?

        init(_ window: NSWindow) {
            self.window = window
        }
    }

    /// The approval dialog whose modal session is running, if any.
    static var owned: OwnedModal?

    /// Stops the dialog's session with response while its window is the modal one; otherwise records the first stop
    /// asked for, which `deliverPendingStop` delivers once it is. Does nothing when no dialog is up.
    static func stopOwned(
        _ response: NSApplication.ModalResponse,
        modalWindow: () -> NSWindow? = { NSApp.modalWindow },
        stop: (NSApplication.ModalResponse) -> Void = { NSApp.stopModal(withCode: $0) }
    ) {
        guard let owned else { return }
        if modalWindow() === owned.window {
            stop(response)
        } else if owned.pending == nil {
            owned.pending = response
        }
    }

    /// Delivers a stop that waited, once the dialog's window is the modal one again.
    static func deliverPendingStop(
        modalWindow: () -> NSWindow? = { NSApp.modalWindow },
        stop: (NSApplication.ModalResponse) -> Void = { NSApp.stopModal(withCode: $0) }
    ) {
        guard let owned, let response = owned.pending, modalWindow() === owned.window else { return }
        owned.pending = nil
        stop(response)
    }

    /// Shows the dialog until it is answered, or closes it once shouldClose answers true, with no time limit. True only
    /// for a click on Allow; the caller still weighs what happened while it was up (`SettingsURIHandler`).
    /// now stands in for the clock in tests.
    static func runWithdrawable(
        _ display: Display,
        now: @escaping @MainActor () -> ContinuousClock.Instant = { .now },
        shouldClose: @escaping @MainActor () -> Bool
    ) -> Bool {
        let watch = watch(bound: nil, since: now(), now: now, shouldClose: shouldClose)
        defer { watch.invalidate() }
        return isApproval(runModal(make(display)))
    }

    /// The timer behind both dialogs: every boundTick it closes the dialog once shouldClose answers true, or once bound
    /// has passed since start. A nil bound never passes.
    static func watch(
        bound: Duration?,
        since start: ContinuousClock.Instant,
        now: @escaping @MainActor () -> ContinuousClock.Instant,
        shouldClose: @escaping @MainActor () -> Bool
    ) -> Timer {
        let watch = Timer(timeInterval: boundTick, repeats: true) { _ in
            MainActor.assumeIsolated {
                if shouldClose() {
                    stopOwned(withdrawnResponse)
                } else if let bound, start.duration(to: now()) >= bound {
                    stopOwned(timedOutResponse)
                }
            }
        }
        RunLoop.current.add(watch, forMode: .common)
        return watch
    }
}
