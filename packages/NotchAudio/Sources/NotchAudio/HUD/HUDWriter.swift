//
//  HUDWriter.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation

/// One taken down or repeat, for the writer.
struct HUDWriteRequest: Sendable, Equatable {
    /// Names this request in the presenter's acknowledgement.
    var id: Int
    var press: HUDPressID
    var step: HUDStep
    var eventTime: ContinuousClock.Instant
    /// The admission the take was made under.
    var display: CGDirectDisplayID
    var surface: String
    var generation: Int
    /// Whether this is the press's first event; the writer re-reads the active display before it.
    var isFirst: Bool
    /// The level the tap's snapshot last knew, for "couldn't change" before any fresh read.
    var lastKnown: HUDLevel?
}

/// Where a request applies: its display, its Surface and the admission generation.
struct HUDTarget: Sendable, Equatable {
    var display: CGDirectDisplayID
    var surface: String
    var generation: Int
}

/// What the presenter answered for one HUD request.
enum HUDPresentOutcome: Sendable, Equatable {
    /// Placed on that Surface, under that generation, for that request.
    case placed(request: Int, surface: String, generation: Int)
    /// Not placed: the press passes from here.
    case unplaced
    /// The main actor didn't get to it before the deadline; nothing showed.
    case noAnswer
    /// It showed, but too late to commit.
    case late
}

/// What a press's stop does to its part.
enum HUDPartEffect: Sendable, Equatable {
    /// Nothing: a cancellation (a deadline, admission or a permission gone, a placement refused).
    case none
    /// Out of the tap's snapshot for now; the next `syncParts()` puts it back (no route, a drop).
    case suspend
    /// A real read or write failed: unavailable until the output changes (volume) or restart.
    case fail
}

/// What the writer needs from the rest of the module. Every call is made on the writer's queue.
struct HUDWriterHost: Sendable {
    var now: @Sendable () -> ContinuousClock.Instant
    /// The strict active-menu-bar display, read again before each press's first step.
    var activeDisplay: @Sendable () -> CGDirectDisplayID?
    /// Whether a HUD may be seen on another display, for a press whose display moved: its target,
    /// or nil. Asked on the main actor, waited for until `deadline`.
    var retarget: @Sendable (CGDirectDisplayID, _ deadline: ContinuousClock.Instant) -> HUDTarget?
    /// The press's one deliberate retarget, at its first step: the tap takes the rest under it.
    var retargeted: @Sendable (HUDPressID, HUDTarget) -> Void
    /// Shows the HUD for a change about to be made and answers whether it's placed, by `deadline`.
    var present: @Sendable (HUDPresentation, _ deadline: ContinuousClock.Instant) -> HUDPresentOutcome
    /// Updates the HUD on screen with what a write did, without waiting.
    var show: @Sendable (HUDPresentation) -> Void
    /// "Couldn't change" for one request, placed on its own admitted Surface: it doesn't rely on an
    /// earlier HUD being there.
    var showFailure: @Sendable (HUDPresentation) -> Void
    /// The press passes from here: its remaining repeats and its up go to macOS.
    var passRest: @Sendable (HUDPressID) -> Void
    /// A part leaves the tap's snapshot, for now or until it recovers, before this returns.
    var partStopped: @Sendable (HUDPart, HUDPartEffect) -> Void
    /// A level just read or written, for "couldn't change" before the next fresh read.
    var noteLevel: @Sendable (HUDPart, HUDLevel) -> Void
    /// Admission went stale under the writer.
    var admissionStale: @Sendable () -> Void
    /// Whether the request may still commit: the current admission and generation for its target,
    /// the permissions, and its part still on. Read from the tap's snapshot.
    var mayCommit: @Sendable (HUDTarget, HUDPart) -> Bool
    /// The oldest request in flight or pending changed (nil once there's none), for liveness.
    var oldestUnanswered: @Sendable (ContinuousClock.Instant?) -> Void
    /// A live source, including when the tap receives no further event. Notify outside the lock.
    var secureInput: @Sendable () -> Bool = { false }
    var onSecureInput: @Sendable () -> Void = { /* No live tap. */ }
}

/// What the HUD shows for one press.
struct HUDPresentation: Sendable, Equatable {
    var request: Int
    var part: HUDPart
    /// Nil when no level is known: the HUD's bar is indeterminate.
    var level: HUDLevel?
    /// "Couldn't change": the level shown is unchanged.
    var failed = false
    var surface: String
    var generation: Int
}

/// Applies taken keys off the main actor, one press at a time (S10 plan §3). It never posts an
/// event: a press it can't apply applies nothing more, its HUD says so, and the rest of it passes.
/// One press keeps one identity, the route its first step resolved, from down to up.
final class HUDWriter: @unchecked Sendable {
    private let queue: DispatchQueue
    let host: HUDWriterHost
    let lock = NSLock()
    private(set) var controls: [HUDPart: any HUDLevelControl]
    private var pending: [HUDWriteRequest] = []
    private var inFlight: HUDWriteRequest?
    private(set) var interrupted = false
    private var isDraining = false
    /// Per press, while it has work: where its first step moved it, the route it resolved, and
    /// whether it passes from here. A press released or abandoned with no work left is forgotten.
    var retargeted: [HUDPressID: HUDTarget] = [:]
    var routes: [HUDPressID: HUDRoute] = [:]
    private(set) var abandoned: Set<HUDPressID> = []
    private var released: Set<HUDPressID> = []

