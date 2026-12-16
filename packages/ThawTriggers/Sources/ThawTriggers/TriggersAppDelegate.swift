//
//  TriggersAppDelegate.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import os
import SwiftUI
import ThawModuleKit
import TriggersCore

/// Watches the Mac for each trigger's condition and asks Rebrab to show items, open the hidden section or
/// switch profile. Rebrab launches it in the background; opening it shows the Triggers window.
@MainActor
final class TriggersAppDelegate: NSObject, NSApplicationDelegate {
    private static nonisolated let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Rebrab Triggers", category: "App")
    /// What Rebrab's Focus filter posts as a Focus turns on and off.
    private static let focusFilterNotifications = [
        Notification.Name("com.amanthanvi.rebrab.focusFilterActivated"),
        Notification.Name("com.amanthanvi.rebrab.focusFilterDeactivated"),
    ]

    private var manager: TriggersManager?
    private let itemSource = ThawItemSource()
    private let profileSource = ThawProfileSource()
    private var window: ModuleWindowController?
    private var sources: SystemTriggerSources?
    private var observers: [NSObjectProtocol] = []
    private var eventBridge: TriggersHostEventBridge?
    private var runningAppsObservation: NSKeyValueObservation?
    private var itemRefresh: Task<Void, Never>?
    /// Rebrab said it is quitting: nothing more is sent to it, since it would be lost or start it again.
    private var isHostQuitting = false
    private let quit = TriggerQuit()

    private let hostBundleIdentifier = ModuleLaunchEnvironment.hostBundleIdentifier()
    private lazy var hostLink = ModuleHostLink(hostBundleIdentifier: hostBundleIdentifier)
    /// Quits the module when the Rebrab that launched it ends, even without its quit notice.
    private var hostWatch: ModuleHostWatch?
    private var terminationSignal: DispatchSourceSignal?

    /// Terminates this module when Rebrab quits (test seam for verifying hand-launched termination).
    var terminateForHostQuit: @MainActor () -> Void = { NSApp.terminate(nil) }

    func applicationDidFinishLaunching(_: Notification) {
        terminationSignal = BoundedCommand.stopOnSIGTERM()
        TriggerStore.importFromThaw(into: .standard, hostDefaults: hostDefaults)
        // Armed first, as in Widgets and Scripts: a Rebrab that is already gone ends the module before it starts anything.
        hostWatch = ModuleHostWatch.endWithHost(hostBundleIdentifier: hostBundleIdentifier) { [weak self] in self?.hostIsGoing() }
        let manager = TriggersManager()
        let sources = SystemTriggerSources(hostFocusNotifications: Self.focusFilterNotifications) { [weak self] in self?.send($0) }
        self.manager = manager
        self.sources = sources
        sources.maySampleScripts = { [weak self] in self?.hasLiveEpoch == true }
        // Listening starts before the first look at the key, so a ping that lands in between isn't missed.
        observeImportedDrafts()
        manager.adoptImportedDrafts(from: hostDefaults)
        wireRequests()
        manager.start(
            sources: sources,
            outputs: outputs(),
            awaitsProfileReport: true,
            synchronize: { [weak self] in self?.eventBridge?.synchronize($0, desired: $1, eligibility: $2) },
            wantsItems: { [weak self] in self?.itemSource.refresh() }
        )
        _ = wireHostIntegration(manager: manager, hostBundleIdentifier: hostBundleIdentifier)
        traceForTesting(manager)
        observeAppChanges()
        itemSource.refresh()
        profileSource.refresh()
        window = ModuleWindowController(
            title: String(localized: "Triggers"),
            styleMask: [.titled, .closable, .miniaturizable, .resizable]
        ) { [itemSource, profileSource] in
            TriggersView(manager: manager, itemSource: itemSource, profileSource: profileSource)
                .environment(\.bluetoothSource, .live)
        }
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        showWindow()
        return false
    }

    func application(_: NSApplication, open urls: [URL]) {
        for url in urls {
            if let reply = ThawItemList.reply(fromCallback: url) {
                itemSource.receive(reply)
            } else if let listing = ThawProfileReplies.listing(fromCallback: url) {
                profileSource.receive(listing)
            } else if let applied = ThawProfileReplies.applied(fromCallback: url) {
                receive(applied)
            }
        }
    }

