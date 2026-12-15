//
//  HIDEventManager+ActiveTaps.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import NotchCore

/// The filtering taps without Accessibility (ONB-016). When it goes, the show-on-click guard and the Notification Center
/// shortcut tap are torn down at once. The Clock tap stays only while it owes the system the mouse-up of a press it
/// swallowed, at most `clockTapOwedLimit`, then goes too. Once Accessibility is back every one is made fresh, not
/// revived: a port can stay valid and still not be served. What's noticed: a tap the window server disabled
/// (AccessibilityTrustSignal.lost), macOS's Accessibility list changing (read after its settle), and the health check.
extension HIDEventManager {
    /// The longest the Clock tap is kept after a stand-down for an owed mouse-up.
    static let clockTapOwedLimit: Duration = .seconds(2)

    /// Gives each filtering tap its handler. Called once, from init.
    /// A handler's nil swallows its event; only a manager that's gone passes the event on, so `self?.handle(event) ?? event`
    /// would never swallow anything.
    func installActiveTapHandlers() {
        activeTaps.setHandler({ [weak self] event in self.map { $0.handleShowOnClickGuard(event) } ?? event }, for: .showOnClickGuard)
        activeTaps.setHandler({ [weak self] event in self.map { $0.handleClockActivationTap(event) } ?? event }, for: .clockActivation)
        activeTaps.setHandler(
            { [weak self] event in self.map { $0.handleNotificationCenterHotkey(event) } ?? event },
            for: .notificationCenterHotkey
        )
    }

    /// What the guard tap does with a mouse-down in its region.
    nonisolated enum GuardMouseDownAction: Equatable {
        /// The second click of a double-click: Always Hidden shows.
        case revealAlwaysHidden
        /// An ⌥-click: Always Hidden shows, or goes if it is out.
        case toggleAlwaysHidden
        /// Anything else: swallowed, with its mouse-up, and nothing more.
        case swallow
    }

    /// The guard tap's decision, pure so it is tested without a tap. Only click state 2 is the gesture; a higher state
    /// is the user still clicking, not another double-click. During Zen Mode every press is only swallowed (MB-REV-016).
    static nonisolated func guardSignal(
        clickState: Int64,
        hasOption: Bool,
        showOnClick: Bool,
        alwaysHiddenEnabled: Bool,
        isZenModeActive: Bool
    ) -> GuardMouseDownAction {
        guard !isZenModeActive, alwaysHiddenEnabled else { return .swallow }
        if clickState == 2, showOnClick { return .revealAlwaysHidden }
        return hasOption ? .toggleAlwaysHidden : .swallow
    }

    /// The show-on-click guard's tap: swallows clicks in the protected region after a first show-on-click reveal, so
    /// a double-click can still be recognized even though hidden items have appeared under the cursor.
    func handleShowOnClickGuard(_ event: CGEvent) -> CGEvent? {
        expireShowOnClickGuardIfNeeded()

        if event.type == .leftMouseUp, guardMouseUpState != .idle {
            let priorState = guardMouseUpState
            // A swallowed mouse-down always owns its matching mouse-up, and
            // expiry clears the region while the button is still held, so a
            // pending disarm has to swallow unconditionally. The region test
            // only applies while the guard is still merely swallowing: a
            // session-wide swallow would otherwise delete mouse-ups meant for
            // other menu bar items (e.g. the Clock) and stop their menus from
            // opening.
            let ownsMouseUp = priorState == .swallowingThenDisarm
                || isPointInsideShowOnClickGuardRegion(NSEvent.mouseLocation)
            guard ownsMouseUp else {
                guardMouseUpState = .idle
                return event
            }
            guardMouseUpState = Self.nextGuardState(from: priorState, given: .mouseUp)
            if priorState == .swallowingThenDisarm {
                disarmShowOnClickGuard()
            }
            return nil
        }

        guard isEnabled, !activeTaps.isStoodDown, activeTaps.isTrusted(), let appState, isShowOnClickGuardActive, event.type == .leftMouseDown, isPointInsideShowOnClickGuardRegion(NSEvent.mouseLocation) else {
            return event
        }

        let alwaysHiddenSection = appState.menuBarManager.section(withName: .alwaysHidden)
        switch Self.guardSignal(
            clickState: event.getIntegerValueField(.mouseEventClickState),
            hasOption: event.flags.contains(.maskAlternate),
            showOnClick: configuration.showOnClick,
            alwaysHiddenEnabled: alwaysHiddenSection?.isEnabled == true,
            isZenModeActive: appState.menuBarManager.isZenModeActive
        ) {
        case .revealAlwaysHidden:
            cancelSmartRehide()
            alwaysHiddenSection?.show(origin: .request)
            guardMouseUpState = Self.nextGuardState(from: guardMouseUpState, given: .swallowThenDisarm)
        case .toggleAlwaysHidden:
            cancelSmartRehide()
            alwaysHiddenSection?.toggle()
            guardMouseUpState = Self.nextGuardState(from: guardMouseUpState, given: .swallowThenDisarm)
        case .swallow:
            guardMouseUpState = Self.nextGuardState(from: guardMouseUpState, given: .swallow)
        }

        return nil
    }

