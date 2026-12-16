//
//  SettingsProcessHost.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3
//

import AppKit
import MenuBarModel

/// Runs Settings in a process of its own, so its memory goes away when the window closes.
/// On unless SettingsInOwnProcess is turned off; the process reads the app's pipe and ends with the app.
@MainActor
final class SettingsProcessHost {
    /// What the app does for the settings process.
    struct AppSide {
        var reloadSettings: () -> Void
        var openInApp: (String) -> Void
        var pageChanged: (String) -> Void
        var quit: () -> Void
        /// Restore the row's section and disclosure before opening the app's Settings window.
        var selectSearchResult: (SearchEntry) -> Void = { _ in }
        /// Each page's live state, commands and reloads.
        var features: [SettingsAppFeature] = []
    }

    /// A started settings process, as the host sees it.
    nonisolated struct Child {
        var processIdentifier: pid_t
        var isRunning: () -> Bool
        var fromChild: FileHandle
        var toChild: FileHandle
    }

    /// An open deferred while the previous generation drains, preserving the original in-app fallback route.
    struct PendingOpen {
        let pane: String
        let simpleMode: Bool
        let fallbackInApp: (@MainActor () -> Void)?
    }

    /// Starts the process with these arguments and calls the handler with its status once it ends.
    typealias Launch = @MainActor (_ arguments: [String], _ onEnd: @escaping @Sendable (Int32) -> Void) throws -> Child

    let app: AppSide
    /// Requests a page answers in the same turn, such as an approval edit (#425); SettingsProcessHost+Requests.
    let immediateRequests: [String: (Data) throws -> Data]
    private let isEnabledNow: @MainActor () -> Bool
    private let launchChild: Launch
    let drainTimeout: Duration
    private let maximumQueuedInputBytes: Int
    /// The link's frame ceiling; tests pass a small one (#425).
    private let maximumLineBytes: Int
    private let now: @MainActor () -> ContinuousClock.Instant
    private let sleepUntil: SettingsLinkEndpoint.SleepUntil
    /// Each generation's import handoff directory (#428); SettingsProcessHost+Handoff.
    let handoffs: SettingsLinkHandoffs
    var child: Child?
    /// Counts the launches, so a process that ends after another has started is not taken for it.
    var generation = 0
    var link: SettingsLinkEndpoint?
    /// A terminated process's link kept alive until its queued messages drain through EOF.
    var retiringLink: SettingsLinkEndpoint?
    var retiringGeneration: Int?
    var retiringDrainTask: Task<Void, Never>?
    /// Host-lifetime shutdown flag set once `.quit` arrives on either route (safe because termination is never cancelled;
    /// a future cancellable quit would need to reset it).
    var deliveredQuit = false
    /// An open requested while the previous generation is draining; merged into one launch once drain ends without `.quit`.
    var pendingOpen: PendingOpen?
    /// Whether messages still reach the settings process.
    var isLinked: Bool {
        link != nil
    }

    var statusWatches = [Task<Void, Never>]()
    /// Waits for the app's window to become key; a later window or the process ending cancels it.
    var shownInAppWait: Task<Void, Never>?
    let diagLog = DiagLog(category: "SettingsProcessHost")
    /// Where the settings process's window was when it handed a pane over, for the app's window to open there.
    private var handedOverFrame: CGRect?
    /// Per-generation ordered deduplicated targets requested before that child proves it accepted its parent.
    /// Kept until confirmed by an authenticated child, opened in-app by the host, or handed to caller fallback.
    var unconfirmedGenerations: [Int: UnconfirmedGeneration] = [:]
    /// Latched whenever a settings child exits with `EX_NOPERM`, avoiding doomed respawns.
    var childAuthRefusedThisLaunch = false

    /// Callers injecting a custom `now` clock must also inject a matching `sleepUntil` sleeper.
    init(
        app: AppSide,
        isEnabled: @escaping @MainActor () -> Bool = { SettingsProcessHost.isEnabledInDefaults() },
        launch: @escaping Launch = SettingsProcessHost.launchExecutable,
        childArguments: [String] = TestingLaunchOptions.settingsChildArguments(from: ProcessInfo.processInfo.arguments),
        drainTimeout: Duration = .milliseconds(500),
        maximumQueuedInputBytes: Int = SettingsLinkEndpoint.maximumQueuedInputBytes,
        maximumLineBytes: Int = SettingsLinkMessage.maximumLineBytes,
        now: @escaping @MainActor () -> ContinuousClock.Instant = { .now },
        sleepUntil: @escaping SettingsLinkEndpoint.SleepUntil = { try await Task.sleep(until: $0, clock: .continuous) },
        handoffRoot: URL? = nil,
        tokenGenerator: @escaping () -> UUID = UUID.init
    ) {
        handoffs = SettingsLinkHandoffs(root: handoffRoot, makeToken: tokenGenerator)
        precondition(maximumLineBytes >= SettingsLinkMessage.minimumLineBytes, "a line limit must fit the fixed failure replies")
        self.app = app
        self.maximumLineBytes = maximumLineBytes
        let immediate = app.features.flatMap { Array($0.immediateRequests) }
        let asyncNames = Set(app.features.flatMap { $0.requests.keys })
        precondition(asyncNames.isDisjoint(with: immediate.map { $0.key }))
        immediateRequests = Dictionary(uniqueKeysWithValues: immediate.map { ($0.key, $0.value) })
        isEnabledNow = isEnabled
        self.drainTimeout = drainTimeout
        self.maximumQueuedInputBytes = maximumQueuedInputBytes
        self.now = now
        self.sleepUntil = sleepUntil
        // The app's testing arguments go after the pane (TestingLaunchOptions.settingsChildArguments).
        launchChild = { try launch($0 + childArguments, $1) }
    }

