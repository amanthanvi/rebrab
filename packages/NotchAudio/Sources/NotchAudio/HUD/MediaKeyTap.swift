//
//  MediaKeyTap.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import CoreGraphics
import Foundation

/// The tap, as the controller drives it; a fake in tests.
protocol HUDTapping: AnyObject, Sendable {
    /// Starts the tap without waiting for it; `ready` says, on any thread, whether it was made.
    func start(ready: @escaping @Sendable (Bool) -> Void)
    func stop()
    func reenable()
}

/// The media-key tap (S10 plan §3): `.cgSessionEventTap`, `.headInsertEventTap`, default
/// or listen-only options, for `NSSystemDefined` events only, on a thread and run loop of its own. It only
/// decides whether to swallow an event; it never posts one.
final class MediaKeyTap: HUDTapping, @unchecked Sendable {
    /// Why the system disabled the tap.
    enum Disable: Sendable {
        case timeout
        case userInput
    }

    private let core: HUDTapCore
    private let now: @Sendable () -> ContinuousClock.Instant
    /// Called on the tap's thread when the system disabled the tap. The owner re-reads the
    /// permissions on the main actor and re-enables it or leaves it off (S10 plan §7).
    private let onDisable: @Sendable (Disable) -> Void
    private let lock = NSLock()
    private var port: CFMachPort?
    private var runLoop: CFRunLoop?
    private var thread: Thread?
    /// Set by `stop()`, so a thread still making the tap doesn't adopt it.
    private var stopped = false

    static let systemDefinedType = CGEventType(rawValue: 14) ?? .null // NX_SYSDEFINED
    static let auxControlButtons: Int16 = 8 // NX_SUBTYPE_AUX_CONTROL_BUTTONS

    init(core: HUDTapCore, now: @escaping @Sendable () -> ContinuousClock.Instant, onDisable: @escaping @Sendable (Disable) -> Void) {
        self.core = core
        self.now = now
        self.onDisable = onDisable
    }

    /// Creates the tap on its own thread, without the caller waiting (council r3 #12). `ready` says
    /// whether the system made it. A stop before the port exists wins: the thread checks before it
    /// adopts the port, and a port made after a stop is invalidated at once. The caller has checked
    /// the permissions without prompting first.
    func start(ready: @escaping @Sendable (Bool) -> Void) {
        let thread = Thread { [weak self] in
            guard let self else {
                ready(false)
                return
            }
            let mask = CGEventMask(1) << CGEventMask(Self.systemDefinedType.rawValue)
            guard let port = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: core.listenOnly ? .listenOnly : .defaultTap,
                eventsOfInterest: mask,
                callback: mediaKeyTapCallback,
                userInfo: Unmanaged.passUnretained(self).toOpaque()
            ) else {
                ready(false)
                return
            }
            let loop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(loop, CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
            let adopted = lock.withLock {
                guard !stopped else { return false }
                self.port = port
                self.runLoop = loop
                return true
            }
            guard adopted else {
                CGEvent.tapEnable(tap: port, enable: false)
                CFMachPortInvalidate(port)
                ready(false)
                return
            }
            ready(true)
            // Invalidating the port at a stop removes the loop's only source, so this returns.
            CFRunLoopRun()
        }
        thread.name = "com.amanthanvi.rebrab.notch.hud-tap"
        thread.qualityOfService = .userInteractive
        lock.withLock { self.thread = thread }
        thread.start()
    }

    /// Removes the tap and ends its thread.
    func stop() {
        let (port, loop) = lock.withLock { () -> (CFMachPort?, CFRunLoop?) in
            stopped = true
            defer {
                self.port = nil
                self.runLoop = nil
                self.thread = nil
            }
            return (self.port, self.runLoop)
        }
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let loop { CFRunLoopStop(loop) }
        core.clearMemory()
    }

    /// Re-enables a tap the system disabled, after the owner re-read the permissions.
    func reenable() {
        guard let port = lock.withLock({ self.port }) else { return }
        CGEvent.tapEnable(tap: port, enable: true)
    }

    var isRunning: Bool {
        lock.withLock { port != nil }
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            core.clearMemory()
            onDisable(type == .tapDisabledByTimeout ? .timeout : .userInput)
            return Unmanaged.passUnretained(event)
        case Self.systemDefinedType:
            break
        default:
            return Unmanaged.passUnretained(event)
        }
        // Anything but subtype 8 returns at once, unchanged.
        guard let system = NSEvent(cgEvent: event), system.subtype.rawValue == Self.auxControlButtons,
              let key = HUDKeyEvent(data1: system.data1, flags: event.flags.rawValue, time: Self.time(uptime: system.timestamp, systemUptime: ProcessInfo.processInfo.systemUptime, now: now()))
        else { return Unmanaged.passUnretained(event) }
        return core.handle(key) ? nil : Unmanaged.passUnretained(event)
    }
}

extension MediaKeyTap {
    /// The event's own time on the continuous clock. AppKit gives it as seconds of system uptime, the
    /// same base as `ProcessInfo.systemUptime`; a missing, future or implausibly old one falls back to now.
    static func time(uptime eventUptime: TimeInterval, systemUptime: TimeInterval, now: ContinuousClock.Instant) -> ContinuousClock.Instant {
        let age = systemUptime - eventUptime
        guard eventUptime > 0, age >= 0, age < 10 else { return now }
        return now - .nanoseconds(Int64(age * 1e9))
    }
}

private func mediaKeyTapCallback(
    proxy _: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    return Unmanaged<MediaKeyTap>.fromOpaque(userInfo).takeUnretainedValue().handle(type: type, event: event)
}