    /// A standalone quit may restore a live override. A host stop revokes enrollment, so it cannot.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if quit.isPending { return .terminateLater }
        guard !isHostQuitting, let eventBridge, let restore = manager?.stopForQuit(on: eventBridge),
              eventBridge.isCurrent(restore.wire) else { return .terminateNow }
        forgetItemRequest()
        quit.begin(
            restore,
            isCurrent: { [weak self] wire in self?.isHostQuitting == false && eventBridge.isCurrent(wire) },
            send: { [weak self] in self?.send($0) },
            reply: { sender.reply(toApplicationShouldTerminate: true) }
        )
        return .terminateLater
    }

    func applicationWillTerminate(_: Notification) {
        eventBridge?.stop()
        manager?.stop(restoringProfile: false)
        BoundedCommand.terminateAll()
        hostLink.waitForPendingSends()
    }

    // MARK: Requests to Rebrab

    private func wireRequests() {
        itemSource.request = { [weak self] requestID in
            guard let scheme = Bundle.main.bundleIdentifier?.lowercased() else { return }
            self?.send(ThawCommands.listItems(callbackScheme: scheme, requestID: requestID))
        }
        itemSource.onItems = { [weak self] in self?.manager?.itemsDidChange() }
        profileSource.request = { [weak self] requestID in
            guard let scheme = Bundle.main.bundleIdentifier?.lowercased() else { return }
            self?.send(ThawCommands.listProfiles(callbackScheme: scheme, requestID: requestID))
        }
    }

    /// Debug builds only: with the module's own default `RebrabTriggersTraceFile` naming a file in the temporary folder, appends
    /// a line of the engine's state (TriggersDebugTrace) at each change, for a live check that can't open this window.
    private func traceForTesting(_ manager: TriggersManager) {
        #if DEBUG
            guard let url = TriggersDebugTrace.fileURL(from: UserDefaults.standard.string(forKey: TriggersDebugTrace.fileKey)) else { return }
            FileManager.default.createFile(atPath: url.path, contents: nil)
            Task { @MainActor [weak manager] in
                guard let manager else { return }
                for await line in Observations({ manager.debugTraceLine() }) {
                    guard let handle = try? FileHandle(forWritingTo: url) else { return }
                    handle.seekToEndOfFile()
                    handle.write(Data("\(Date().timeIntervalSince1970) \(line)\n".utf8))
                    try? handle.close()
                }
            }
        #endif
    }

    private func outputs() -> TriggerOutputs {
        TriggerOutputs(
            holdItem: { [weak self] in self?.sendAction(ThawCommands.hold(itemID: $0)) },
            releaseItem: { [weak self] in self?.sendAction(ThawCommands.release(itemID: $0)) },
            holdHiddenSection: { [weak self] in self?.sendAction(ThawCommands.holdHiddenSection()) },
            releaseHiddenSection: { [weak self] in self?.sendAction(ThawCommands.releaseHiddenSection()) },
            applyProfile: { [weak self] in self?.applyProfile($0) },
            itemIDs: { [weak self] bundleID in
                self?.itemSource.items.filter { $0.bundleId == bundleID }.map(\.id) ?? []
            }
        )
    }

    private var hasLiveEpoch: Bool {
        guard let wire = manager?.currentWire else { return false }
        return eventBridge?.isCurrent(wire) == true
    }

    private func sendAction(_ url: URL) {
        guard hasLiveEpoch, let stamped = manager?.actionURL(url) else { return }
        send(stamped)
    }

    private func applyProfile(_ request: TriggerProfileRequest) {
        guard let scheme = Bundle.main.bundleIdentifier?.lowercased() else { return }
        sendAction(ThawCommands.applyProfile(
            profileID: request.profileID,
            callbackScheme: scheme,
            requestID: request.requestID.uuidString,
            episodeGeneration: request.episodeGeneration,
            restoringRequest: request.restoringRequest
        ))
    }

    /// Any app can open the module's URL scheme. Only the current correlated reply counts.
    private func receive(_ applied: ThawProfileReplies.Applied) {
        guard manager?.profileApplyFinished(applied) == true else { return }
        if let problem = applied.problem {
            manager?.errorMessage = String(localized: "Rebrab could not switch profile: \(problem)")
        }
    }
}

extension TriggersAppDelegate {
    // MARK: What Rebrab and the Mac report

    /// Connects to Rebrab's authenticated local socket for active-profile snapshots, switch updates,
    /// and host-quitting notices. Suspends profile switching on bare EOF until reconnect delivers a fresh snapshot.
    /// Exposed internally so tests can exercise the real delegate wiring directly (Sol M8 / Opus S-C).
    @discardableResult
    func wireHostIntegration(
        manager: TriggersManager,
        hostBundleIdentifier: String?,
        clientConfiguration: ModuleEventClient.Configuration? = nil
    ) -> TriggersHostEventBridge {
        self.manager = manager
        let bridge = TriggersHostEventBridge(
            onActiveProfileChanged: { [weak self] activeProfileID, origin in
                self?.receiveActiveProfile(activeProfileID, origin: origin)
            },
            onHostQuitting: { [weak self] _ in
                self?.hostIsGoing()
            },
            onDisconnectedWithoutQuit: { [weak self] in
                self?.forgetItemRequest()
                self?.manager?.rearmAwaitingProfileReport()
                self?.quit.finish()
            },
            onHostReconnected: { [weak self] _ in
                self?.isHostQuitting = false
            }
        )
        manager.sendControls = { [weak bridge] in bridge?.sendControls($0, $1) }
        bridge.onPause = { [weak self] event in
            switch event {
            case let .state(wire, zen):
                self?.forgetItemRequest()
                self?.manager?.receivePause(wire, zen: zen)
                self?.quit.finish()
            case let .command(wire, command, issued):
                guard self?.hasLiveEpoch == true, self?.quit.isPending == false else { return }
                self?.manager?.receiveControl(command, on: wire, issued: issued)
            case let .acknowledgment(line, after):
                self?.manager?.receiveAck(line, after: after)
            }
        }
        eventBridge = bridge
        if let clientConfiguration {
            bridge.start(configuration: clientConfiguration)
        } else if let host = hostBundleIdentifier {
            bridge.start(configuration: ModuleEventClient.Configuration(role: .triggers, hostBundleIdentifier: host))
        }
        return bridge
    }

