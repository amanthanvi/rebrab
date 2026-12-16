//
//  AppDelegate.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel
import SwiftUI
import ThawAXCore
import ThawUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let appState = AppState()
    var termination = TerminationAttempt()
    /// Per-item descenders; inert unless the setting is turned on.
    private let notchPanelController = NotchPanelController()
    /// Items modules keep shown with rebrab://reveal-item?hold=true; a module's
    /// holds go when it stops running.
    lazy var heldItemReveals: HeldItemReveals = {
        let holds = HeldItemReveals.make(for: appState.menuBarManager)
        installHoldReleases()
        holds.makeCurrent()
        return holds
    }()

    #if DEBUG
        /// Both Xcode flags count, because previews may use either the preview or playground environment.
        /// The same check puts the app's own status items in a bar of their own (`OwnStatusBar`).
        private var isRunningForPreviews: Bool {
            PreviewRun.isActive(environment: ProcessInfo.processInfo.environment)
        }
    #endif

    // MARK: NSApplicationDelegate Methods

    func applicationWillFinishLaunching(_: Notification) {
        LiveApp.register(self)
        RebrabHUD.menuBarHeight = { $0.getMenuBarHeightEstimate() }
        #if DEBUG
            // Don't perform setup if running as a preview.
            if isRunningForPreviews {
                return
            }
        #endif

        // Another copy must be resolved before this one touches the menu bar, permissions or native hiding.
        guard SingleInstanceGuard.enforce() else { return }

        // Set AX timeouts once at launch before creating elements or running hit-tests.
        configureAXMessagingTimeouts()

        NSSplitViewItem.swizzle()
        MigrationManager().migrateAll()

        startDebugToolsIfNeeded()

        // Descenders observe their setting live and use app state to hit-test on-screen items.
        notchPanelController.performSetup(with: appState, displayInvalidations: appState.displayEnvironment.invalidations)

        // Register rebrab:// early so external tools can trigger background actions; individual actions may activate Rebrab.
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleURLAppleEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
        if SingleInstanceGuard.holdsInstanceLock { installScriptCommands() }
    }

    func applicationDidFinishLaunching(_: Notification) {
        // Hide the main menu's items to add additional space to the
        // menu bar when we are the focused app.
        for item in NSApp.mainMenu?.items ?? [] {
            item.isHidden = true
        }

        // Allow hiding the mouse while the app is in the background
        // to make menu bar item movement less jarring.
        Bridging.setConnectionProperty(true, forKey: "SetsCursorInBackground")

        #if DEBUG
            // A drawing test host needs the real SwiftUI scenes and AppKit menu.
            // It must not open onboarding or start the permission watcher, either
            // of which can take keyboard focus before the first test runs.
            if isRunningForPreviews || TestHosting.isActive(environment: ProcessInfo.processInfo.environment) {
                return
            }
        #endif

        prepareLaunchPaths()
        if SingleInstanceGuard.holdsInstanceLock { UpdateCenter.shared.start() }

        if launchSkippingOnboardingForTesting() {
            return
        }

        switch appState.permissions.permissionsState {
        case .hasAll:
            appState.permissions.diagLog.debug("Passed all permissions checks")
            appState.launch(withPermissions: true)
        case .hasRequired:
            appState.permissions.diagLog.debug("Passed required permissions checks")
            appState.launch(withPermissions: true)
        case .missing:
            appState.permissions.diagLog.debug("Failed required permissions checks")
            appState.launch(withPermissions: false)
        }

        // Share the window's onboarding inputs so the delegate neither opens an empty window nor skips a needed one.
        let stage = appState.onboardingStage()
        if !ReducedModeController.shared.isRunning, stage != .none {
            appState.openPermissionsWindowOnce()
        }
    }

    /// Diagnostic-only focus traces attribute self-deactivation to preceding work.
    func applicationDidBecomeActive(_: Notification) {
        appState.diagLog.debug(
            "focus-trace didBecomeActive uptime=\(ProcessInfo.processInfo.systemUptime) policy=\(NSApp.activationPolicy().rawValue)"
        )
    }

    func applicationDidResignActive(_: Notification) {
        appState.diagLog.debug(
            "focus-trace didResignActive uptime=\(ProcessInfo.processInfo.systemUptime) policy=\(NSApp.activationPolicy().rawValue) frontmostIsSelf=\(NSWorkspace.shared.frontmostApplication == NSRunningApplication.current) stackFrames=\(Thread.callStackSymbols.count)"
        )
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // Background reopens from another app's activation cycle, such as Siri sends, must not steal focus with Settings.
        guard !hasVisibleWindows else { return true }
        guard NSWorkspace.shared.frontmostApplication == NSRunningApplication.current else {
            appState.diagLog.debug("Ignoring reopen: another app is frontmost (likely an activation cycle)")
            return true
        }
        appState.diagLog.debug("Handling reopen from app icon click")
        openSettingsWindowForReopen()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool {
        appState.restoreAccessoryPolicyIfUnused()
        return false
    }

    func applicationSupportsSecureRestorableState(_: NSApplication) -> Bool {
        // This only declares secure coding for restorable state; window
        // restoration itself is switched off per scene in ThawWindow.
        return true
    }

    // MARK: Other Methods

    /// Handles kAEGetURL Apple Events and forwards rebrab:// URLs to handleURL(_:sender:).
    @objc private func handleURLAppleEvent(
        _ event: NSAppleEventDescriptor,
        withReplyEvent _: NSAppleEventDescriptor
    ) {
        guard
            let urlString = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
            let url = URL(string: urlString),
            url.scheme?.lowercased() == Constants.urlScheme
        else { return }

        handleURL(url, sender: SettingsURISender.identify(from: event))
    }

    /// Routes rebrab:// actions and settings requests; requests that need authorization go through handleSettingsURL.
    private func handleURL(_ url: URL, sender: SettingsURISender? = nil) {
        if RestoreFlag.answersForward(url, sender: sender) { return }
        // Nothing below is set up while the reduced mode runs.
        if ReducedModeController.shared.isRunning {
            ReducedModeController.shared.handle(url, senderIsApproved: SettingsURIHandler.isApproved(sender))
            return
        }

        let request = SettingsURIParser.parse(url)
        if request.requiresAuthorization {
            handleSettingsURL(url, request: request, sender: sender)
            return
        }

        switch request.route {
        case .action(.openSettings):
            openSettingsWindow()
        case .action(.itemHints):
            appState.itemHints.toggle()
        case let .action(action):
            // The hotkey's actions, so toggle-layout-editor opens the quick-edit panel, not Settings; Zen refuses a reveal.
            performLinkAction(action)
        default:
            appState.diagLog.warning("Settings URI: route=\(request.route.logToken) reason=unrecognized")
        }
    }

    /// Writes the item dump for an approved sender and returns its path only to a callback that sender handles. The shared
    /// writer refuses while a reveal lock is on (MB-SEC-056).
    private func handleDumpItemsRequest(callback requested: String?, sender: SettingsURISender, deputy: DeputyAdmission?) {
        Self.runDumpItems(deputy: deputy) {
            let callback = ItemEnumerationDump.deliverableCallback(requested) { CallbackRecipient.application(for: $0, sender: sender) }
            if requested != nil, callback == nil {
                appState.diagLog.warning("Settings URI: route=dump-items reason=callback-not-handled-by-sender")
            }
            guard let fileURL = try? MaintenanceTools.writeItemList(), let callback else {
                return
            }
            ItemEnumerationDump.respond(fileURL: fileURL, callback: callback.components, app: callback.app)
        }
    }

    /// Runs a dump's work only while its deputy still stands, checked once more before any of it: a Privacy action may
    /// have ended Menu Bar Access since the request was admitted (#399, #415).
    static func runDumpItems(deputy: DeputyAdmission?, work: () -> Void) {
        guard deputy?.isStillValid() != false else { return }
        work()
    }
}

