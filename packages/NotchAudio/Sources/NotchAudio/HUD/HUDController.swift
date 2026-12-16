//
//  HUDController.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Carbon
import CoreGraphics
import NotchCoreUI
import Observation

/// Runs the volume and brightness HUDs (S10): the tap on its thread, the writer on the HUD's own
/// output queue, and, on the main actor, admission, the presenter, the permissions and the tap's
/// lifecycle. It never posts an event and never asks for a permission.
@MainActor
@Observable
final class HUDController {
    /// Shown in Settings: the tap was disabled twice within a minute and left off.
    private(set) var isPaused = false
    private(set) var isListening = false
    /// Why the HUDs aren't taking keys, for Settings, or nil while they can.
    private(set) var blockedReason: String?

    @ObservationIgnored let presenter: HUDPresenter
    @ObservationIgnored let store = HUDSnapshotStore()
    @ObservationIgnored let host: HUDHost
    @ObservationIgnored let keeper: HUDAdmissionKeeper
    @ObservationIgnored let now: @Sendable () -> ContinuousClock.Instant
    @ObservationIgnored let volumeSystem: any AudioOutputSystem
    @ObservationIgnored let systemLevels = HUDSystemLevels()
    @ObservationIgnored let context: NotchModuleContext
    @ObservationIgnored let settings: HUDSettings
    @ObservationIgnored let baseVerification: HUDVerification
    @ObservationIgnored let calibration = HUDCalibration()
    @ObservationIgnored let parts: HUDControllerParts
    /// Where observeApp hears macOS's Accessibility list change.
    var systemNotifications: NotificationCenter {
        parts.systemNotifications
    }

    @ObservationIgnored private(set) var isRunning = false
    /// Moves at every start, so a writer callback queued for an earlier run does nothing.
    @ObservationIgnored private(set) var lifetime = 0
    @ObservationIgnored private(set) var writer: HUDWriter?
    @ObservationIgnored private(set) var core: HUDTapCore?
    @ObservationIgnored private(set) var tap: (any HUDTapping)?
    @ObservationIgnored private(set) var probe: HUDBrightnessProbe?
    @ObservationIgnored private var probeTask: Task<Void, Never>?
    @ObservationIgnored private var runLoopObserver: CFRunLoopObserver?
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private var lastTimeout: ContinuousClock.Instant?
    /// The probe, for the tap's thread, which notes brightness keys on it at once.
    @ObservationIgnored let probeRef = HUDProbeRef()
    /// Names this controller's brightness marker, so an old controller's Set returning can't clear
    /// a new one's marker.
    @ObservationIgnored let markerName = "brightness\(HUDController.nextInstance())"
    private static var instances = 0