    private func receiveActiveProfile(_ activeProfileID: UUID?, origin: ActiveProfileOrigin) {
        if quit.isPending {
            quit.finish()
            return
        }
        switch origin {
        case let .maintenance(attemptedProfileID: attempted):
            manager?.profileReapplied(activeProfileID, attempted: attempted)
        case let .profileApply(requestID: requestID?):
            // A trigger's own apply confirms its request, even after the wait for its reply ran out (B-1).
            manager?.profileCommitted(requestID: requestID, activeProfileID: activeProfileID, attempted: activeProfileID)
        case let .clearedMixed(requestID: requestID?, attemptedProfileID: attempted):
            manager?.profileCommitted(requestID: requestID, activeProfileID: nil, attempted: attempted)
        case let .clearedMixed(requestID: nil, attemptedProfileID: attempted):
            // An independent apply left only its settings, so none is fully active.
            manager?.profileDidChange(to: nil, attempted: attempted)
        default:
            if let activeProfileID {
                manager?.profileDidChange(to: activeProfileID)
            } else {
                manager?.activeProfileCleared()
            }
        }
    }

    func tearDownForTesting() {
        eventBridge?.stop()
        eventBridge = nil
        for observer in observers {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        observers.removeAll()
    }

    /// Rebrab's own defaults, where an import leaves trigger drafts for this module (``ImportedTriggerDrafts``).
    private var hostDefaults: UserDefaults? {
        hostBundleIdentifier.flatMap(UserDefaults.init(suiteName:))
    }

    /// An import wrote drafts. The ping carries nothing and anyone can post it, so all it does is look at the key again,
    /// where each draft is checked and comes in switched off.
    private func observeImportedDrafts() {
        observeImportedDrafts(hostBundleIdentifier: hostBundleIdentifier)
    }

    func observeImportedDrafts(hostBundleIdentifier host: String?) {
        guard let host else { return }
        let observer = ImportedTriggerDraftsPing.observe(hostBundleIdentifier: host) { [weak self] in
            MainActor.assumeIsolated { _ = self?.manager?.adoptImportedDrafts(from: self?.hostDefaults) }
        }
        observers.append(observer)
    }

    /// Rebrab is quitting, or has ended without saying so: nothing more is sent to it, and the module quits.
    func hostIsGoing() {
        guard !isHostQuitting else { return }
        isHostQuitting = true
        manager?.stop(restoringProfile: false)
        // Rebrab is stopping its modules. Even a hand-launched copy quits so the next Rebrab
        // launch starts a fresh engine instead of adopting a stopped one.
        if quit.isPending {
            quit.finish()
        } else {
            terminateForHostQuit()
        }
    }

    /// While a trigger shows an app's items, the list of items is asked for again soon after any app
    /// launches or quits, since an app often adds its item a moment after it starts.
    /// The running list, not launch and quit notices, which macOS posts for no app with LSUIElement (most menu bar apps).
    private func observeAppChanges() {
        runningAppsObservation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            Task { @MainActor in self?.scheduleItemRefresh() }
        }
    }

    private func forgetItemRequest() {
        itemRefresh?.cancel()
        itemRefresh = nil
        itemSource.invalidateRequest()
    }

    private func scheduleItemRefresh() {
        guard manager?.showsAppItems == true, manager?.isPausedForZen == false, hasLiveEpoch else { return }
        itemRefresh?.cancel()
        itemRefresh = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.itemSource.refresh()
        }
    }

    /// Sends a request to this module's own Rebrab (``ModuleHostLink``). A bundled module sends only to the app
    /// it ships in, a standalone one to the copy that launched it (else the first it can trust), and either only
    /// once that running copy's signature checks out, so a second copy with the same bundle ID isn't used
    /// instead. It sends only to a running copy, and nothing once Rebrab has said it is quitting. The request
    /// names the app by its bundle location, so LaunchServices chooses which of Rebrab's processes receives it.
    /// That may be its Settings process, which this does not try to prevent.
    private func send(_ url: URL) {
        guard !isHostQuitting else {
            Self.log.error("Rebrab is quitting, so \(url.host ?? "", privacy: .public) isn't sent")
            return
        }
        hostLink.send(url)
    }

    private func showWindow() {
        guard let window else { return }
        itemSource.refresh()
        profileSource.refresh()
        sources?.refreshPermissions()
        window.show()
    }
}