extension AppDelegate {
    /// Runs a request that needs the Settings URI switch and an approved sender.
    func handleSettingsURL(_ url: URL, request: SettingsURIRequest, sender: SettingsURISender?, gate: SettingsURIHandler.EntryGate = .live) {
        // A built-in trusted sender works out of the box; everyone else needs the feature on.
        guard gate.isEnabled() || gate.isBuiltInTrusted(sender) else {
            appState.diagLog.debug("Settings URI: route=\(request.route.logToken) reason=disabled")
            return
        }
        // Handle version get request without approval (read-only metadata; preserves raw event sender)
        if request.isVersionRead, case let .get(query) = request.route {
            _ = SettingsURIHandler.handleVersionRead(query: query, sender: sender, builtInTrust: { gate.isBuiltInTrusted($0) })
            return
        }

        guard let identity = determineEffectiveSender(url: url, sender: sender) else {
            appState.diagLog.debug("Settings URI: route=\(request.route.logToken) reason=sender-unidentified")
            return
        }

        let isZen = { self.appState.menuBarManager.isZenModeActive }
        // An ordinary Allow's attempt is still owned at the handoff, which checks it once more (#414).
        let consent = SettingsURIHandler.ConsentContext(isEnabled: gate.isEnabled)
        let admission = SettingsURIHandler.admitAndDispatch(request, identity: identity, isZenModeActive: isZen, consent: consent) {
            SettingsURIHandler.admit(forDispatch: request, identity: identity, isZenModeActive: isZen, consent: $0)
        } dispatch: { deputy in
            dispatchAuthorizedRoute(request.route, sender: identity, deputy: deputy, url: url)
        }
        switch admission {
        case .run:
            break
        case let .stop(_, code):
            appState.diagLog.info("Settings URI: route=\(request.route.logToken) reason=\(SettingsURIHandler.admissionStopLogCode(for: code))")
            // A Menu Bar Access route refused for Zen says why at the Mac, once per sender in 10 s; no dialog came up (MB-REV-016b).
            if code == .zenActive, request.deputyRoute != nil { ZenRefusalHUD.shared.show(for: identity) }
        case .authorizedOnly:
            break
        }
    }

