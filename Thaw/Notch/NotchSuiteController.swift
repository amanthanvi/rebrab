//
//  NotchSuiteController.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import MenuBarModel
import NotchAudio
import NotchCoreUI
import NotchIsland
import NotchNowPlaying
import Observation

/// The app's glue for the notch suite (ADR 0016 §1, §7): the master switch, the Island,
/// the modules and their contexts, safe mode, and the extension-point hosts.
///
/// With the suite off nothing runs: no window, no observer, no module. Safe mode still
/// reads last launch's markers at every launch, so a marker is never counted late.
@MainActor
@Observable
final class NotchSuiteController {
    let settings: NotchSettings
    let safeMode: NotchSafeMode

    /// The modules running now.
    var running: [ModuleID: any NotchModule] = [:]
    @ObservationIgnored var moduleAccess: [ModuleID: NotchModuleAccess] = [:]
    let artworkBudget = ArtworkBudget()
    var artworkLookup: ArtworkLookup?
    /// Modules turned off because their start threw this session.
    var failedModules: Set<ModuleID> = []
    /// Whether the Island is up.
    private(set) var isRunning = false
    /// Whether anything drawn follows the status items: a shown capsule, one waiting for room,
    /// or a live right ear. Observed, so the item observation costs nothing while it is false.
    var followsItems = false
    @ObservationIgnored var capsuleWaitsForRoom = false
    @ObservationIgnored var waitingCapsuleScreens: [NSScreen] = []
    /// Whether notched displays get the Floating Capsule, from the Debug launch option; tests set it.
    @ObservationIgnored var forcesCapsule = TestingLaunchOptions.forcesNotchCapsule
    /// A screen's frame for the Island; tests move it off every display, so nothing draws on one.
    @ObservationIgnored var islandScreenFrame: (NSScreen) -> CGRect = { $0.frame }

    /// Rects reveals ignore, in AppKit coordinates. Empty while the suite is off.
    @ObservationIgnored private(set) var revealExclusionRects: [CGRect] = []

    /// Reads a permission's status without asking; replaced by the app's permission code.
    @ObservationIgnored var permissionStatus: (NotchPermission) -> NotchPermissionStatus = { _ in .unknown }
    /// Asks for a permission; replaced by the app's permission code.
    @ObservationIgnored var requestPermission: (NotchPermission) async -> Bool = { _ in false }
    /// Reports the Mac losing its network and getting one back, for a module that listens; tests replace it.
    @ObservationIgnored var observeNetworkRoute: (@escaping @MainActor (Bool) -> Void) -> () -> Void = { NotchNetworkRoute.observe(handler: $0) }

    @ObservationIgnored weak var appState: AppState?
    @ObservationIgnored var island: IslandController?
    @ObservationIgnored var store = ActivityStore()
    /// Whether the active Focus quiets the notch. Observed, for Settings.
    let focusQuiet: NotchFocusQuiet
    /// The first-run tour (NS-SURF-017), and Settings' replay of it.
    let tour: NotchTourController
    @ObservationIgnored var observers: [Task<Void, Never>] = []
    @ObservationIgnored var cancellables = Set<AnyCancellable>()
    /// The settled menu frames the left ear and the Floating Capsule read.
    @ObservationIgnored let menuFrames: NotchMenuFrames
    /// The reservation the item manager last balanced overflow for; empty while the suite is off.
    @ObservationIgnored var lastReservation: [CGRect] = []
    @ObservationIgnored var markerClears: [ModuleID: Task<Void, Never>] = [:]
    @ObservationIgnored var expiryTask: Task<Void, Never>?
    /// Starts the modules safe mode staged, one at a time; other modules wait for it.
    @ObservationIgnored var stagingTask: Task<Void, Never>?
    /// Clears the shell's first-show marker if the first show never finished.
    @ObservationIgnored var firstShowClear: Task<Void, Never>?
    /// Whether an Island panel has shown this launch; only the first show is marked.
    @ObservationIgnored var hasShownPanel = false
    /// Each outstanding first-show order-in and the modules it has drawn.
    @ObservationIgnored var firstShowModulesByOrderIn: [UUID: Set<ModuleID>] = [:]
    /// The modules whose start marker is live, in their first 30 s.
    @ObservationIgnored var startMarked: Set<ModuleID> = []
    /// Whether the Island is kept from showing anything, after a first show that didn't finish
    /// while modules were starting, until the staged modules have each cleared their markers.
    /// Observed, for the notice in Settings.
    private(set) var isHoldingShows = false
    /// The HUDs' admission watchers (S10), told whenever an input changes.
    @ObservationIgnored var hudInputHandlers: [UUID: @MainActor (HUDInputKind) -> Void] = [:]
    var hotkeys: [String: Hotkey] = [:]
    @ObservationIgnored var hotkeyActionMap: [ObjectIdentifier: String] = [:]
    /// The running modules the shortcuts were last built for.
    @ObservationIgnored var hotkeyModules: Set<ModuleID> = []
    @ObservationIgnored private var isSetUp = false
    /// The "Under the notch" page's own state (NS-SURF-019).
    @ObservationIgnored var underTheNotch = UnderTheNotchState()
    @ObservationIgnored var beforeTermination: (@MainActor () -> Void)? // first in prepareForTermination: the Now Playing quit delete

