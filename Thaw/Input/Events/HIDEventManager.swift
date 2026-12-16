//
//  HIDEventManager.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import Foundation
import MenuBarModel
import os
import Synchronization
import ThawCapture

/// Watches the pointer and the keyboard modifiers, and drives every behaviour
/// the menu bar exposes through them: revealing hidden items on a click, a
/// hover, or a scroll, rehiding them again, dragging items around, and putting
/// up tooltips and context menus.
///
/// The manager owns a handful of EventMonitors and EventTaps. startAll() and
/// stopAll() nest, so overlapping callers cannot switch each other off. While
/// enabled, its NSEvent monitors run as far as something needs them
/// (HIDMonitorSet); each tap has its own condition for being live.
@MainActor
@Observable
final class HIDEventManager {
    static nonisolated let diagLog = DiagLog(category: "HIDEventManager")

    /// Whether a command-drag of a menu bar item is in progress.
    var isDraggingMenuBarItem = false
    /// The cached item under the last command-press, which decides its drag.
    @ObservationIgnored var pressedItemTag: MenuBarItemTag?
    @ObservationIgnored let dragOriginBridge = DragOriginBridge()

    /// The app-wide state this manager reads settings and sections from.
    /// Weak, because the app state owns the manager.
    weak var appState: AppState?

    /// Captured at performSetup(with:); hover/click guards consult them
    /// directly rather than reaching through the item manager.
    var menuOpenMonitor: MenuOpenMonitor?
    var onScreenItems: OnScreenItemSnapshot?
    /// Rects reveals ignore (AppKit coordinates), such as the notch Island's; their owner sets it (RevealExclusion).
    @ObservationIgnored var revealExclusion: () -> [CGRect] = { [] }

    /// Asked after clicks and pointer moves, which are what usually move the active menu bar.
    var activeDisplayWatcher: ActiveMenuBarDisplayWatcher?

    /// The Accessibility answers the taps read instead of querying AX inline.
    let pointerAXCache = MenuBarPointerAXCache()

    /// The settings this component reads. MenuBarEngineConfiguration states why the engine holds this rather than AppState.
    var configuration: any MenuBarEngineConfiguration

    /// Builds the NSEvent monitors; tests pass fakes.
    @ObservationIgnored let monitorFactory: HIDMonitorSet.Factory

    /// The NSEvent monitors, brought in line by synchronizeMonitors().
    @ObservationIgnored lazy var monitorSet = HIDMonitorSet(factory: monitorFactory) { self.handler(for: $0) }

    /// The time, for the stuck-disable recovery; tests pass their own clock.
    @ObservationIgnored let now: @MainActor () -> ContinuousClock.Instant

    /// Counts mouse-moved events for the throttle, without a lock on the hottest input path.
    private nonisolated let mouseMovedThrottleCounter = Atomic<Int>(0)

    /// Timestamp of the last forwarded app menu click, used to debounce
    /// duplicate events from a single physical interaction.
    var lastAppMenuClickTime: CFAbsoluteTime = 0

    /// Keeps the Combine subscriptions set up in configureCancellables() alive.
    var cancellables = Set<AnyCancellable>()

    /// Task observing GeneralSettings.showOnHover,
    /// VisibilitySettings.showMenuBarTooltips and
    /// DisplaySettingsManager.configurations, which are all @Observable.
    var hoverSettingsObservationTask: Task<Void, Never>?

    /// The periodic check that the event tap is still valid, recreating it
    /// if the Mach port was invalidated. Paused while the displays sleep.
    var healthCheck: AnyCancellable?

    /// The currently pending show-on-hover delay task.
    var hoverTask: Task<Void, any Error>?

    /// Identity token for the current hover task so an older task cannot
    /// clear state that belongs to a newer one.
    var hoverTaskToken: UUID?

    /// A short-lived recovery task that repeatedly re-evaluates show-on-hover
    /// right after the setting is enabled, so the first hover does not depend
    /// on a later mouse-moved event or the periodic health check.
    var hoverRearmTask: Task<Void, Never>?
    var hoverRearmTaskToken: UUID?

    /// Tracks the last seen value of showOnHover so the hover-settings
    /// observation can restrict rearm logic to false→true transitions only.
    var lastShowOnHover: Bool?

