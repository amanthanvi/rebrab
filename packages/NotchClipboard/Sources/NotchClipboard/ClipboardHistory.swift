//
//  ClipboardHistory.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import NotchCoreUI
import Observation

@Observable
@MainActor
final class ClipboardHistory {
    let context: NotchModuleContext
    let store: ClipboardStore
    let gate: ClipboardGate
    let io: ClipboardIO
    let browser = ClipBrowser()
    let session: @Sendable () -> Bool
    private(set) var settings = ClipboardSettings()
    private(set) var running = false
    private(set) var unlocked = false
    private(set) var settingsLoaded = false
    private(set) var needsClear = false
    private(set) var pending: Pause?
    enum Pause: String {
        case stop, revoke, policy
    }

    private(set) var allowed = false
    private(set) var requesting = false
    private(set) var baseline: Int?
    private(set) var busy = false
    var error: String?
    var target: PasteTarget?
    var activePaste: UUID?
    var isPasting: Bool { activePaste != nil }
    @ObservationIgnored var pendingRestore: PasteRestore?
    var restoreWarning = false
    private var expiry: Date?
    private var timer: Task<Void, Never>?
    private var activeRead: Task<Void, Never>?
    private var backfill: Task<Void, Never>?
    private var pendingApp: String?
    private var live = false

    init(context: NotchModuleContext, store: ClipboardStore, io: ClipboardIO, session: @escaping @Sendable () -> Bool) {
        self.context = context
        self.store = store
        self.io = io
        self.session = session
        gate = ClipboardGate(open: session)
    }

    var canConfigure: Bool {
        unlocked && settingsLoaded && pending == nil && !needsClear && session()
    }

    var available: Bool {
        running && unlocked && settingsLoaded && settings.enabled && !needsClear && pending == nil && session()
    }

    func start(live: Bool) {
        self.live = live
        running = true
        setUnlocked(session())
    }

    func stop() {
        // Quit and restart may not give the waiting task another turn.
        restorePaste()
        running = false
        setUnlocked(false)
    }
}

extension ClipboardHistory {
    func setUnlocked(_ value: Bool) {
        reset(allowRestore: value)
        unlocked = running && value && session()
        settings = ClipboardSettings()
        settingsLoaded = false
        error = nil
        target = nil
        guard unlocked else { return }
        pending = context.defaults.string(forKey: "pendingPause").map { Pause(rawValue: $0) ?? .stop }
        do {
            settings = try store.loadSettings(permit: gate.issue())
            settingsLoaded = true
            needsClear = pending == .revoke
            if pending != nil { reportPause() }
            resume()
        } catch {
            report(error)
        }
    }

    /// Only the explicit disclosure action records a current acknowledgment.
    func enable() {
        guard pending == nil else { return }
        var next = settings
        next.privacy = true
        next.recording = true
        next.disclosure = ClipboardSettings.currentDisclosure
        persist(next)
    }

    /// This marker only blocks capture. It survives failure to even open the
    /// encrypted store, and contains no acknowledgment or clipboard content.
    private func pause(_ choice: Pause?) {
        pending = choice
        context.defaults.set(choice?.rawValue, forKey: "pendingPause")
    }

    private func reportPause() {
        if pending == .revoke {
            needsClear = true
            error = String(localized: "Recording is paused. Choose Clear History again to save the revocation and delete retained copies.")
        } else if pending == .policy {
            error = String(localized: "Your changes weren’t saved. Recording is paused. Choose Retry Stop and check your privacy choices before enabling it again.")
        } else {
            error = String(localized: "Recording is paused. Choose Retry Stop to save your choice.")
        }
    }

    func disable() {
        guard unlocked, session(), settingsLoaded, !needsClear, pending != .revoke else { return }
        reset()
        pause(.stop)
        do {
            try savePendingChoice(permit: gate.issue())
            error = nil
        } catch {
            reportPause()
        }
    }

