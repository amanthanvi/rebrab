//
//  NowPlayingAppleEvents.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import CoreServices

/// Now Playing's scripted route to Music and Spotify: each command is one Apple event, built
/// from the player's own scripting dictionary and sent off the main thread.
///
/// - **Codes.** From `sdef` on each app: Music's `hook` suite and Spotify's `spfy` suite
///   (`Play`, `Paus`, `Next`, `Prev`), and for a seek the Core suite's `set` (`core`/`setd`)
///   of the application's `player position` (`pPos`, seconds), which both define.
/// - **Target.** The player's process ID and launch date are checked on the delivery queue,
///   just before the event is addressed to the process. `AESendMessage` launches nothing.
/// - **Sending.** `AESendMessage`, which AE.framework documents as thread safe (AEMach.h:
///   "In general the Apple Event APIs are thread safe, but the delivery mechanism … is not";
///   sending isn't delivery). Sends run one at a time on `sendQueue`, wait for the reply at
///   most `timeout`, never interact, and never prompt (`kAEDoNotPromptForUserConsent`): the
///   controller asks for Automation before the first send.
///
/// NSAppleScript isn't used: it must run on the main thread, where a hung player would hold
/// the app's event taps.
@MainActor
public final class NowPlayingAppleEvents: ScriptedPlayerControl {
    /// What one send needs, all of it Sendable, so the event is built where it is sent.
    struct Request: Sendable, Equatable {
        let instance: ScriptedPlayerInstance
        let command: ScriptedCommand
        var pid: pid_t { instance.pid }
        var player: ScriptedPlayer { instance.player }
    }

    /// Sends a request and returns its status: noErr, a send error, or the reply's error.
    typealias Deliver = @Sendable (Request) -> OSStatus
    /// The longest a send waits for the player's reply.
    nonisolated static let timeout: TimeInterval = 2
    /// Where sends run, one at a time: a blocking wait for a reply never holds a Swift
    /// concurrency thread.
    nonisolated static let sendQueue = DispatchQueue(label: "com.amanthanvi.rebrab.nowplaying.appleevents", qos: .userInitiated)

    private let resolve: @Sendable (ScriptedPlayer) -> ScriptedPlayerInstance?
    private let deliver: Deliver
    private let queue: DispatchQueue

    /// The app's: the running players, and real Apple events.
    public convenience init() {
        self.init(resolve: Self.findRunningInstance, deliver: Self.send)
    }

    init(
        resolve: @escaping @Sendable (ScriptedPlayer) -> ScriptedPlayerInstance?,
        queue: DispatchQueue = NowPlayingAppleEvents.sendQueue,
        deliver: @escaping Deliver
    ) {
        self.resolve = resolve
        self.queue = queue
        self.deliver = deliver
    }

    public func runningInstance(of player: ScriptedPlayer) -> ScriptedPlayerInstance? {
        guard let instance = resolve(player), instance.pid > 0 else { return nil }
        return instance
    }

    public func send(_ command: ScriptedCommand, to instance: ScriptedPlayerInstance) async -> ScriptedSendResult {
        guard runningInstance(of: instance.player) == instance, !Task.isCancelled else { return .notRunning }
        let request = Request(instance: instance, command: command)
        return await withCheckedContinuation { continuation in
            queue.async { [resolve, deliver] in
                // Validate the instance on the delivery queue just before building its address.
                guard resolve(request.player) == request.instance else {
                    continuation.resume(returning: .notRunning)
                    return
                }
                let status = deliver(request)
                continuation.resume(returning: status == OSStatus(noErr) ? .sent : .failed(status))
            }
        }
    }

    /// Commands require both a process ID and a launch date from the workspace.
    nonisolated private static func findRunningInstance(_ player: ScriptedPlayer) -> ScriptedPlayerInstance? {
        NSRunningApplication.runningApplications(withBundleIdentifier: player.bundleIdentifier)
            .first { !$0.isTerminated && $0.processIdentifier > 0 }
            .flatMap { app in
                app.launchDate.map { ScriptedPlayerInstance(player: player, pid: app.processIdentifier, launchedAt: $0) }
            }
    }

    // MARK: Events

    /// A four-character code from its text, such as "hook".
    nonisolated static func code(_ text: String) -> FourCharCode {
        text.utf8.reduce(0) { $0 << 8 | FourCharCode($1) }
    }

    /// The event class and ID for a command to a player, from its scripting dictionary.
    nonisolated static func codes(for command: ScriptedCommand, of player: ScriptedPlayer) -> (eventClass: AEEventClass, eventID: AEEventID) {
        let suite = switch player {
        case .music: "hook"
        case .spotify: "spfy"
        }
        return switch command {
        case .play: (code(suite), code("Play"))
        case .pause: (code(suite), code("Paus"))
        case .nextTrack: (code(suite), code("Next"))
        case .previousTrack: (code(suite), code("Prev"))
        case .seek: (code("core"), code("setd"))
        }
    }

    /// The event for a request, addressed to its process.
    nonisolated static func event(for request: Request) -> NSAppleEventDescriptor {
        let codes = codes(for: request.command, of: request.player)
        let event = NSAppleEventDescriptor.appleEvent(
            withEventClass: codes.eventClass,
            eventID: codes.eventID,
            targetDescriptor: NSAppleEventDescriptor(processIdentifier: request.pid),
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        if case let .seek(seconds) = request.command {
            event.setParam(playerPosition(), forKeyword: code("----"))
            event.setParam(NSAppleEventDescriptor(double: seconds), forKeyword: code("data"))
        }
        return event
    }

    /// `player position` of the application, as an object specifier.
    nonisolated static func playerPosition() -> NSAppleEventDescriptor {
        let specifier = NSAppleEventDescriptor.record()
        specifier.setDescriptor(NSAppleEventDescriptor(typeCode: code("prop")), forKeyword: code("want"))
        specifier.setDescriptor(NSAppleEventDescriptor.null(), forKeyword: code("from"))
        specifier.setDescriptor(NSAppleEventDescriptor(enumCode: code("prop")), forKeyword: code("form"))
        specifier.setDescriptor(NSAppleEventDescriptor(typeCode: code("pPos")), forKeyword: code("seld"))
        return specifier.coerce(toDescriptorType: code("obj ")) ?? specifier
    }

    /// Sends a request and waits for the reply, off the main thread. The event outlives the
    /// send, since `aeDesc` points into it, and the reply is owned only once the send worked.
    nonisolated static func send(_ request: Request) -> OSStatus {
        guard request.pid > 0 else { return OSStatus(procNotFound) }
        let event = event(for: request)
        return withExtendedLifetime(event) {
            guard let description = event.aeDesc else { return OSStatus(paramErr) }
            var reply = AppleEvent()
            AEInitializeDesc(&reply)
            let mode = AESendMode(kAEWaitReply | kAENeverInteract | Int(kAEDoNotPromptForUserConsent))
            let status = AESendMessage(description, &reply, mode, Int(timeout * 60))
            guard status == OSStatus(noErr) else {
                AEDisposeDesc(&reply)
                return status
            }
            let replyDescriptor = NSAppleEventDescriptor(aeDescNoCopy: &reply)
            return replyDescriptor.paramDescriptor(forKeyword: code("errn")).map { OSStatus($0.int32Value) } ?? OSStatus(noErr)
        }
    }
}