    init(
        context: NotchModuleContext,
        host: HUDHost,
        settings: HUDSettings,
        verification: HUDVerification,
        volumeSystem: any AudioOutputSystem,
        parts: HUDControllerParts = HUDControllerParts(),
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) {
        self.context = context
        self.host = host
        self.settings = settings
        baseVerification = verification
        self.volumeSystem = volumeSystem
        self.parts = parts
        self.now = now
        let reads = HUDSourceReads(
            permissions: { context.permissionStatus(.accessibility) == .granted && context.permissionStatus(.inputMonitoring) == .granted },
            feedbackOn: parts.feedbackOn ?? HUDSourceReads.readFeedback
        )
        let keeper = HUDAdmissionKeeper(store: store, host: host, session: parts.session, reads: reads, now: now, isBuiltIn: parts.isBuiltIn)
        self.keeper = keeper
        presenter = HUDPresenter(
            context: context,
            host: host,
            currentGeneration: { [weak keeper] in keeper?.generation ?? -1 },
            mayDraw: { [weak keeper] surface in keeper?.canDraw(on: surface) ?? false },
            seconds: { [settings] in settings.seconds(for: $0) }
        )
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        lifetime += 1
        let coreRef = HUDCoreRef()
        let volume = HUDVolumeControl(system: volumeSystem, guide: calibration.active[.volume], feedbackOn: feedbackOn)
        let writer = HUDWriter(queue: volumeSystem.queue, host: writerHost(coreRef, bridge: parts.mainBridge), controls: [.volume: volume])
        self.writer = writer
        let probeRef = probeRef
        let live = onMainWhileLive()
        let core = HUDTapCore(
            store: store,
            writer: writer,
            listenOnly: !verification.volume && !verification.brightness,
            systemKey: { request in live { $0.systemLevels.schedule(request, owner: $0) } },
            onSecureInput: inputInterruptedHandler(),
            secureInput: parts.secureInput,
            brightnessKeyPassed: { [weak self] keyType, phase in
                // Move the probe token on the tap's thread. Only scheduling goes to main.
                let token = probeRef.probe?.noteKey(keyType, phase)
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.brightnessKeyPassed(token: token) } }
            }
        )
        coreRef.set(core)
        self.core = core
        keeper.onFeedbackEnabled = { [weak self] in
            self?.calibration.updateFeedback(true)
            self?.setReplacement(.volume, enabled: false)
        }
        keeper.onPermissionLost = { [weak self] in self?.permissionLost() }
        // A screen or target change invalidates a probe on its way.
        keeper.onInvalidate = { [weak self] in
            self?.probe?.invalidate()
            self?.systemLevels.cancel()
        }
        if verification.volume { observeVolume(writer) }
        if !core.listenOnly { runLoopObserver = observeMainRunLoop() }
        observers = observeApp(in: parts.appNotifications)
        syncParts()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        isListening = false
        systemLevels.cancel()
        calibration.apply([:])
        store.update {
            $0.observed = []
            $0.enabled = []
            $0.guides = [:]
        }
        keeper.setTimer(running: false)
        tap?.stop()
        tap = nil
        // Teardown is silent: the suite drops a stopped module's activities, so a "couldn't change"
        // here would never be seen. Nothing in flight commits.
        writer?.dropAll(silently: true)
        probe?.invalidate()
        probeTask?.cancel()
        probeTask = nil
        keeper.stop()
        let system = volumeSystem
        system.queue.async { system.stopObserving() }
        if let runLoopObserver {
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), runLoopObserver, .commonModes)
        }
        runLoopObserver = nil
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
        presenter.end()
        core?.clearMemory()
        core = nil
        writer = nil
        probe = nil
        probeRef.set(nil)
    }

    /// Settings changed, or a permission or the app's state may have: which parts are on, the tap,
    /// and the refresh timer, which runs only while the tap exists.
    func syncParts() {
        guard isRunning, let core else { return }
        let permissions = context.permissionStatus(.accessibility) == .granted && context.permissionStatus(.inputMonitoring) == .granted
        if removeUnavailableGuides(permissions: permissions) { return }
        loadBrightnessIfWanted()
        var enabled = Set<HUDPart>()
        if settings.showsVolume, verification.volume { enabled.insert(.volume) }
        if settings.showsBrightness, verification.brightness, probe != nil { enabled.insert(.brightness) }
        let observed = observedParts(permissions: permissions)
        let brightnessReady = probe?.current == .succeeded
        store.update {
            $0.permissionsGranted = permissions
            $0.enabled = enabled
            $0.observed = observed
            $0.guides = calibration.active
            $0.brightnessReady = brightnessReady
        }
        let followsKeys = !enabled.isEmpty || !observed.isEmpty
        blockedReason = !permissions ? String(localized: "Waiting for Accessibility and Input Monitoring") : followsKeys ? nil : String(localized: "Keys go to macOS")
        // A probe on its way stops counting once Brightness is off.
        if !enabled.contains(.brightness) { probe?.invalidate() }
        let wanted = permissions && followsKeys && !isPaused
        if wanted, tap == nil {
            startTap(core)
        } else if !wanted, let tap {
            tap.stop()
            self.tap = nil
            isListening = false
            core.clearMemory()
            probe?.invalidate()
            keeper.stop()
        }
        keeper.setTimer(running: self.tap != nil)
    }

    /// The tap starts on its own thread without the main actor waiting for it (council r3 #12). It
    /// counts as there from now; if the system refuses it, it goes, and keys go to macOS.
    private func startTap(_ core: HUDTapCore) {
        let tap = parts.makeTap(core, now) { [weak self] disable in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.tapDisabled(disable) } }
        }
        self.tap = tap
        keeper.start()
        let lifetime = lifetime
        tap.start { [weak self] created in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.isRunning, self.lifetime == lifetime, self.tap === tap else { return }
                    self.isListening = created
                    guard !created else { return }
                    self.tap = nil
                    self.blockedReason = String(localized: "macOS could not start the media key listener.")
                    self.systemLevels.cancel()
                    self.keeper.stop()
                    self.context.log(.warning, "the media key tap couldn't be made; keys go to macOS")
                }
            }
        }
    }

    /// Brightness switched on and verified, after start too: DisplayServices loads then, never before.
    private func loadBrightnessIfWanted() {
        guard probe == nil, verification.brightness, settings.showsBrightness, !store.snapshot.failed.contains(.brightness), let writer,
              let brightness = parts.loadBrightness()
        else { return }
        let marker = context.callMarker(markerName)
        let store = store
        let target = calibration.active[.brightness]?.route.id
        let builtIn = parts.builtInDisplay, active = host.activeDisplay
        let now = now
        let probe = HUDBrightnessProbe(
            brightness: brightness,
            marker: marker,
            secureInput: { [weak writer] in writer?.inputInterrupted() ?? true },
            builtInDisplay: {
                guard let target else { return builtIn() }
                let snapshot = store.snapshot
                guard active() == target, snapshot.permissionsGranted, snapshot.enabled.contains(.brightness),
                      snapshot.admission.display == target, snapshot.admission.admits(at: now()), builtIn() == target else { return nil }
                return target
            },
            levelRead: { level in store.update { $0.lastKnown[.brightness] = level } }
        )
        self.probe = probe
        probeRef.set(probe)
        let control = HUDBrightnessControl(
            brightness: brightness,
            firstChange: HUDFirstChangeMarker(marker: marker),
            isBuiltIn: parts.isBuiltIn,
            guide: calibration.active[.brightness]
        )
        writer.setControl(control, for: .brightness)
    }

    /// A refresh found a permission gone: the snapshot has flipped already. Everything pending says
    /// "couldn't change", the tap goes, and Settings says why.
    private func permissionLost() {
        writer?.dropAll()
        probe?.invalidate()
        syncParts()
    }

    /// The system disabled the tap (S10 plan §7): permissions are re-read first. After a timeout it
    /// is re-enabled once; a second within a minute leaves it off until Resume.
    func tapDisabled(_ disable: MediaKeyTap.Disable) {
        guard isRunning, tap != nil else { return }
        keeper.refresh()
        syncParts()
        guard let tap else { return }
        if disable == .timeout {
            let at = now()
            if let lastTimeout, at - lastTimeout < .seconds(60) {
                isPaused = true
                isListening = false
                systemLevels.cancel()
                tap.stop()
                self.tap = nil
                keeper.stop()
                context.log(.warning, "the media key tap timed out twice within a minute; HUDs paused, keys go to macOS")
                return
            }
            lastTimeout = at
        }
        tap.reenable()
    }
}

