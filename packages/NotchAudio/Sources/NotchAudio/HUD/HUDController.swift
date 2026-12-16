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

/// Which parts S10's live checks have confirmed (`HUDVerified`); tests confirm them all.
public struct HUDVerification: Sendable, Equatable {
    public var volume: Bool
    public var brightness: Bool

    public init(volume: Bool, brightness: Bool) {
        self.volume = volume
        self.brightness = brightness
    }

    public static let shipped = HUDVerification(volume: HUDVerified.volumeFeedbackSetting, brightness: HUDVerified.brightness)
}

/// What the controller makes, so tests can stand in for the system.
@MainActor
struct HUDControllerParts {
    var mainBridge = HUDMainBridge()
    var loadBrightness: () -> DisplayBrightness? = DisplayBrightness.load
    var secureInput: @Sendable () -> Bool = { IsSecureEventInputEnabled() }
    var makeTap: (HUDTapCore, @escaping @Sendable () -> ContinuousClock.Instant, @escaping @Sendable (MediaKeyTap.Disable) -> Void) -> any HUDTapping = {
        MediaKeyTap(core: $0, now: $1, onDisable: $2)
    }

    var builtInDisplay: @Sendable () -> CGDirectDisplayID? = { HUDBrightnessProbe.activeBuiltInDisplay() }
    /// Whether a display is the built-in one, for admission and the brightness control.
    var isBuiltIn: @Sendable (CGDirectDisplayID) -> Bool = { CGDisplayIsBuiltin($0) != 0 }
    var session = HUDSessionState()
    /// The feedback setting, read at each refresh; nil reads the system's. The screen saver is the
    /// session's.
    var feedbackOn: (() -> Bool)?
    /// App activation and the app's own trust-loss signal stay in process.
    var appNotifications: NotificationCenter = .default
    /// Where macOS's Accessibility list change is heard (AccessibilityTrustSignal.systemListChanged). Tests pass a
    /// private center, so none posts a real distributed notification.
    var systemNotifications: NotificationCenter = DistributedNotificationCenter.default()
}

/// Runs the volume and brightness HUDs (S10): the tap on its thread, the writer on the HUD's own
/// output queue, and, on the main actor, admission, the presenter, the permissions and the tap's
/// lifecycle. It never posts an event and never asks for a permission.
@MainActor
@Observable
final class HUDController {
    /// Shown in Settings: the tap was disabled twice within a minute and left off.
    private(set) var isPaused = false
    /// Why the HUDs aren't taking keys, for Settings, or nil while they can.
    private(set) var blockedReason: String?

    @ObservationIgnored let presenter: HUDPresenter
    @ObservationIgnored let store = HUDSnapshotStore()
    @ObservationIgnored let host: HUDHost
    @ObservationIgnored let keeper: HUDAdmissionKeeper
    @ObservationIgnored let now: @Sendable () -> ContinuousClock.Instant
    @ObservationIgnored let volumeSystem: any AudioOutputSystem
    @ObservationIgnored private let context: NotchModuleContext
    @ObservationIgnored private let settings: HUDSettings
    @ObservationIgnored private let verification: HUDVerification
    @ObservationIgnored private let parts: HUDControllerParts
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
        self.verification = verification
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
        let writer = HUDWriter(queue: volumeSystem.queue, host: writerHost(coreRef, bridge: parts.mainBridge), controls: [.volume: HUDVolumeControl(system: volumeSystem)])
        self.writer = writer
        let probeRef = probeRef
        let core = HUDTapCore(store: store, writer: writer, secureInput: parts.secureInput) { [weak self] keyType, phase in
            // On the tap's thread: the probe's token moves now; only its scheduling goes to main.
            let token = probeRef.probe?.noteKey(keyType, phase)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.brightnessKeyPassed(token: token) } }
        }
        coreRef.set(core)
        self.core = core
        keeper.onPermissionLost = { [weak self] in self?.permissionLost() }
        // A screen or target change invalidates a probe on its way.
        keeper.onInvalidate = { [weak self] in self?.probe?.invalidate() }
        observeVolume(writer)
        runLoopObserver = observeMainRunLoop()
        observers = observeApp(in: parts.appNotifications)
        keeper.start()
        syncParts()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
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

    /// The user's Resume after the tap was left off.
    func resume() {
        isPaused = false
        lastTimeout = nil
        syncParts()
    }

    /// Settings changed, or a permission or the app's state may have: which parts are on, the tap,
    /// and the refresh timer, which runs only while the tap exists.
    func syncParts() {
        guard isRunning, let core else { return }
        loadBrightnessIfWanted()
        let permissions = context.permissionStatus(.accessibility) == .granted && context.permissionStatus(.inputMonitoring) == .granted
        var enabled = Set<HUDPart>()
        if settings.showsVolume, verification.volume { enabled.insert(.volume) }
        if settings.showsBrightness, verification.brightness, probe != nil { enabled.insert(.brightness) }
        let brightnessReady = probe?.current == .succeeded
        store.update {
            $0.permissionsGranted = permissions
            $0.enabled = enabled
            $0.brightnessReady = brightnessReady
        }
        blockedReason = !permissions ? String(localized: "Waiting for Accessibility and Input Monitoring") : enabled.isEmpty ? String(localized: "Keys go to macOS") : nil
        // A probe on its way stops counting once Brightness is off.
        if !enabled.contains(.brightness) { probe?.invalidate() }
        let wanted = permissions && !enabled.isEmpty && !isPaused
        if wanted, tap == nil {
            startTap(core)
        } else if !wanted, let tap {
            tap.stop()
            self.tap = nil
            core.clearMemory()
            probe?.invalidate()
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
        let lifetime = lifetime
        tap.start { [weak self] created in
            guard !created else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.isRunning, self.lifetime == lifetime, self.tap === tap else { return }
                    self.tap = nil
                    self.keeper.setTimer(running: false)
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
        let probe = HUDBrightnessProbe(brightness: brightness, marker: marker, builtInDisplay: parts.builtInDisplay) { level in
            store.update { $0.lastKnown[.brightness] = level }
        }
        self.probe = probe
        probeRef.set(probe)
        writer.setControl(HUDBrightnessControl(brightness: brightness, firstChange: HUDFirstChangeMarker(marker: marker), isBuiltIn: parts.isBuiltIn), for: .brightness)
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
        guard isRunning else { return }
        keeper.refresh()
        syncParts()
        guard let tap else { return }
        if disable == .timeout {
            let at = now()
            if let lastTimeout, at - lastTimeout < .seconds(60) {
                isPaused = true
                tap.stop()
                self.tap = nil
                keeper.setTimer(running: false)
                context.log(.warning, "the media key tap timed out twice within a minute; HUDs paused, keys go to macOS")
                return
            }
            lastTimeout = at
        }
        tap.reenable()
    }

    // MARK: The probe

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
    static func nextInstance() -> Int {
        instances += 1
        return instances
    }
}

/// The probe, for the tap's thread.
final class HUDProbeRef: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: HUDBrightnessProbe?

    var probe: HUDBrightnessProbe? {
        lock.withLock { stored }
    }

    func set(_ probe: HUDBrightnessProbe?) {
        lock.withLock { stored = probe }
    }
}

/// The tap core, for the writer, which is made before it. It holds the core weakly, so the core,
/// the writer and its host don't keep each other alive.
final class HUDCoreRef: @unchecked Sendable {
    private let lock = NSLock()
    private weak var stored: HUDTapCore?

    var core: HUDTapCore? {
        lock.withLock { stored }
    }

    func set(_ core: HUDTapCore) {
        lock.withLock { stored = core }
    }
}