    init(queue: DispatchQueue, host: HUDWriterHost, controls: [HUDPart: any HUDLevelControl]) {
        self.queue = queue
        self.host = host
        self.controls = controls
    }

    /// Adds a part's control after start, as when Brightness is switched on later.
    func setControl(_ control: any HUDLevelControl, for part: HUDPart) {
        lock.withLock { controls[part] = control }
    }

    /// From the tap's thread: one taken down or repeat.
    func enqueue(_ request: HUDWriteRequest) {
        let schedule: Bool = lock.withLock {
            guard !abandoned.contains(request.press) else { return false }
            pending.append(request)
            reportUnanswered()
            guard !isDraining else { return false }
            isDraining = true
            return true
        }
        if schedule { queue.async { self.drain() } }
    }

    /// From the tap's thread: the press's up, or a memory clear. Its state is forgotten once it has
    /// no work left.
    func release(_ press: HUDPressID) {
        lock.withLock {
            released.insert(press)
            retire(press)
        }
    }

    /// The tap passed the rest of a press: nothing queued of it may commit over macOS's own step.
    func abandon(_ press: HUDPressID) {
        lock.withLock {
            abandoned.insert(press)
            pending.removeAll { $0.press == press }
            reportUnanswered()
            retire(press)
        }
    }

    /// Cancel even already-released keys still waiting for a write. An in-flight read may
    /// finish, but its claim stays refused even if Secure Input has already ended by then.
    func interruptForSecureInput() {
        lock.withLock {
            if let inFlight {
                interrupted = true
                abandoned.insert(inFlight.press)
            }
            pending.removeAll()
            routes.removeAll()
            retargeted.removeAll()
            released.removeAll()
            reportUnanswered()
        }
    }

    /// On a route change, a device change or stop: everything pending of `part` (every part if nil),
    /// and the request in flight, applies nothing more. Each press says "couldn't change" (unless
    /// `silently`, at stop or quit), passes from here, and its part leaves the snapshot for now.
    func dropAll(_ part: HUDPart? = nil, silently: Bool = false) {
        let dropped: [HUDWriteRequest] = lock.withLock {
            let matches = { (request: HUDWriteRequest) in part == nil || request.press.key.part == part }
            var dropped = pending.filter(matches)
            if let inFlight, matches(inFlight) { dropped.insert(inFlight, at: 0) }
            pending.removeAll(where: matches)
            reportUnanswered()
            return dropped
        }
        var seen = Set<HUDPressID>()
        for request in dropped where seen.insert(request.press).inserted {
            stop(request, level: request.lastKnown, target: HUDTarget(display: request.display, surface: request.surface, generation: request.generation), effect: .suspend, silently: silently)
        }
    }

    /// Waits for everything queued so far; for tests and teardown.
    func waitUntilIdle() {
        queue.sync { /* Everything queued before has run. */ }
    }

    /// How many presses the writer keeps state for; for tests.
    var trackedPresses: Int {
        lock.withLock { Set(routes.keys).union(retargeted.keys).union(abandoned).union(released).count }
    }

    // MARK: Draining

    private func drain() {
        while let request = nextRequest() {
            process(request)
            lock.withLock {
                inFlight = nil
                interrupted = false
                retire(request.press)
                reportUnanswered()
            }
        }
    }

    /// The next press's queued requests, folded: one step for however many were queued. The step
    /// keeps the oldest event's time, so its deadline is the oldest event's: a backlog older than
    /// the window is ignored whole, and a stall never releases a burst.
    private func nextRequest() -> HUDWriteRequest? {
        lock.withLock {
            guard let first = pending.first else {
                isDraining = false
                reportUnanswered()
                return nil
            }
            var taken = 1
            while taken < pending.count, pending[taken].press == first.press, !pending[taken].isFirst {
                taken += 1
            }
            pending.removeFirst(taken)
            inFlight = first
            reportUnanswered()
            return first
        }
    }

    /// Called with the lock held: the oldest of the request in flight and those pending.
    private func reportUnanswered() {
        let times = [inFlight?.eventTime, pending.first?.eventTime].compactMap(\.self)
        host.oldestUnanswered(times.min())
    }

    /// Called with the lock held: forgets a press released or abandoned once nothing of it is in
    /// flight or queued.
    private func retire(_ press: HUDPressID) {
        guard released.contains(press) || abandoned.contains(press),
              inFlight?.press != press, !pending.contains(where: { $0.press == press })
        else { return }
        released.remove(press)
        abandoned.remove(press)
        routes[press] = nil
        retargeted[press] = nil
    }

    static func expected(after key: HUDKey, step: HUDStep, from current: HUDLevel) -> HUDLevel {
        guard let direction = key.direction else {
            return HUDLevel(value: current.value, isMuted: !current.isMuted)
        }
        return HUDLevel(value: HUDLevelMath.stepped(current.value, direction: direction, step: step), isMuted: false)
    }
}