    static let diagLog = DiagLog(category: "NotchSuite")

    /// The modules this controller can run: the registry's offered ones in the app.
    let registry: NotchModuleRegistry
    var modules: [NotchModuleEntry] { registry.modules }
    /// Waits as long as a module, or an unfinished first show, runs before its safe-mode marker
    /// clears: 30 s in the app, a clock the test drives in tests. Returns early when cancelled.
    let markerWait: @MainActor () async -> Void
    /// The screens the Island draws on: by default the display choice's (islandScreens()).
    let screens: (@MainActor () -> [IslandScreen])?
    /// Whether performSetup wires the system's permission checks and requests. Tests pass false
    /// and keep their own, so no test can show a real permission prompt.
    let usesSystemPermissions: Bool

    init(
        settings: NotchSettings = NotchSettings(),
        safeMode: NotchSafeMode = NotchSafeMode(),
        modules: [NotchModuleEntry] = NotchModuleRegistry.offered,
        offersUnderTheNotch: Bool = NotchModuleRegistry.current.underTheNotch,
        markerWait: @escaping @MainActor () async -> Void = { try? await Task.sleep(for: .seconds(30)) },
        screens: (@MainActor () -> [IslandScreen])? = nil,
        menuFrames: NotchMenuFrames = NotchMenuFrames(),
        usesSystemPermissions: Bool = true,
        focusQuiet: NotchFocusQuiet = NotchFocusQuiet(),
        tour: NotchTourController = NotchTourController(startsWithSuite: TestingLaunchOptions.startsNotchTour)
    ) {
        self.focusQuiet = focusQuiet
        self.tour = tour
        self.menuFrames = menuFrames
        self.settings = settings
        self.safeMode = safeMode
        registry = NotchModuleRegistry(modules: modules, underTheNotch: offersUnderTheNotch)
        self.markerWait = markerWait
        self.screens = screens
        self.usesSystemPermissions = usesSystemPermissions
    }

    // MARK: Lifecycle

    /// Reads safe mode's markers and follows the switch from now on. Runs once, at bootstrap.
    func performSetup(with appState: AppState) {
        guard !isSetUp else { return }
        isSetUp = true
        self.appState = appState
        safeMode.beginLaunch()
        if !safeMode.newlyBlamed.isEmpty {
            Self.diagLog.warning("notch: safe mode keeps \(safeMode.newlyBlamed.joined(separator: ", ")) off after two crashes in a row")
        }
        // Keep the saved switch for a later build. An empty tray needs no hooks or permissions.
        guard registry.isAvailable else { return }
        appState.hidEventManager.revealExclusion = { [weak self] in self?.revealExclusionRects ?? [] }
        if usesSystemPermissions {
            permissionStatus = { NotchPermissionAccess.status($0) }
            let screenRecording = appState.permissions.screenRecording
            requestPermission = { await NotchPermissionAccess.request($0, screenRecording: screenRecording) }
        }
        settings.onChange = { [weak self] in self?.apply() }
        settings.observeReset()
        wireTour()
        apply()
    }

    /// Brings the running state in line with the settings.
    func apply() {
        guard isSetUp, registry.isAvailable else { return }
        // Look at the open page before module or screen refresh replaces a removed selection.
        underTheNotchSettingChanged()
        if settings.isEnabled, !safeMode.isShellKeptOff {
            startSuite()
            island?.traySettings = settings.traySettings
            island.map(applyIslandSettings)
            // The display choice or the capsule switch may have changed.
            island?.refreshScreens()
            syncModules()
            island?.refreshPages()
            rearbitrate()
        } else {
            stopSuite()
        }
        reservationMayHaveChanged()
        tour.suiteEnabled(isRunning)
    }

