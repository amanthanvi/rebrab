//
//  NotchSuiteController+Modules.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import NotchAudio
import NotchCoreUI
import NotchNowPlaying
import NotchWeather

extension NotchSuiteController {
    // MARK: Modules

    /// The offered modules in the user's order, with any the order doesn't name after it.
    var orderedModules: [ModuleID] {
        let known = Set(modules.map(\.id))
        var seen = Set<ModuleID>()
        let listed = settings.moduleOrder.filter { known.contains($0) && seen.insert($0).inserted }
        return listed + modules.map(\.id).filter { !seen.contains($0) }
    }

    func entry(_ id: ModuleID) -> NotchModuleEntry? {
        modules.first { $0.id == id }
    }

    /// Moves a module `offset` places in the user's order (NS-SURF-009), writing the whole
    /// order so modules added later keep their place after it.
    func moveModule(_ id: ModuleID, by offset: Int) {
        settings.moduleOrder = Self.order(orderedModules, moving: id, by: offset)
    }

    /// `order` with `id` moved `offset` places, kept within the list; unchanged when `id`
    /// isn't in it.
    nonisolated static func order(_ order: [ModuleID], moving id: ModuleID, by offset: Int) -> [ModuleID] {
        guard let from = order.firstIndex(of: id) else { return order }
        var moved = order
        moved.remove(at: from)
        moved.insert(id, at: min(max(0, from + offset), moved.count))
        return moved
    }

    /// Starts and stops modules to match the settings.
    ///
    /// After a crash, safe mode stages the start: each module with a strike starts alone and
    /// runs until its marker clears before any other module starts, newly enabled ones
    /// included, so a second crash names one module.
    func syncModules() {
        let wanted = orderedModules.filter {
            settings.isModuleEnabled($0) && !safeMode.isKeptOff($0.rawValue) && !failedModules.contains($0)
        }
        for id in Array(running.keys) where !wanted.contains(id) {
            stopModule(id)
        }
        if stagingTask != nil {
            return
        }
        let struck = wanted.filter { safeMode.hasStrike($0.rawValue) }
        guard struck.isEmpty else {
            stage(struck)
            return
        }
        for id in wanted {
            startModule(id)
        }
        rebuildHotkeysIfNeeded()
        releaseShowHoldIfReady()
    }

    /// Starts the struck modules one at a time, each once the one before has cleared its
    /// marker, then everything else. The first starts now; a cancelled staging, as when the
    /// suite stops, stages nothing further and leaves the rest staged.
    private func stage(_ struck: [ModuleID]) {
        let first = startStaged(struck[0])
        stagingTask = Task { [weak self] in
            var clear = first
            for (index, id) in struck.enumerated() {
                if index > 0 {
                    guard let self, !Task.isCancelled else { return }
                    clear = startStaged(id)
                }
                await clear?.value
                guard let self, !Task.isCancelled else { return }
                safeMode.finishedStaging(id.rawValue)
            }
            guard let self, !Task.isCancelled else { return }
            stagingTask = nil
            syncModules()
        }
    }

    /// Starts a staged module if it is still wanted; returns the wait for its marker to clear.
    private func startStaged(_ id: ModuleID) -> Task<Void, Never>? {
        guard settings.isModuleEnabled(id), !safeMode.isKeptOff(id.rawValue) else { return nil }
        startModule(id)
        return markerClears[id]
    }

    func startModule(_ id: ModuleID) {
        guard running[id] == nil, isRunning, let entry = entry(id) else { return }
        // Before the module is made, so a crash in its initializer counts too.
        safeMode.markStarting(id.rawValue)
        startMarked.insert(id)
        let module = entry.make()
        // The HUDs need the Island's half of admission (S10).
        (module as? HUDModule)?.host = makeHUDHost()
        guard module.id == id else {
            Self.diagLog.error("notch: registry entry \(id) made module \(module.id)")
            startMarked.remove(id)
            safeMode.clear(id.rawValue)
            return
        }
        #if DEBUG
            if TestingLaunchOptions.notchCrashModule == id.rawValue {
                // Debug only: stands for a module that crashes in start, to test safe mode.
                fatalError("Testing crash in the \(id) module's start")
            }
        #endif
        // Registered first, so the module can publish and ask for permissions inside start.
        let access = NotchModuleAccess()
        moduleAccess[id] = access
        running[id] = module
        do {
            try module.start(context: makeContext(for: module, access: access))
        } catch {
            guard access.isActive else { return }
            Self.diagLog.error("Notch module failed to start: \(DiagnosticLogger.errorCode(error))")
            stopModule(id)
            safeMode.startFailed(id.rawValue)
            failedModules.insert(id)
            return
        }
        guard access.isActive else { return }
        if let nowPlaying = module as? NowPlayingModule { connectArtwork(nowPlaying, access: access) }
        if let weather = module as? WeatherModule { connectForecastAlerts(weather, access: access) }
        let wait = markerWait
        markerClears[id] = Task { [weak self] in
            await wait()
            guard !Task.isCancelled, let self else { return }
            startMarked.remove(id)
            // A first show drawing the module keeps the marker until that show ends.
            if !firstShowModules.contains(id) {
                safeMode.clear(id.rawValue)
            }
        }
        island?.refreshDrops()
        island?.refreshPages()
        Self.diagLog.info("notch: started \(id)")
        applyTestingLaunchOptions(startedModule: id)
    }

