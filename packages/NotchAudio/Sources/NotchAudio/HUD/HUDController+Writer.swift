//
//  HUDController+Writer.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import NotchCoreUI
import os

extension HUDController {
    // MARK: The writer's host

    func inputInterruptedHandler() -> @Sendable () -> Void {
        let probeRef = probeRef
        let live = onMainWhileLive()
        return {
            probeRef.withLock { $0 }?.invalidate()
            live {
                $0.systemLevels.cancel()
                $0.calibration.cancelAudit()
                $0.calibration.forget(.volume)
                $0.calibration.forget(.brightness)
                $0.presenter.end()
            }
        }
    }

    /// Runs `body` on the main actor only while this controller is still in the run that queued it:
    /// a callback from a stopped run, or one kept alive past a restart, does nothing (council r3 #7).
    func onMainWhileLive() -> @Sendable (@escaping @MainActor (HUDController) -> Void) -> Void {
        let lifetime = lifetime
        return { [weak self] body in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.isRunning, self.lifetime == lifetime else { return }
                    body(self)
                }
            }
        }
    }

    func writerHost(_ coreRef: HUDCoreRef, bridge: HUDMainBridge) -> HUDWriterHost {
        let now = now
        let store = store
        let live = onMainWhileLive()
        return HUDWriterHost(
            now: now,
            activeDisplay: host.activeDisplay,
            retarget: { [weak self] display, deadline in
                if case let .answered(target) = bridge.ask(until: deadline, now: now, { self?.keeper.admission(on: display) }) {
                    return target
                }
                return nil
            },
            retargeted: { press, target in coreRef.core?.retarget(press, to: target) },
            present: presentOnMain(bridge),
            show: { presentation in live { if $0.writer?.inputInterrupted() == false { $0.didApply(presentation) } } },
            showFailure: { presentation in live { if $0.writer?.inputInterrupted() == false { $0.presenter.presentFailure(presentation) } } },
            passRest: { press in coreRef.core?.passRestFromWriter(press) },
            partStopped: partStoppedNow(live),
            noteLevel: { part, level in store.update { $0.lastKnown[part] = level } },
            admissionStale: { live { $0.keeper.markStale() } },
            mayCommit: { target, part in
                let snapshot = store.snapshot
                let admission = snapshot.admission
                return admission.display == target.display && admission.surface == target.surface && admission.generation == target.generation
                    && admission.admits(at: now()) && snapshot.permissionsGranted && snapshot.enabled.contains(part) && !snapshot.failed.contains(part)
            },
            oldestUnanswered: { oldest in store.update { $0.liveness.writerOldestPending = oldest } },
            secureInput: parts.secureInput,
            onSecureInput: { coreRef.core?.interruptForSecureInput() }
        )
    }

    /// The presenter, asked on the main actor until the deadline. Liveness counts the request as
    /// unanswered from asking until the presenter has answered it.
    private func presentOnMain(_ bridge: HUDMainBridge) -> @Sendable (HUDPresentation, ContinuousClock.Instant) -> HUDPresentOutcome {
        let now = now
        let store = store
        return { [weak self] presentation, deadline in
            let request = presentation.request
            // Cleared only while it's still this request's.
            let clear: @Sendable () -> Void = {
                store.update { if $0.liveness.presenterPending?.request == request { $0.liveness.presenterPending = nil } }
            }
            store.update { $0.liveness.presenterPending = (request, now()) }
            let answer = bridge.ask(until: deadline, now: now) {
                defer { clear() }
                guard let self, self.writer?.inputInterrupted() == false else { return HUDPresentOutcome.unplaced }
                return self.presenter.present(presentation)
            }
            switch answer {
            case let .answered(outcome): return outcome
            case .noAnswer:
                clear()
                return .noAnswer
            case .late: return .late
            }
        }
    }

    /// A part leaves the tap's snapshot now, before the writer goes on: for now (the next
    /// `syncParts()` puts it back), or as failed, which `syncParts()` can't undo.
    private func partStoppedNow(_ live: @escaping @Sendable (@escaping @MainActor (HUDController) -> Void) -> Void) -> @Sendable (HUDPart, HUDPartEffect) -> Void {
        let store = store
        return { part, effect in
            store.update {
                switch effect {
                case .none: break
                case .suspend: $0.enabled.remove(part)
                case .fail: $0.failed.insert(part)
                }
            }
            live { $0.syncParts() }
        }
    }

    // MARK: Inputs

    /// The HUD's own output system, on its queue: its capability for the take rule, its last known
    /// level, and on a route or device change everything pending says "couldn't change". Volume
    /// comes back once the output has changed.
    func observeVolume(_ writer: HUDWriter) {
        let system = volumeSystem
        let store = store
        let live = onMainWhileLive()
        let readCapability: @Sendable () -> Void = {
            let current = system.defaultOutput()
            let volume = current.map { system.volumeState(of: $0) } ?? .none
            if let guide = store.snapshot.guides[.volume], !HUDVolumeControl(system: system).isCurrent(guide.route, on: 0) {
                store.update { $0.enabled.remove(.volume) }
                live { $0.setReplacement(.volume, enabled: false) }
                return
            }
            store.update {
                $0.volume = HUDVolumeCapability(canSet: volume.canSet, canSetMute: volume.canSetMute, isMuted: volume.isMuted)
                $0.lastKnown[.volume] = volume.level.map { HUDLevel(value: $0, isMuted: volume.isMuted) }
            }
            system.watch(device: current)
        }
        system.queue.async {
            system.observe { change in
                if case .devices = change {
                    // Only volume's requests; volume recovers now that the output changed.
                    writer.dropAll(.volume)
                    store.update { $0.failed.remove(.volume) }
                    live { $0.syncParts() }
                }
                readCapability()
            }
            readCapability()
        }
    }

    /// Stamps after-waiting and before-waiting, at no extra wakeups, so the tap sees how long the
    /// main actor has been busy (S10 plan §3).
    func observeMainRunLoop() -> CFRunLoopObserver? {
        let store = store
        let now = now
        let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
        let observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, 0) { _, activity in
            let at = now()
            store.update { $0.liveness.mainBusySince = activity == .afterWaiting ? at : nil }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        return observer
    }

    /// Permissions are re-read, status only, on activation and wake (S10 plan §8), when the app finds Accessibility
    /// gone, and when macOS's Accessibility list changes, after its settle (AccessibilityTrustSignal). Each only
    /// re-reads: syncParts() then drops the media-key tap if a permission is gone, at once rather than at the next 20 s
    /// refresh, or makes it again once both are back. The app's signal is in-process (the default center), so another
    /// process can't stand the tap down. A session switch clears the press memory.
    func observeApp(in appNotifications: NotificationCenter) -> [(NotificationCenter, NSObjectProtocol)] {
        let pairs: [(NotificationCenter, Notification.Name)] = [
            (appNotifications, NSApplication.didBecomeActiveNotification),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.sessionDidResignActiveNotification),
            (appNotifications, AccessibilityTrustSignal.lost),
            (parts.systemNotifications, AccessibilityTrustSignal.systemListChanged),
        ]
        return pairs.map { center, name in
            let settles = name == AccessibilityTrustSignal.systemListChanged
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard settles else { self?.permissionsMayHaveChanged(); return }
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: AccessibilityTrustSignal.settle)
                        self?.permissionsMayHaveChanged()
                    }
                }
            }
            return (center, token)
        }
    }

    func permissionsMayHaveChanged() {
        core?.clearMemory()
        if tap != nil { keeper.refresh() }
        syncParts()
    }
}
