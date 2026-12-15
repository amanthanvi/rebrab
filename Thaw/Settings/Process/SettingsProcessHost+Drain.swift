//
//  SettingsProcessHost+Drain.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3
//

import Foundation

extension SettingsProcessHost {
    static nonisolated func isEnabled(settingOn: Bool, isSettingsProcess: Bool, isTestHost: Bool) -> Bool {
        settingOn && !isSettingsProcess && !isTestHost
    }

    /// Its last messages may not have arrived, so the settings and every store are read again,
    /// then each page undoes what only lasted while it ran. The link is gone, so nothing is sent.
    static func processEnded(_ app: AppSide) {
        app.reloadSettings()
        app.features.forEach { $0.reload() }
        for feature in app.features {
            feature.stores.sorted { $0.key < $1.key }.forEach { $0.value() }
        }
        app.features.forEach { $0.processEnded() }
    }

    /// True only while the endpoint is the current live link, can accept and answer requests, and a child is attached.
    func isCurrentRequestEndpoint(_ endpoint: SettingsLinkEndpoint, generation from: Int) -> Bool {
        Self.acceptsRequests(from: endpoint, generation: from, activeLink: link, generation: generation, hasChild: child != nil)
    }

    /// The pure form of `isCurrentRequestEndpoint`, which tests check one condition at a time (#425).
    static func acceptsRequests(
        from endpoint: SettingsLinkEndpoint,
        generation from: Int,
        activeLink: SettingsLinkEndpoint?,
        generation: Int,
        hasChild: Bool
    ) -> Bool {
        from == generation
            && endpoint === activeLink
            && endpoint.acceptsRequests
            && hasChild
    }

    /// True while the endpoint is the current live link (even after a failed write, so terminal notices still deliver).
    func isCurrentLiveLink(_ endpoint: SettingsLinkEndpoint, generation from: Int) -> Bool {
        from == generation
            && endpoint === link
            && endpoint.isOpen
            && !endpoint.isDraining
            && child != nil
    }

    /// While a retiring or write-failed settings endpoint drains to EOF, deliver only `.quit` and `.settingsChanged`.
    /// Requests and other active commands must never run once sending fails or retirement begins.
    func receiveDraining(_ message: SettingsLinkMessage) {
        switch message {
        case .quit:
            deliveredQuit = true
            pendingOpen = nil
            app.quit()
        case .settingsChanged:
            reloadingActiveLink {
                app.reloadSettings()
                app.features.forEach { $0.reload() }
            }
        case .openInApp, .pageChanged, .command, .storeChanged, .request,
             .show, .shownInApp, .status, .reply:
            break
        }
    }

    func cancelWatches() {
        statusWatches.forEach { $0.cancel() }
        statusWatches = []
        shownInAppWait?.cancel()
        shownInAppWait = nil
    }

    /// Lets go of a child whose link disconnected due to queue overflow.
    /// The input handle may still be closing on the reader queue.
    func retireDisconnectedChild() {
        let hadChild = child != nil
        child = nil
        cancelWatches()
        if hadChild {
            Self.processEnded(app)
        }
    }

    /// A write to the settings process failed, so nothing more is sent. The link retires as it does when the process ends,
    /// still reading what it already sent, such as a final quit. A write on a link already replaced or retired does nothing.
    func sendFailed(on endpoint: SettingsLinkEndpoint, generation failed: Int) {
        guard failed == generation, endpoint === link else { return }
        diagLog.warning("A write to the settings process failed; retiring its link")
        beginRetire(generation: failed)
    }

    /// Lets go of the current settings process after draining any queued pipe input (such as a final .quit). Its import handoff
    /// directory goes now: the host answers no request from a retiring process, and the next launch sweeps anything left.
    func beginRetire(generation retiring: Int) {
        handoffs.release(generation: retiring)
        child = nil
        let activeLink = link
        link = nil
        cancelWatches()
        guard let activeLink else {
            Self.processEnded(app)
            return
        }
        // Anchor the drain deadline synchronously so queued pipe chunks cannot outrun the timeout.
        activeLink.beginDrain(timeout: drainTimeout)
        retiringLink = activeLink
        retiringGeneration = retiring
        retiringDrainTask = Task { @MainActor [weak self, drainTimeout] in
            await activeLink.drainInput(timeout: drainTimeout)
            self?.finishRetire(generation: retiring)
        }
    }

    func finishRetire(generation finished: Int) {
        guard retiringGeneration == finished else { return }
        let pending = deliveredQuit ? nil : pendingOpen
        retiringGeneration = nil
        retiringLink = nil
        retiringDrainTask = nil
        pendingOpen = nil
        Self.processEnded(app)
        if let pending {
            completeDeferredOpen(pending)
        }
    }
}