    /// Never in the settings process itself, which shows its own windows, nor in a unit-test run.
    static func isEnabledInDefaults(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        isEnabled(
            settingOn: Defaults.bool(forKey: .settingsInOwnProcess),
            isSettingsProcess: SettingsProcessApp.isRequested,
            isTestHost: TestHosting.isActive(environment: environment)
        )
    }

    /// Shows Settings in its own process. Returns false when the app should show it instead.
    func show(pane: String, simpleMode: Bool, fallbackInApp: (@MainActor () -> Void)? = nil) -> Bool {
        guard SettingsProcessRoute.runsInOwnProcess(pane: pane, simpleMode: simpleMode, isEnabled: isEnabledNow()) else {
            resolveTarget(pane)
            return false
        }
        if deliveredQuit {
            if child != nil, !(child?.isRunning() == true) {
                beginRetire(generation: generation)
            }
            return true
        }
        // Reuse requires both a running child and a usable link; a failed write or closed link falls through to retire.
        if let child, child.isRunning(), let link, link.acceptsRequests {
            link.send(.show(pane: pane))
            if link.acceptsRequests {
                if unconfirmedGenerations[generation] != nil {
                    recordPendingTarget(pane, for: generation)
                }
                yieldActivation(to: child.processIdentifier)
                return true
            }
        }
        // A stopped or send-failed child may still have unread terminal input (.quit, .settingsChanged); drain before replacing.
        if child != nil {
            beginRetire(generation: generation)
        }
        // A running child takes targets ahead of the latch; with none running, an exit 77 this launch keeps Settings in the app.
        guard !childAuthRefusedThisLaunch else {
            resolveTarget(pane)
            return false
        }
        if retiringGeneration != nil {
            if !deliveredQuit {
                pendingOpen = PendingOpen(pane: pane, simpleMode: simpleMode, fallbackInApp: fallbackInApp)
            }
            return true
        }
        return launch(pane: pane)
    }

    private func launch(pane: String) -> Bool {
        let launched = generation + 1
        let child: Child
        let token = handoffs.create(generation: launched)
        do {
            child = try launchChild([SettingsProcessRoute.launchArgument, pane] + SettingsLinkVersion.arguments() + token) { [weak self] status in
                Task { @MainActor in self?.ended(generation: launched, status: status) }
            }
        } catch {
            handoffs.release(generation: launched)
            // The caller will immediately open `pane` in-app, so mark it resolved across earlier generations.
            resolveTarget(pane)
            diagLog.error("Couldn't start the settings process: \(error)")
            return false
        }
        generation = launched
        self.child = child
        recordPendingTarget(pane, for: launched)
        weak var weakEndpoint: SettingsLinkEndpoint?
        let endpoint = SettingsLinkEndpoint(
            input: child.fromChild,
            output: child.toChild,
            maximumLineBytes: maximumLineBytes,
            maximumQueuedInputBytes: maximumQueuedInputBytes,
            disconnectsPipesOnForcedClose: true,
            now: now,
            sleepUntil: sleepUntil,
            onSendFailure: { [weak self] in
                guard let endpoint = weakEndpoint else { return }
                self?.sendFailed(on: endpoint, generation: launched)
            },
            onMessage: { [weak self] message in
                guard let endpoint = weakEndpoint else { return }
                self?.receive(message, from: endpoint, generation: launched)
            },
            onClose: { [weak self] in
                guard let endpoint = weakEndpoint else { return }
                self?.linkClosed(from: endpoint, generation: launched)
            }
        )
        weakEndpoint = endpoint
        link = endpoint
        watchStatuses()
        yieldActivation(to: child.processIdentifier)
        diagLog.info("Started the settings process (pid \(child.processIdentifier)) on \(pane)")
        return true
    }