    /// The currently pending hover action, used to avoid restarting the same
    /// delay window on every small mouse move inside the same region.
    var pendingHoverAction: HoverAction?

    /// Whether the section now out was revealed by hovering. A hover reveal
    /// hides again after hoverRevealHideDelay, not the rehide interval meant
    /// for click and hotkey reveals.
    var isHoverReveal = false

    /// The pending task that clears the temporary show-on-click guard.
    var clickTask: Task<Void, Never>?

    var notificationCenterInput = NotificationCenterInputState()
    var clockMenuBarBands: [CGRect] = []
    var notificationCenterHotkeys: [SystemNotificationCenterHotkey] = []

    @ObservationIgnored lazy var notificationCenterActivation = makeNotificationCenterActivation()

    /// Identity token for the current click task so a late/re-armed task
    /// cannot call expireShowOnClickGuard after it has been superseded.
    var clickTaskToken: UUID?

    /// The deadline for the temporary show-on-click protection region.
    var showOnClickGuardDeadline: ContinuousClock.Instant?

    /// The temporary protected region around the first click that revealed
    /// hidden items. Clicks inside this region are intercepted until the
    /// system double-click window expires.
    var showOnClickGuardRegion: CGRect?

    /// The display hosting the current protected region.
    var showOnClickGuardDisplayID: CGDirectDisplayID?

    /// Fallback teardown when the paired mouse-up never arrives.
    var showOnClickGuardDeferredDisarmTask: Task<Void, Never>?

    /// Identity token for the deferred disarm task so a superseded task cannot
    /// tear the guard down on behalf of its replacement.
    var showOnClickGuardDeferredDisarmToken: UUID?

    /// The first click in empty menu bar space, waiting out the double-click
    /// window so a second click can claim the always-hidden section instead.
    var pendingMenuBarClick: (timestamp: ContinuousClock.Instant, displayID: CGDirectDisplayID)?

    /// Performs the pending hidden-section reveal once the window closes.
    var pendingMenuBarClickTask: Task<Void, Never>?

    /// Captured at setup; a later reveal tells it to drop a pending outside-click rehide.
    var rehideController: RehideController?

    var guardMouseUpState: GuardMouseUpState = .idle

    /// The number of times the manager has been told to stop.
    private var disableCount = 0

    /// Timestamp of the last stopAll() call, used by the health check
    /// to detect a stuck disabled state.
    private var lastStopTimestamp: ContinuousClock.Instant?

    /// Thread-safe lookup table mapping menu bar window IDs to their bounds.
    /// Rebuilt from itemCache whenever it changes, eliminating
    /// per-event Window Server IPC calls during mouse movement.
    ///
    /// The CGEventTap callback reads this on the main run loop and Combine
    /// writes it on the main thread. That guarantee is implicit, so a lock
    /// makes the safety explicit.
    nonisolated let windowBoundsLock = OSAllocatedUnfairLock(
        initialState: [(windowID: CGWindowID, bounds: CGRect)]()
    )

    /// The window ID of the menu bar item the mouse is currently hovering over,
    /// used to detect when the cursor moves to a different item.
    var tooltipHoveredWindowID: CGWindowID?

    /// The ID of the display the mouse was last seen on.
    private var lastMouseScreenID: CGDirectDisplayID?

    /// The pending tooltip show task.
    var tooltipTask: Task<Void, any Error>?

    /// The pending secondary-context-menu reveal task. Holding a reference lets
    /// a subsequent click (right or left) cancel the pre-100ms-delay reveal so
    /// the menu doesn't pop up after the user has already dismissed or moved on.
    var pendingSecondaryContextMenuTask: Task<Void, any Error>?

    /// The control item whose menu a press requested but has not yet released.
    ///
    /// Raised on the release, not the press: the host hands us the press, and
    /// a menu opened during it is dismissed by the release that follows.
    var pendingControlItemContextMenu: (item: ControlItem, location: CGPoint)?

    /// The last visible-control-item rect that was actually on a screen.
    @ObservationIgnored
    var lastUsableVisibleControlItemBounds: CGRect?