    /// Runs a route whose sender passed the whitelist check.
    private func dispatchAuthorizedRoute(_ route: SettingsURIRoute, sender identity: SettingsURISender, deputy: DeputyAdmission?, url: URL) {
        guard let admission = ProfileSwitchAnnouncer.triggerAdmission(route, url: url, sender: identity) else { return }
        switch route {
        case let .set(key, value, displayUUID):
            handleSetRequest(key: key, value: value, displayUUID: displayUUID, sender: identity.bundleIdentifier)
        case let .toggle(key, displayUUID):
            handleToggleRequest(key: key, displayUUID: displayUUID, sender: identity.bundleIdentifier)
        case let .get(query):
            handleGetRequest(query, sender: identity)
        case .revealItem, .releaseItem, .revealSection, .releaseSection, .watchSpaces, .unwatchSpaces, .watchNowPlaying, .unwatchNowPlaying:
            handleHoldRoute(route, sender: identity) // the whole sender: Now Playing watches are keyed by its process
            ProfileSwitchAnnouncer.didDispatchTrigger(admission)
        case let .launcher(operation, query):
            TriggerPauseHost.$profileAdmission.withValue(admission) {
                handleLauncherRequest(LauncherURIRequest(operation: operation, query: query), sender: identity, deputy: deputy)
            }
        case let .proxyPress(bundle):
            handleProxyPressRequest(bundle: bundle, sender: identity.bundleIdentifier, deputy: deputy)
        case .toggleThawBar, .searchPrefilled:
            // One saves the active display's Thaw Bar setting, the other opens search with text an app chose, so both answer to the same gate as set and toggle.
            dispatchAppRoute(route, sender: identity.bundleIdentifier)
        case let .dumpItems(callback):
            handleDumpItemsRequest(callback: callback, sender: identity, deputy: deputy)
        case .authorize, .action, .malformed, .unrecognized:
            break
        }
    }

    /// The sender identified from its code signature, or in DEBUG builds a manual override
    /// that carries no signature and so never matches a stored approval.
    private func determineEffectiveSender(url: URL, sender: SettingsURISender?) -> SettingsURISender? {
        if let sender {
            return sender
        }

        #if DEBUG
            // Debug-only override supports Terminal 'open' testing when sender detection fails.
            if let manualBundleId = TestingLaunchOptions.manualSenderBundleIdentifier(in: url) {
                appState.diagLog.warning("Settings URI: Using DEBUG manual sender override - FOR TESTING ONLY")
                return SettingsURISender.manual(bundleIdentifier: manualBundleId)
            }
        #endif

        return nil
    }

    /// Handles rebrab://set?key=X&value=Y.
    private func handleSetRequest(key: String, value: String, displayUUID: String?, sender: String) {
        if !SettingsURIHandler.handleSet(key: key, value: value, sender: sender, displayUUID: displayUUID) {
            appState.diagLog.warning("Settings URI: route=set key=\(SettingsURIHandler.allowlistedKeyToken(key)) reason=failed")
        }
    }

    /// Handles rebrab://toggle?key=X.
    private func handleToggleRequest(key: String, displayUUID: String?, sender: String) {
        if !SettingsURIHandler.handleToggle(key: key, sender: sender, displayUUID: displayUUID) {
            appState.diagLog.warning("Settings URI: route=toggle key=\(SettingsURIHandler.allowlistedKeyToken(key)) reason=failed")
        }
    }

    /// Handles the launcher operations, including get-appearance.
    /// The work is async because activation and profile layout report an outcome once they finish.
    private func handleLauncherRequest(_ request: LauncherURIRequest, sender: SettingsURISender, deputy: DeputyAdmission?) {
        let state = appState
        Task { await SettingsURIHandler.handleLauncherRequest(request, sender: sender, appState: state, deputy: deputy) }
    }

    /// Handles rebrab://get?key=X&callback=Y for an approved sender.
    private func handleGetRequest(_ query: SettingsURIGetQuery, sender: SettingsURISender) {
        let success = SettingsURIHandler.handleGet(
            key: query.key,
            displayUUID: query.displayUUID,
            callback: query.callback,
            broadcast: query.broadcast,
            requestId: query.requestId,
            recipient: sender
        )

        if !success {
            appState.diagLog.warning("Settings URI: route=get key=\(SettingsURIHandler.allowlistedGetKeyToken(query.key)) reason=failed")
        }
    }

    @objc func openWhatsNewWindow() {
        Task { @MainActor in
            appState.activate(withPolicy: appState.userWindowActivationPolicy)
            appState.openWindow(.whatsNew)
        }
    }

    @objc func openSettingsWindow() {
        appState.prepareSettingsPresentation()
        appState.diagLog.debug("Opening settings window from app icon/dock/menu click")

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(100))
            appState.activate(withPolicy: appState.userWindowActivationPolicy)
            appState.openWindow(.settings)
        }
    }
}