    /// The Clock tap's handler. After a stand-down it was kept only for an owed mouse-up: swallow
    /// the drag/mouse-up matching the already-swallowed press without replaying, never claim a new press,
    /// and tear the tap down asynchronously once balanced (wringer 04#1.4, RC7).
    func handleClockActivationTap(_ event: CGEvent) -> CGEvent? {
        guard !NotificationCenterEventReplay.isReplay(event) else { return event }
        if activeTaps.isStoodDown {
            if notificationCenterInput.hasClockPress {
                if event.type == .leftMouseDragged {
                    return nil
                }
                if event.type == .leftMouseUp {
                    notificationCenterInput.discardClockPress()
                    // Not from inside its own callback.
                    Task { @MainActor [weak self] in self?.releaseOwedClockTap() }
                    return nil
                }
            } else {
                Task { @MainActor [weak self] in self?.releaseOwedClockTap() }
            }
            return event
        }
        let forwarded = handleClockActivation(event)
        if activeTaps.isStoodDown, !notificationCenterInput.hasClockPress {
            // Not from inside its own callback.
            Task { @MainActor [weak self] in self?.releaseOwedClockTap() }
        }
        return forwarded
    }

    /// Reads Accessibility and stands the filtering taps down when it's gone, or makes them fresh when it's back.
    func checkAccessibilityForTaps(cause: String) {
        let trusted = activeTaps.isTrusted()
        if !trusted, !activeTaps.isStoodDown {
            standDownActiveTaps(cause: cause)
        } else if trusted, activeTaps.isStoodDown {
            rebuildActiveTaps(cause: cause)
        } else if !trusted, let until = activeTaps.clockTapOwedUntil, now() >= until {
            releaseOwedClockTap()
        }
    }

    /// Accessibility is gone: cancel any in-flight/queued replay (restoring concealment immediately),
    /// and tear down every filtering tap except a Clock tap that still owes the mouse-up of a press
    /// it swallowed, bounded by a timer keyed to that exact press and tap instance.
    func standDownActiveTaps(cause: String) {
        activeTaps.isStoodDown = true
        disarmShowOnClickGuard()
        notificationCenterActivation.cancel()
        let clockTap = activeTaps.existing(.clockActivation)
        let owesMouseUp = notificationCenterInput.hasClockPress && clockTap != nil
        activeTaps.tearDown([.showOnClickGuard, .notificationCenterHotkey])
        if owesMouseUp {
            notificationCenterInput.markClockPressBalanceOnly()
            startOwedClockDeadlineIfNeeded()
        } else {
            activeTaps.cancelOwedClockDeadline()
            notificationCenterInput.discardClockPress()
            activeTaps.tearDown([.clockActivation])
        }
        Self.diagLog.warning("Accessibility is off (\(cause)): filtering taps stood down\(owesMouseUp ? "; the Clock tap stays for a mouse-up it owes" : "")")
    }

    private func startOwedClockDeadlineIfNeeded() {
        // The press owns its original deadline, even if a rebuilt tap inherits it and trust lapses again.
        guard activeTaps.owedClockPressToken == nil else { return }
        let token = UUID()
        activeTaps.owedClockPressToken = token
        activeTaps.clockTapOwedUntil = now() + Self.clockTapOwedLimit
        let sleep = activeTaps.owedClockSleep
        activeTaps.owedClockDeadlineTask = Task { @MainActor [weak self] in
            do {
                try await sleep(Self.clockTapOwedLimit)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.expireOwedClockPress(token: token)
        }
    }

    /// Only the press that owns this deadline can be retired. A trusted tap stays up if normally needed.
    func expireOwedClockPress(token: UUID) {
        guard activeTaps.owedClockPressToken == token else { return }
        notificationCenterInput.discardClockPress()
        if activeTaps.isStoodDown {
            releaseOwedClockTap()
            return
        }
        activeTaps.cancelOwedClockDeadline()
        synchronizeClockActivationTap()
    }

    /// The Clock tap kept for an owed mouse-up goes: the press has ended, or waited past its limit and is dropped.
    func releaseOwedClockTap() {
        guard activeTaps.isStoodDown else { return }
        if notificationCenterInput.hasClockPress {
            guard let until = activeTaps.clockTapOwedUntil, now() >= until else { return }
            notificationCenterInput.discardClockPress()
        }
        activeTaps.cancelOwedClockDeadline()
        activeTaps.tearDown([.clockActivation])
        Self.diagLog.info("Accessibility is off: the Clock tap kept for an owed mouse-up stood down")
    }

    /// Accessibility is back: every filtering tap is made fresh, then brought in line with what's wanted.
    /// Any Clock press revoked before regain stays balance-only until its matching mouse-up or original deadline (Sol 1).
    func rebuildActiveTaps(cause: String) {
        if !notificationCenterInput.hasBalanceOnlyClockPress {
            activeTaps.cancelOwedClockDeadline()
        }
        activeTaps.tearDown(HIDActiveTaps.Kind.allCases)
        activeTaps.isStoodDown = false
        Self.diagLog.info("Accessibility is back (\(cause)): filtering taps made fresh")
        synchronizeClockActivationTap()
        synchronizeNotificationCenterHotkeyTap()
    }

    /// Hears that Accessibility may have changed: a tap the window server disabled without it, and macOS's
    /// Accessibility list changing, read after its settle. The health check is the backstop.
    func observeAccessibilityTrust() {
        NotificationCenter.default.publisher(for: AccessibilityTrustSignal.lost)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.checkAccessibilityForTaps(cause: "a tap was disabled") }
            .store(in: &cancellables)
        DistributedNotificationCenter.default().publisher(for: AccessibilityTrustSignal.systemListChanged)
            .debounce(for: .milliseconds(Int(AccessibilityTrustSignal.settle / .milliseconds(1))), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.checkAccessibilityForTaps(cause: "the Accessibility list changed") }
            .store(in: &cancellables)
    }
}