    /// Tells a settings process that handed a pane over that the app's window is up, once that
    /// window is key, so the process closes its own window only then.
    func appWindowOpened(_ window: NSWindow) {
        if let frame = handedOverFrame {
            handedOverFrame = nil
            window.setFrame(frame, display: false)
        }
        shownInAppWait?.cancel()
        shownInAppWait = nil
        guard link != nil else { return }
        let becameKey = NotificationCenter.default.notifications(named: NSWindow.didBecomeKeyNotification, object: window)
        guard !window.isKeyWindow else {
            link?.send(.shownInApp)
            return
        }
        shownInAppWait = Task { @MainActor [weak self] in
            for await _ in becameKey {
                self?.link?.send(.shownInApp)
                break
            }
            if !Task.isCancelled {
                self?.shownInAppWait = nil
            }
        }
    }

    /// The process closed its end, so nothing more is sent to it. Overflow also disconnects the child transport.
    private func linkClosed(from endpoint: SettingsLinkEndpoint, generation closed: Int) {
        guard closed == generation, endpoint === link else { return }
        link = nil
        handoffs.release(generation: closed)
        if endpoint.didOverflow {
            diagLog.warning("Settings link input queue overflowed; disconnecting child")
            retireDisconnectedChild()
        }
    }

    func receiveActive(_ message: SettingsLinkMessage, from endpoint: SettingsLinkEndpoint, generation from: Int) {
        switch message {
        case .settingsChanged:
            reloadingActiveLink {
                app.reloadSettings()
                app.features.forEach { $0.reload() }
            }
        case let .openInApp(pane, frame, row):
            handedOverFrame = frame
            if let row, let entry = SearchIndex.entry(withID: row), entry.pane.rawValue == pane {
                app.selectSearchResult(entry)
            }
            app.openInApp(pane)
        case let .pageChanged(pane):
            app.pageChanged(pane)
        case .quit:
            deliveredQuit = true
            pendingOpen = nil
            app.quit()
        case let .command(name, payload):
            let origin = SettingsCommandOrigin { [weak self] in
                self?.isCurrentRequestEndpoint(endpoint, generation: from) == true
            }
            run(name, payload, from: origin)
        case let .storeChanged(store):
            reloadingActiveLink { app.features.forEach { $0.stores[store]?() } }
        case let .request(id, name, payload):
            answer(id, name, payload, from: endpoint, generation: from)
        case .show, .shownInApp, .status, .reply:
            break
        }
    }

    func reloadingActiveLink(_ body: () -> Void) {
        if let link {
            link.reloading(body)
        } else {
            body()
        }
    }

    private func run(_ command: String, _ payload: Data, from origin: SettingsCommandOrigin) {
        let handlers = app.features.compactMap { $0.commands[command] }
        let originHandlers = app.features.compactMap { $0.originCommands[command] }
        if handlers.isEmpty, originHandlers.isEmpty {
            diagLog.warning("The settings process asked for \(command), which no page runs")
        }
        handlers.forEach { $0(payload) }
        originHandlers.forEach { $0(payload, origin) }
    }
}

extension SettingsProcessHost {
    /// Sends a page's live state to the settings process, for state no observation reads.
    @discardableResult
    func send(status topic: String, payload: Data) -> SendResult {
        link?.sendResult(.status(topic: topic, payload: payload)) ?? .closed
    }

    /// Tells the settings process the app saved a store kept outside the defaults.
    func saved(store: String) {
        link?.send(.storeChanged(store: store))
    }

    /// Launches the open deferred behind a drain, or opens it in the app when the route refuses, an exit 77 latched
    /// during the drain, or the launch fails; the fallback resolves the pane so no generation's exit 77 opens it again.
    func completeDeferredOpen(_ pending: PendingOpen) {
        let shouldLaunch = SettingsProcessRoute.runsInOwnProcess(
            pane: pending.pane,
            simpleMode: pending.simpleMode,
            isEnabled: isEnabledNow()
        )
        if !shouldLaunch || childAuthRefusedThisLaunch || !launch(pane: pending.pane) {
            resolveTarget(pending.pane)
            if let fallback = pending.fallbackInApp {
                fallback()
            } else {
                app.openInApp(pending.pane)
            }
        }
    }

    /// Sends each page's live state now and whenever it changes, leaving out a payload already sent.
    fileprivate func watchStatuses() {
        statusWatches = app.features.flatMap(\.statuses).map { topic, payload in
            Task { @MainActor [weak self] in
                var sent: Data?
                for await data in Observations({ payload() }) {
                    guard let data, data != sent else { continue }
                    let result = self?.link?.sendResult(.status(topic: topic, payload: data))
                    if SettingsLinkBudget.settles(result) { sent = data }
                }
            }
        }
    }

    /// The system may hold back activation for a process the user didn't start.
    fileprivate func yieldActivation(to processIdentifier: pid_t) {
        if let app = NSRunningApplication(processIdentifier: processIdentifier) {
            NSApp.yieldActivation(to: app)
        }
    }
}