extension HUDController {
    /// The user's Resume after the tap was left off.
    func resume() {
        isPaused = false
        lastTimeout = nil
        syncParts()
    }

    /// The tap noted a brightness key on the probe already; this only schedules. Only the up that
    /// matches a passed down brings a token, for this quiet.
    private func brightnessKeyPassed(token: Int?) {
        guard isRunning, let probe else { return }
        probeTask?.cancel()
        probeTask = nil
        guard let token, probe.current == .waiting, probe.isCurrent(token) else { return }
        scheduleProbe(probe, token: token)
    }

    private func scheduleProbe(_ probe: HUDBrightnessProbe, token: Int) {
        let queue = volumeSystem.queue
        let lifetime = lifetime
        probeTask = Task { [weak self] in
            try? await Task.sleep(for: HUDBrightnessProbe.quiet)
            guard !Task.isCancelled, probe.isCurrent(token) else { return }
            queue.async {
                let state = probe.run(token: token)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.isRunning, self.lifetime == lifetime else { return }
                        if state == .failed { self.store.update { $0.failed.insert(.brightness) } }
                        self.syncParts()
                    }
                }
            }
        }
    }
}

extension HUDController {
    private func observedParts(permissions: Bool) -> Set<HUDPart> {
        var observed = Set<HUDPart>()
        if permissions, settings.showsSystemLevels, !isPaused {
            if settings.showsKeyboard { observed.insert(.keyboard) }
            if settings.showsVolume, !verification.volume { observed.insert(.volume) }
            if settings.showsBrightness, !verification.brightness { observed.insert(.brightness) }
        }
        let old = store.snapshot.observed
        if old != observed {
            systemLevels.cancel()
            if old.contains(presenter.model.part), !observed.contains(presenter.model.part) { presenter.end() }
        }
        return observed
    }

    static func nextInstance() -> Int {
        instances += 1
        return instances
    }
}