    /// Runs the module lifecycle without an Island or app state, for tests: reads the markers,
    /// then starts what the settings ask for.
    func startForTesting() {
        guard !isSetUp else { return }
        isSetUp = true
        isRunning = true
        safeMode.beginLaunch()
        syncModules()
    }

    private func startSuite() {
        guard !isRunning, let appState else { return }
        safeMode.markStarting(SafeModeLedger.shell)
        let island = IslandController(
            content: islandContent(),
            traySettings: settings.traySettings,
            screens: screens ?? { [weak self] in self?.islandScreens() ?? [] },
            visibility: { [weak appState] screen in
                guard let menuBarManager = appState?.menuBarManager else { return .shown }
                return IslandVisibility.decide(
                    isBarVisible: screen.isSystemMenuBarVisible(),
                    isAutoHideOn: menuBarManager.isMenuBarHiddenBySystem || menuBarManager.isMenuBarHiddenBySystemUserDefaults,
                    isFullscreenSpace: OverlaySpaceLookup.isFullscreenSpace(on: screen)
                )
            }
        )
        island.onVisibleContentChange = { [weak self] in self?.artworkLookup?.update() }
        island.onExcludedRectsChange = { [weak self] rects in self?.revealExclusionRects = rects }
        island.onStateChange = { [weak self] displayID, state in
            Self.diagLog.debug("notch: display \(displayID) is \(state.rawValue)")
            self?.trayStateChanged(on: displayID, isTrayOpen: state == .expanded)
            self?.updateFollowsItems()
            self?.hudInputsChanged(.refresh)
        }
        island.onPanelWillShow = { [weak self] orderIn, modules in self?.markFirstShow(orderIn: orderIn, drawing: modules) }
        island.onPanelDidShow = { [weak self] orderIn in self?.finishFirstShow(orderIn: orderIn) }
        let navigation = appState.navigationState
        island.isOpeningBlocked = { [weak self] in
            self?.isHoldingShows == true || navigation.isSearchPresented || navigation.isThawBarPresented
        }
        island.acceptsDrops = { [weak self] in
            self?.running.values.contains { type(of: $0).acceptsDrops } ?? false
        }
        self.island = island
        wireDisplays(island)
        isHoldingShows = safeMode.holdsFirstShow
        island.start()
        store = ActivityStore()
        startQuiet()
        store.setSurfaces(island.surfaces, inputs: arbitrationInputs)
        observeEnvironment(appState)
        isRunning = true
        observeDisplays(appState)
        // The shell's windows are up. Its marker goes before any module starts, so a surviving
        // one always means the shell; the first panel's show has a marker of its own.
        safeMode.clear(SafeModeLedger.shell)
        Self.diagLog.info("notch: suite on, \(island.surfaces.count) notched display(s)")
    }

    private func stopSuite() {
        underTheNotchDidDisappear()
        stagingTask?.cancel()
        stagingTask = nil
        for id in Array(running.keys) {
            stopModule(id)
        }
        defer { rebuildHotkeysIfNeeded() }
        guard isRunning else { return }
        for task in observers {
            task.cancel()
        }
        observers.removeAll()
        cancellables.removeAll()
        expiryTask?.cancel()
        focusQuiet.stop()
        island?.stop()
        island = nil
        menuFrames.reset()
        followsItems = false
        capsuleWaitsForRoom = false
        waitingCapsuleScreens = []
        firstShowClear?.cancel()
        firstShowClear = nil
        safeMode.clear(SafeModeLedger.firstShow)
        firstShowModulesByOrderIn = [:]
        revealExclusionRects = []
        isRunning = false
        Self.diagLog.info("notch: suite off")
    }