    private func savePendingChoice(permit: ClipboardGate.Permit) throws {
        guard let pending else { return }
        var next = settings
        switch pending {
        case .stop, .policy:
            next.recording = false
            next.disclosure = 0
        case .revoke:
            guard next.privacy else { return }
            next.privacy = false
        }
        try store.save(next, permit: permit)
        settings = next
        if pending != .revoke { pause(nil) }
    }

    func configure<T>(_ key: WritableKeyPath<ClipboardSettings, T>, to value: T) {
        var next = settings
        next[keyPath: key] = value
        guard next.privacy == settings.privacy, next.recording == settings.recording,
              next.disclosure == settings.disclosure else { return }
        persist(next)
    }

    private func persist(_ next: ClipboardSettings) {
        guard canConfigure, next.valid else { return }
        reset()
        // The encrypted directory itself can be temporarily unavailable.
        // A previous opt-in cannot resume after an unsaved policy change.
        if settings.enabled { pause(.policy) }
        do {
            try store.save(next, permit: gate.issue())
            settings = next
            if pending == .policy { pause(nil) }
            error = nil
            resume()
        } catch {
            if pending != nil { reportPause() } else { report(error) }
        }
    }

    func clear(revoke: Bool) {
        guard unlocked, session() else { return }
        reset()
        if revoke { pause(.revoke) }
        do {
            let permit = gate.issue()
            if settingsLoaded { try savePendingChoice(permit: permit) }
            try store.clear(permit: permit)
            if settingsLoaded, pending == .revoke { pause(nil) }
            needsClear = false
            error = nil
            resume()
        } catch {
            if pending != nil { reportPause() } else { report(ClipboardFailure.failedClear) }
        }
    }

    private func reset(allowRestore: Bool = true) {
        gate.invalidate()
        restorePaste(allowed: allowRestore)
        timer?.cancel()
        timer = nil
        activeRead?.cancel()
        activeRead = nil
        backfill?.cancel()
        backfill = nil
        busy = false
        requesting = false
        allowed = false
        baseline = nil
        expiry = nil
        pendingApp = nil
        activePaste = nil
        browser.revoke(accessLost: true)
    }
}

extension ClipboardHistory {
    func remember(_ count: Int) {
        baseline = count
    }