    /// Whether the monitors are meant to be listening right now.
    ///
    /// Flipping this brings the NSEvent monitors in line (synchronizeMonitors())
    /// and starts or stops the mouse-moved tap; startAll() and stopAll() own the
    /// nesting that decides when it flips.
    private(set) var isEnabled = false {
        didSet {
            guard isEnabled != oldValue else {
                return
            }
            guard isEnabled else {
                synchronizeMonitors(cause: .disable)
                // Only a tap that exists is stopped; making one just to stop it would open a Mach port.
                if isMouseMovedTapCreated {
                    mouseMovedTap.stop()
                }
                // Presses armed or recorded on a control item get no release once the monitors are down.
                dropControlItemPresses()
                // Forget which display the pointer was last on, so the next enable recomputes it instead of trusting stale geometry.
                lastMouseScreenID = nil
                return
            }
            synchronizeMonitors(cause: .enable)
            // A Zen restore held for a drag the pause unwound runs once the button is up (MB-REV-016b).
            reconcileDragAfterResume()
            // The mouse-moved tap is the expensive one, so it only runs while some setting actually wants a stream of pointer positions.
            if let appState, needsMouseMovedTap(appState: appState) {
                mouseMovedTap.start()
            }
        }
    }

    // MARK: Taps

    /// Follows the pointer itself. This is a listen-only tap rather than an
    /// EventMonitor because mouse-moved events have to be seen even while
    /// another app is tracking the mouse.
    @ObservationIgnored
    private(set) lazy var mouseMovedTap: EventTap = makeMouseMovedTap()

    /// Whether mouseMovedTap has been made, so a stop never makes one.
    @ObservationIgnored private var isMouseMovedTapCreated = false

    private func makeMouseMovedTap() -> EventTap {
        isMouseMovedTapCreated = true
        return EventTap(
            type: .mouseMoved,
            location: .hidEventTap,
            placement: .tailAppendEventTap,
            option: .listenOnly
        ) { [weak self] _, event in
            guard let self, isEnabled else {
                return event
            }

            // Throttling: Only process every 5th event to reduce CPU usage.
            let shouldProcess = mouseMovedThrottleCounter.wrappingAdd(1, ordering: .relaxed).newValue % 5 == 0
            guard shouldProcess else {
                return event
            }

            if let appState {
                guard let screen = NSScreen.screenWithMouseOrMain else {
                    return event
                }
                let screenID = screen.displayID

                if screenID != lastMouseScreenID {
                    lastMouseScreenID = screenID
                    appState.menuBarManager.updateControlItemStates(for: screen)
                }

                activeDisplayWatcher?.check(throttled: true)

                if isMouseInsideMenuBar(screen: screen),
                   let mouseLocation = MouseHelpers.locationCoreGraphics
                {
                    pointerAXCache.refreshForeignWidget(at: mouseLocation)
                    pointerAXCache.refreshDrawnBarIfStale()
                }
                handleShowOnHover(appState: appState, screen: screen)
                handleMenuBarTooltip(appState: appState, screen: screen)
            }
            return event
        }
    }

    /// The taps that filter input (the show-on-click guard, the Clock bridge, the Notification Center shortcut), made
    /// only while this process is trusted for Accessibility (HIDActiveTaps, HIDEventManager+ActiveTaps).
    @ObservationIgnored let activeTaps: HIDActiveTaps

    // MARK: Setup