    /// Rechecks after Space and screen changes, and follows the bar's auto-hide and the
    /// active Space. Nothing here polls.
    private func observeEnvironment(_ appState: AppState) {
        observers.append(appState.spaceChanges.activeSpaceTask(debounce: .milliseconds(100)) { [weak self] _ in
            self?.island?.scheduleVisibilityRechecks()
        })
        let menuBarManager = appState.menuBarManager
        observers.append(Task { [weak self] in
            for await _ in Observations({ (menuBarManager.isMenuBarHiddenBySystem, menuBarManager.isMenuBarHiddenBySystemUserDefaults) }) {
                self?.island?.refreshVisibility()
            }
        })
        observers.append(Task { [weak self, weak appState] in
            var last: CGSSpaceID?
            for await space in Observations({ appState?.activeSpace }) {
                // An unchanged Space can come round again, and a recheck makes the HUDs' admission
                // unknown for 1.2 s (S10 plan §4): only a new Space moves the bar.
                guard let spaceID = space?.spaceID, spaceID != last else { continue }
                last = spaceID
                self?.island?.scheduleVisibilityRechecks()
                // "The display in use" follows the active bar across Spaces too.
                self?.island?.refreshScreens()
            }
        })
        observePanels(appState.navigationState)
        observeHUDSignals(appState)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .debounce(for: .milliseconds(200), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, let island else { return }
                island.refreshScreens()
                island.scheduleVisibilityRechecks()
                store.setSurfaces(island.surfaces, inputs: arbitrationInputs)
                showArbitration()
                // A display that came has no settled menu frame yet.
                settleMenuFrames()
                reservationMayHaveChanged()
            }
            .store(in: &cancellables)
    }

    // MARK: Island content

    private func islandContent() -> IslandContent {
        IslandContent(
            compactView: { [weak self] activity, lane in self?.compactView(for: activity, lane: lane) },
            bannerView: { [weak self] activity in self?.running[activity.module]?.bannerView(for: activity) },
            pages: { [weak self] in self?.trayPages ?? [] },
            defaultPage: { [weak self] in self?.settings.defaultPage },
            dropPage: { [weak self] in self?.dropPage },
            previewView: { [weak self] activity in self?.running[activity.module]?.previewView(for: activity) },
            previewable: { $0.module != NotchTour.activityModule },
            emptyTrayMessage: String(localized: "Turn on modules in \(Constants.displayName) Settings › Notch."),
            accessibilityLabel: String(localized: "Notch tray")
        )
    }
}

// MARK: Showing

extension NotchSuiteController {
    /// Sends the arbiter's answer to the Island, or nothing while shows are held.
    func showArbitration() {
        island?.update(arbitration: isHoldingShows ? .empty : store.arbitration)
        artworkLookup?.update()
        updateFollowsItems()
    }

    /// Ends the hold once staging has finished: each staged module ran alone until its marker
    /// cleared, so the next first show happens with none of them alive and a crash then names
    /// the shell (ADR 0016 §1). Never while the suite is off or stopping: a hold that the
    /// switch interrupted resumes when the suite starts again.
    func releaseShowHoldIfReady() {
        guard isHoldingShows, isRunning, stagingTask == nil else { return }
        isHoldingShows = false
        safeMode.finishedHoldingFirstShow()
        Self.diagLog.info("notch: modules are past their start; the Island shows again")
        showArbitration()
    }
}

extension NotchSuiteController {
    /// Closes any open tray.
    func closeTray() {
        island?.closeTray()
    }

    /// Opens the tray on the pointer's screen, or closes it there, for the shortcut and menu.
    func toggleTray() {
        island?.toggleTray(holdFor: settings.shortcutHold())
    }

    /// A module's own shortcut (NS-SHELF-010): opens the tray on that module's page, or closes it,
    /// with the hold for that page. Nothing while the module isn't running or
    /// offers no page.
    func toggleTray(onPageOf id: ModuleID) {
        guard let module = running[id], module.trayPage != nil else { return }
        island?.toggleTray(holdFor: settings.shortcutHold(for: id), page: id)
    }
}

// MARK: Termination

extension NotchSuiteController {
    /// Stops every module and clears every marker, on a clean quit. Any MediaRemote adapter child is ended
    /// before this returns, since a restart exits without posting `willTerminateNotification`.
    func prepareForTermination() {
        beforeTermination?() // first, set up or not: before `stopSuite()` can have the writer write `off`
        defer { PosixAdapterLauncher.stopAllSynchronously() }
        // A launch that never read last launch's markers (one stopped at onboarding) leaves them for the next.
        guard isSetUp else { return }
        settings.endResetObservation()
        settings.onChange = nil
        stopSuite()
        safeMode.clearAll()
    }
}