    /// Debug builds only: the launch arguments that show a module's demo activity, open its tray
    /// page or show its preview once it starts. Release builds do nothing here.
    private func applyTestingLaunchOptions(startedModule id: ModuleID) {
        #if DEBUG
            if TestingLaunchOptions.notchDemoActivityModule == id.rawValue {
                // The right ear on a notch, the pill on the Floating Capsule; and the left ear,
                // which shows only while the app's menus leave room for it.
                publish(Activity(id: ActivityID(module: id, key: "demo"), lanes: [.trailing, .center], createdAt: Date()))
                publish(Activity(id: ActivityID(module: id, key: "demo-left"), lanes: [.leading], createdAt: Date()))
            }
            if TestingLaunchOptions.notchOpenTrayModule == id.rawValue {
                island?.openTray()
            }
            if TestingLaunchOptions.notchPreviewModule == id.rawValue {
                island?.showPreview()
            }
        #endif
    }

    func stopModule(_ id: ModuleID) {
        moduleAccess.removeValue(forKey: id)?.retire()
        guard let module = running.removeValue(forKey: id) else { return }
        if let nowPlaying = module as? NowPlayingModule { disconnectArtwork(nowPlaying) }
        (module as? WeatherModule)?.controller?.onForecastNotification = nil
        island?.refreshPages()
        module.stop()
        markerClears.removeValue(forKey: id)?.cancel()
        startMarked.remove(id)
        firstShowModulesByOrderIn = firstShowModulesByOrderIn.mapValues { $0.subtracting([id]) }
        safeMode.clear(id.rawValue)
        store.endAll(of: id, inputs: arbitrationInputs)
        showArbitration()
        island?.refreshDrops()
        Self.diagLog.info("notch: stopped \(id)")
    }

    private func makeContext(for module: any NotchModule, access: NotchModuleAccess) -> NotchModuleContext {
        let id = module.id
        let hosts = type(of: module).networkHosts
        return NotchModuleContext(
            module: id,
            defaults: NotchDefaults(store: settings.store, module: id),
            publish: { [weak self] activity in if access.isActive { self?.publish(activity) } },
            end: { [weak self] activity in if access.isActive { self?.end(activity) } },
            permissionStatus: { [weak self] permission in
                access.isActive ? self?.permissionStatus(permission) ?? .unknown : .unknown
            },
            requestPermission: { [weak self, weak module, atStart = module.permissions, bound = type(of: module).mayRequest] permission in
                // Only the running instance that made this context, and only inside its fixed bound and
                // its live declaration both (a module may declare a permission only while a part that
                // needs it is on, as the HUDs do Bluetooth). Without a bound, its declaration at start
                // stands in for the bound, and the live declaration still applies.
                guard let self, let module, let running = running[id], running === module,
                      Self.mayRequest(permission, bound: bound, atStart: atStart, live: running.permissions)
                else {
                    Self.diagLog.warning("notch: refused \(id)'s request for an undeclared permission or while off")
                    return false
                }
                let granted = await requestPermission(permission)
                return granted && access.isActive
            },
            network: { [weak self] in
                guard let self, id != ArtworkConsent.module, access.isActive,
                      NotchNetworkAccess.isAllowed(id, store: settings.store) else { return nil }
                return NotchNetworkAccess.gate(for: id, hosts: hosts, store: settings.store, access: access)
            },
            networkChanges: { [weak self] handler in
                guard let self, access.isActive else { return {} }
                return NotchNetworkAccess.observe(store: settings.store) {
                    if access.isActive { handler() }
                }
            },
            networkRoute: { [weak self] handler in
                guard let self, access.isActive else { return {} }
                return observeNetworkRoute { hasNetwork in
                    if access.isActive { handler(hasNetwork) }
                }
            },
            log: { level, message in Self.log(level, message, from: id) },
            toggleOwnPage: { [weak self] in if access.isActive { self?.toggleTray(onPageOf: id) } },
            callMarker: { [safeMode] name in access.isActive ? safeMode.callMarker(for: id.rawValue, name: name) : .none }
        )
    }

    private static func log(_ level: NotchLogLevel, _ message: String, from id: ModuleID) {
        switch level {
        case .debug: Self.diagLog.debug("\(id): \(message)")
        case .info: Self.diagLog.info("\(id): \(message)")
        case .notice: Self.diagLog.notice("\(id): \(message)")
        case .warning: Self.diagLog.warning("\(id): \(message)")
        case .error: Self.diagLog.error("\(id): \(message)")
        }
    }

    // MARK: Activities

    var arbitrationInputs: ArbitrationInputs {
        // The tour's ear goes ahead of every module while its step shows; it is never there otherwise.
        ArbitrationInputs(now: Date(), isQuiet: focusQuiet.isQuiet, moduleOrder: [NotchTour.activityModule] + orderedModules)
    }

    /// Takes an activity from a running module; one from a stopped module is dropped.
    func publish(_ activity: Activity) {
        guard running[activity.id.module] != nil else { return }
        store.upsert(activity, inputs: arbitrationInputs)
        activitiesChanged()
    }

    /// Takes the shell's own activity, the tour's ear, which no module owns; nothing else.
    func publishShell(_ activity: Activity) {
        guard isRunning, activity.id.module == NotchTour.activityModule else { return }
        store.upsert(activity, inputs: arbitrationInputs)
        activitiesChanged()
    }

    func end(_ activity: ActivityID) {
        store.end(activity, inputs: arbitrationInputs)
        activitiesChanged()
    }

    /// Arbitrates the live activities again, as when the user's module order changes: the
    /// order ranks them (NS-SURF-009).
    func rearbitrate() {
        guard isRunning else { return }
        store.rearbitrate(inputs: arbitrationInputs)
        activitiesChanged()
    }

    /// Shows the new answer and sets one timer for the next expiry.
    func activitiesChanged() {
        showArbitration()
        expiryTask?.cancel()
        guard let next = store.nextExpiry else { return }
        expiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self else { return }
            store.expire(inputs: arbitrationInputs)
            activitiesChanged()
        }
    }
}
