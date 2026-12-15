//
//  SpaceChanges.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import AsyncAlgorithms
import MenuBarModel

/// Space switches and Space list changes, each delivered once, as early as the window server reports them.
/// Code that wants a settled bar keeps using the NSWorkspace notification.
@MainActor
final class SpaceChanges {
    private var coalescer = SpaceChangeCoalescer()
    private var subscribers: [UUID: AsyncStream<SpaceChange>.Continuation] = [:]
    /// Called synchronously as each change is admitted, before any stream delivers it: for the
    /// notch HUDs, whose admission must go unknown at once (S10 plan §4).
    private var immediate: [UUID: @MainActor (SpaceChange) -> Void] = [:]
    /// Called for every raw active-Space notification, before the stream's hop and before coalescing,
    /// even one whose ID and shown Spaces repeat the last sample: an early full-screen signal can
    /// still name the previous Space (S10 council r3 #5).
    private var rawActiveSpace: [UUID: @MainActor () -> Void] = [:]
    private var pump: Task<Void, Never>?
    private let activeSpaceID: () -> CGSSpaceID
    private let shownSpaceIDs: @MainActor () -> Set<CGSSpaceID>
    private let now: () -> ContinuousClock.Instant

    init(
        activeSpaceID: @escaping () -> CGSSpaceID = { Bridging.getActiveSpaceID() },
        shownSpaceIDs: @escaping @MainActor () -> Set<CGSSpaceID> = { SpaceChanges.liveShownSpaceIDs() },
        now: @escaping () -> ContinuousClock.Instant = { .now }
    ) {
        self.activeSpaceID = activeSpaceID
        self.shownSpaceIDs = shownSpaceIDs
        self.now = now
    }

    /// Reads signals from feed until stop is called or the feed ends. Replaces an earlier feed.
    func start(feed: AsyncStream<SpaceSignal>) {
        pump?.cancel()
        pump = Task { [weak self] in
            for await signal in feed {
                self?.admit(signal)
            }
        }
    }

    func stop() {
        pump?.cancel()
        pump = nil
    }

    /// Delivers signal to every subscriber unless it repeats a change already delivered.
    func admit(_ signal: SpaceSignal) {
        guard let change = coalescer.admit(signal, activeSpaceID: activeSpaceID(), shown: shownSpaceIDs(), at: now()) else { return }
        for handler in immediate.values {
            handler(change)
        }
        for continuation in subscribers.values {
            continuation.yield(change)
        }
    }

    /// Calls handler synchronously for every change admitted from now on; the returned closure stops it.
    func observeImmediately(_ handler: @escaping @MainActor (SpaceChange) -> Void) -> () -> Void {
        let id = UUID()
        immediate[id] = handler
        return { [weak self] in self?.immediate[id] = nil }
    }

    /// Calls handler for every raw active-Space notification from now on, before any coalescing; list
    /// changes never reach it. The returned closure stops it.
    func observeRawActiveSpace(_ handler: @escaping @MainActor () -> Void) -> () -> Void {
        let id = UUID()
        rawActiveSpace[id] = handler
        return { [weak self] in self?.rawActiveSpace[id] = nil }
    }

    /// A raw active-Space notification, from the live feed, on the main actor.
    func receivedRawActiveSpace() {
        for handler in rawActiveSpace.values {
            handler()
        }
    }

    /// The live feed, with its raw active-Space notifications reaching this instance's raw observers.
    func liveFeed(
        center: NotificationCenter = NSWorkspace.shared.notificationCenter,
        screenCenter: NotificationCenter = .default,
        register: (@escaping @Sendable (WindowServerSpaceEvent) -> Void) -> Bool = { Bridging.setSpaceEventHandler($0) }
    ) -> AsyncStream<SpaceSignal> {
        Self.liveFeed(center: center, screenCenter: screenCenter, register: register) { [weak self] in self?.receivedRawActiveSpace() }
    }

    /// Every change admitted from now on, until the stream's consumer goes away.
    func changes() -> AsyncStream<SpaceChange> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<SpaceChange>.makeStream()
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.subscribers[id] = nil }
        }
        subscribers[id] = continuation
        return stream
    }

    /// Runs body for each active Space change, one at a time, until the task is cancelled.
    /// With a debounce, a burst of switches runs body once, for the last Space.
    func activeSpaceTask(
        debounce: Duration? = nil,
        perform body: @escaping @MainActor (CGSSpaceID) async -> Void
    ) -> Task<Void, Never> {
        let switches = changes().compactMap { change -> CGSSpaceID? in
            if case let .activeSpace(spaceID) = change {
                spaceID
            } else {
                nil
            }
        }
        return Task { @MainActor in
            if let debounce {
                for await spaceID in switches.debounce(for: debounce) {
                    await body(spaceID)
                }
            } else {
                for await spaceID in switches {
                    await body(spaceID)
                }
            }
        }
    }

    /// Runs body each time a Space is created or deleted, after debounce has passed quietly.
    func spaceListTask(
        debounce: Duration,
        perform body: @escaping @MainActor () async -> Void
    ) -> Task<Void, Never> {
        let listChanges = changes().filter { $0 == .spaceList }.debounce(for: debounce)
        return Task { @MainActor in
            for await _ in listChanges {
                await body()
            }
        }
    }
}

extension SpaceChanges {
    private static let diagLog = DiagLog(category: "SpaceChanges")

    /// The Space each connected display shows now.
    static func liveShownSpaceIDs() -> Set<CGSSpaceID> {
        Set(NSScreen.screens.compactMap { Bridging.getCurrentSpaceID(for: $0.displayID) })
    }

    /// The window server's Space events merged with NSWorkspace's notification,
    /// which also covers the case where the window server registration fails.
    ///
    /// The window server is the only source that says a Space was created or deleted. A display arriving
    /// or leaving always counts as a possible list change, and without the window server each switch does too.
    ///
    /// `onRawActiveSpace` runs on the main actor for each active-Space signal, inline when it arrives
    /// on main, before the signal enters the stream.
    static func liveFeed(
        center: NotificationCenter = NSWorkspace.shared.notificationCenter,
        screenCenter: NotificationCenter = .default,
        register: (@escaping @Sendable (WindowServerSpaceEvent) -> Void) -> Bool = { Bridging.setSpaceEventHandler($0) },
        onRawActiveSpace: @escaping @MainActor @Sendable () -> Void = { /* No raw observer. */ }
    ) -> AsyncStream<SpaceSignal> {
        let (stream, continuation) = AsyncStream<SpaceSignal>.makeStream()
        let raw: @Sendable () -> Void = {
            guard !Thread.isMainThread else {
                MainActor.assumeIsolated { onRawActiveSpace() }
                return
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { onRawActiveSpace() } }
        }
        let registered = register { event in
            switch event {
            case .activeSpaceChanged:
                raw()
                continuation.yield(.activeSpace)
            case .spacesChanged: continuation.yield(.spaceList)
            }
        }
        if !registered {
            diagLog.warning("Window server Space events are unavailable; using NSWorkspace notifications only")
        }
        nonisolated(unsafe) let observer = center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: nil) { _ in
            raw()
            continuation.yield(.activeSpace)
            if !registered {
                continuation.yield(.spaceList)
            }
        }
        nonisolated(unsafe) let screenObserver = screenCenter.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: nil
        ) { _ in
            continuation.yield(.spaceList)
        }
        continuation.onTermination = { _ in
            center.removeObserver(observer)
            screenCenter.removeObserver(screenObserver)
        }
        return stream
    }
}