    private func resume() {
        guard available else { return }
        process()
        guard live else { return }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                self?.schedule()
                do { try await Task.sleep(for: .seconds(2), tolerance: .milliseconds(150)) } catch { return }
            }
        }
    }

    func schedule(previousApp: String? = nil) {
        guard live, available, !requesting, !isPasting else { return }
        if busy {
            pendingApp = previousApp ?? pendingApp
            return
        }
        let permit = gate.issue()
        activeRead = Task { [weak self] in
            guard !Task.isCancelled, permit.current else { return }
            await self?.poll(previousApp: previousApp)
        }
    }

    func requestAccess() {
        guard available, !requesting, !isPasting else { return }
        reset()
        requesting = true
        let permit = gate.issue()
        activeRead = Task { [weak self, io] in
            try? await io.prompt(permit)
            guard let self, permit.current, !Task.isCancelled else { return }
            if context.permissionStatus(.pasteboard) != .granted {
                _ = await context.requestPermission(.pasteboard)
            }
            guard permit.current, !Task.isCancelled else { return }
            requesting = false
            baseline = nil
            resume()
        }
    }

    private func canRead() -> Bool {
        let granted = context.permissionStatus(.pasteboard) == .granted
        if !granted || !allowed { baseline = nil }
        allowed = granted
        return granted
    }

    /// The first poll after any authority change observes only the count.
    /// Never publish a timed-out read or rely on a stale permission result.
    func poll(previousApp: String? = nil) async {
        guard available, !requesting, !busy, !isPasting else { return }
        if let expiry, expiry <= context.now { process() }
        guard canRead() else { return }
        busy = true
        let permit = gate.issue()
        defer { completePoll(permit) }
        let request = ClipboardRequest(settings: settings, previous: baseline, context: previousApp, permit: permit)
        do {
            let result = try await io.read(request)
            guard permit.current, available, !Task.isCancelled, !isPasting, baseline == request.previous else { return }
            guard context.permissionStatus(.pasteboard) == .granted else {
                baseline = nil
                allowed = false
                return
            }
            baseline = result.baseline
            guard let previous = request.previous, let current = result.baseline, current >= 0, current != previous,
                  let clip = result.clip else { return }
            let now = context.now
            try await Task.detached(priority: .utility) { [store, settings] in
                try store.record(clip, app: result.app, now: now, settings: settings, permit: permit)
            }.value
            if permit.current { process() }
        } catch {
            if permit.current {
                baseline = nil
                report(error)
            }
        }
    }

    private func completePoll(_ permit: ClipboardGate.Permit) {
        guard permit.current else { return }
        busy = false
        if let pendingApp {
            self.pendingApp = nil
            schedule(previousApp: pendingApp)
        }
    }

    /// Only a visible browser keeps the decrypted index between operations.
    func process(after edit: ClipBrowser.Edit? = nil) {
        guard available else { return }
        do {
            let permit = gate.issue()
            let rows = try store.rows(now: context.now, settings: settings, permit: permit)
            expiry = rows.lazy.filter { !$0.pinned }.map(\.expires).min()
            browser.update(rows, after: edit)
            if settings.images, live, backfill == nil,
               let row = rows.first(where: { $0.kind == .image && $0.recognized == nil })
            {
                recognize(row.id, permit: permit)
            }
        } catch {
            browser.revoke(accessLost: true)
            report(error)
        }
    }

    /// Vision holds its caller's thread and needs a free one in Swift's shared
    /// pool to finish. A reset can't stop a request that is already inside, so
    /// requests started from the pool could overlap until none was free. This
    /// queue runs one at a time, outside the pool. Use utility priority as
    /// for recording a copy. At background priority even a single request
    /// can stall when other background workers are busy.
    private static let recognizer = DispatchQueue(label: "Clipboard.recognizer", qos: .utility, autoreleaseFrequency: .workItem)

    private func recognize(_ id: UUID, permit: ClipboardGate.Permit) {
        let now = context.now
        backfill = Task { [weak self, store, settings, read = io.recognize] in
            do {
                let text = try await withCheckedThrowingContinuation { continuation in
                    Self.recognizer.async {
                        continuation.resume(with: Result {
                            // A request that a reset outlived ends here, before it reads anything.
                            try permit.check()
                            guard case let .image(bytes) = try store.item(id, now: now, permit: permit) else { throw ClipboardFailure.stale }
                            return try read(bytes, permit)
                        })
                    }
                }
                guard let self, permit.current, !Task.isCancelled else { return }
                try store.edit(id, .recognize(text), now: context.now, settings: settings, permit: permit)
                backfill = nil
                process()
            } catch {
                if permit.current {
                    self?.backfill = nil
                    if error as? ClipboardFailure != .stale { self?.report(error) }
                }
            }
        }
    }
}

extension ClipboardHistory {
    func report(_ failure: Error) {
        switch failure as? ClipboardFailure {
        case .revoked:
            return
        case .pinLimit:
            error = String(localized: "You can pin up to 50 items. Unpin one first.")
        case .pinSize:
            error = String(localized: "Pinned items can use up to 128 MB. Unpin an item first.")
        case .failedClear:
            needsClear = true
            error = String(localized: "History is paused. Deletion did not finish. Try Clear History again.")
        case .stale:
            error = String(localized: "This item changed or expired. Search again.")
        case .unsafePaste:
            error = String(localized: "Couldn’t paste safely. Check Accessibility and Paste from Other Apps, or choose Copy.")
        default:
            error = String(localized: "Clipboard History couldn’t complete this action. Check your permissions and try again.")
        }
    }
}