    /// Wires the manager to the app state and brings its monitors up. Call
    /// once, during app startup.
    func performSetup(with appState: AppState, activeDisplayWatcher: ActiveMenuBarDisplayWatcher) {
        self.appState = appState
        self.activeDisplayWatcher = activeDisplayWatcher
        configuration = appState.settings
        // Outside configureCancellables' appState guard, and after configuration is the app's, so Show on scroll is
        // followed from the settings the app reads.
        startMonitorSettingsObservation()
        menuOpenMonitor = appState.itemManager.menuOpenMonitor
        rehideController = appState.menuBarManager.rehideController
        onScreenItems = appState.itemManager.onScreenItemSnapshot
        startAll()
        synchronizeClockActivationTap()
        synchronizeNotificationCenterHotkeyTap()
        configureCancellables()
        observeAccessibilityTrust()
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.synchronizeNotificationCenterHotkeyTap()
                // The menu bar just changed hands; read the new owner's titles
                // now so the first click on them finds them cached.
                if let pid = NSWorkspace.shared.menuBarOwningApplication?.processIdentifier {
                    self?.pointerAXCache.refreshApplicationMenu(for: pid)
                }
            }
            .store(in: &cancellables)
    }

    /// Whether the section controller could ever ask for a Clock click to be
    /// bridged.
    ///
    /// The tap that does the bridging is an active session-level tap on every
    /// left press, so it is only installed when a real section engine is behind the
    /// controller and Native hiding is off. The stand-in controller answers false for
    /// MenuBarSectionControlling.shouldBridgeClockActivation forever, so
    /// with it the tap would only ever pass events straight through. The
    /// engine's own answer still swings with the assertion state at runtime;
    /// that is decided per click inside the tap, because nothing in here can
    /// learn of an assertion being acquired quickly enough to bring the tap
    /// up before the click that needs it.
    private var canBridgeClockActivation: Bool {
        guard NotificationCenterActivation.isBridgeEnabled(), activeTaps.isTrusted() else { return false }
        return appState.map { ClockBridgeAvailability.isPossible(engineIsOperational: $0.menuBarManager.sectionController.isOperational, nativeHidingActive: $0.menuBarManager.nativeAppHidingExperiment.isActive) } ?? false
    }

    /// Brings the Clock activation tap in line with whether bridging is
    /// possible at all: up when the section engine is real, down otherwise.
    ///
    /// Deliberately independent of isEnabled. The tap stays live across a
    /// stopAll() because it may still owe the system the mouse-up matching
    /// a physical Clock press it swallowed before the pause began.
    /// Without Accessibility nothing is started or made (HIDActiveTaps); a tap kept for an owed mouse-up stays as it is.
    func synchronizeClockActivationTap() {
        let trusted = activeTaps.isTrusted()
        if trusted, canBridgeClockActivation || notificationCenterInput.hasClockPress {
            if let tap = activeTaps.tap(.clockActivation), tap.ensureValid(), !tap.isEnabled {
                tap.start()
            }
        } else if trusted, let tap = activeTaps.existing(.clockActivation), tap.isEnabled {
            tap.stop()
        }
    }

    /// Brings the notification-center hotkey tap in line with whether bridging
    /// is possible at all, mirroring synchronizeClockActivationTap().
    ///
    /// The shortcut is read only while bridging is possible, since each read
    /// syncs the system's preferences. A disabled shortcut leaves the tap down.
    func synchronizeNotificationCenterHotkeyTap() {
        let canBridge = canBridgeClockActivation
        if canBridge {
            updateNotificationCenterHotkeys(SystemNotificationCenterHotkey.shortcuts())
        }
        let hasHotkeys = !notificationCenterHotkeys.isEmpty
        let wanted = ClockBridgeAvailability.wantsHotkeyTap(canBridge: canBridge, hasHotkeys: hasHotkeys, hasHeldKeys: notificationCenterInput.hasHeldKeys)
        if wanted, activeTaps.isTrusted() {
            if let tap = activeTaps.tap(.notificationCenterHotkey), tap.ensureValid(), !tap.isEnabled {
                tap.start()
            }
        } else if let tap = activeTaps.existing(.notificationCenterHotkey), tap.isEnabled {
            tap.stop()
        }
    }

    /// Whether the mouse-moved event tap should be active based on current settings.
    func needsMouseMovedTap(appState: AppState) -> Bool {
        configuration.showOnHover ||
            configuration.showMenuBarTooltips ||
            appState.settings.displaySettings.isAlwaysShowEnabledOnAnyDisplay
    }

    /// Checks the health of event monitors and taps, and attempts
    /// recovery if needed.
    func performHealthCheck() {
        checkMonitorHealth()
        // Stands the filtering taps down without Accessibility, and makes them fresh once it's back.
        checkAccessibilityForTaps(cause: "health check")

        // Keep this tap alive while ordinary HID monitors are paused by a
        // synthetic click/move. It may still owe the system a swallowed mouse-up
        // from the physical Clock click that started the bridge. The same
        // call takes it down again should the controller have stopped being
        // one that can bridge.
        synchronizeClockActivationTap()
        synchronizeNotificationCenterHotkeyTap()

        guard isEnabled else { return }

        if let appState,
           needsMouseMovedTap(appState: appState),
           mouseMovedTap.ensureValid(),
           !mouseMovedTap.isEnabled
        {
            Self.diagLog.warning("mouseMovedTap was valid but not enabled, re-enabling")
            mouseMovedTap.start()
        }
    }

    /// The NSEvent half of the health check, which touches no tap: recovers a stuck disable, then brings the monitors
    /// in line, restarting any macOS silently removed (an accessibility permission change, resource pressure) and
    /// never one that's off for its setting.
    func checkMonitorHealth() {
        // Detect a stuck disabled state. If disableCount > 0 and we've
        // been disabled for longer than any legitimate operation would
        // take (e.g. a move or click), the count is likely imbalanced
        // due to a cancelled Task or unexpected error. Force recovery.
        if !isEnabled, disableCount > 1, let lastStop = lastStopTimestamp {
            let elapsed = now() - lastStop
            // Nested stopAll (count > 1) held past the settle window is almost
            // certainly a leaked pause. A single in-flight move (count == 1)
            // is left alone.
            if elapsed > .seconds(10) {
                Self.diagLog.error(
                    """
                    Event manager stuck in disabled state for \
                    \(elapsed) with disableCount=\
                    \(self.disableCount), forcing recovery
                    """
                )
                disableCount = 0
                isEnabled = true
                lastStopTimestamp = nil
            }
        }
        synchronizeMonitors(cause: .healthCheck)
    }

    // MARK: Start/Stop

    /// Undoes one stopAll().
    ///
    /// Stops nest: the monitors only come back once every outstanding stop has
    /// been matched, so two callers suppressing the manager at the same time
    /// cannot re-enable it behind each other's backs.
    func startAll() {
        if disableCount > 0 {
            disableCount -= 1
        }
        if disableCount == 0 {
            isEnabled = true
            lastStopTimestamp = nil
        }
    }

    /// Suppresses the manager until a matching startAll() arrives, and
    /// abandons whatever hover, guard, or tooltip work was in flight.
    func stopAll() {
        if disableCount == 0 {
            isEnabled = false
        }
        disableCount += 1
        lastStopTimestamp = now()
        hoverRearmTask?.cancel()
        hoverRearmTask = nil
        hoverRearmTaskToken = nil
        hoverTask?.cancel()
        hoverTask = nil
        hoverTaskToken = nil
        pendingHoverAction = nil
        cancelPendingMenuBarClick()
        disarmShowOnClickGuard()
        dismissMenuBarTooltip()
    }

    /// The manager the app builds; tests pass their own configuration, fake monitors and clock, so none of them reads
    /// the user's defaults or installs a monitor.
    init(
        configuration: any MenuBarEngineConfiguration = AppSettings.engineDefaults,
        factory: @escaping HIDMonitorSet.Factory = HIDEventManager.liveMonitor,
        activeTaps: HIDActiveTaps = HIDActiveTaps(),
        now: @escaping @MainActor () -> ContinuousClock.Instant = { .now }
    ) {
        self.configuration = configuration
        monitorFactory = factory
        self.activeTaps = activeTaps
        self.now = now
        installActiveTapHandlers()
    }

    isolated deinit {
        healthCheck?.cancel()
        notificationCenterActivation.cancel()
        hoverSettingsObservationTask?.cancel()
    }
}

// MARK: - EventMonitor Helpers

/// The little bit of vocabulary EventMonitor and EventTap have in common,
/// so that the manager can hold and drive a mixed collection of them.
@MainActor
protocol EventMonitorProtocol {
    /// Whether it is listening now.
    var isRunning: Bool { get }
    func start()
    func stop()
    /// Checks validity and restarts if needed. Returns true if running after call.
    @discardableResult
    func ensureRunning() -> Bool
}

extension EventMonitor: EventMonitorProtocol {}

/// A tap speaks in terms of being enabled rather than started, and its Mach
/// port can be torn down by the system underneath it, so "still running" has
/// to mean both still valid and still switched on.
extension EventTap: EventMonitorProtocol {
    var isRunning: Bool {
        isEnabled
    }

    func start() {
        enable()
    }

    func stop() {
        disable()
    }

    @discardableResult
    func ensureRunning() -> Bool {
        guard ensureValid() else {
            return false
        }
        if !isEnabled {
            enable()
        }
        return true
    }
}
