//
//  NowPlayingController+Commands.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI

/// The adapter's command codes, from the vendored `send.m` (MRACommand).
enum AdapterSendCode: Int {
    case togglePlayPause = 2
    case nextTrack = 4
    case previousTrack = 5
}

public extension NowPlayingController {
    /// Whether seeking works now: a track with a length over zero (a live stream has none)
    /// and a position, on a route that can seek.
    var canSeek: Bool {
        guard let duration = track?.duration, duration > 0 else { return false }
        switch route {
        case .adapter: return services.runAdapter != nil
        case .scripted: return track?.elapsed != nil && canControl
        }
    }

    /// Whether any command can be sent now. Off while an Automation answer is awaited.
    var canControl: Bool {
        switch route {
        case .adapter: services.runAdapter != nil && track != nil
        case .scripted: scriptedInstance != nil && !isAskingForAutomation
        }
    }

    func togglePlayPause() async {
        await transport(isPlaying ? .pause : .play, pressedFor: currentPress)
    }

    func nextTrack() async {
        await transport(.nextTrack, pressedFor: currentPress)
    }

    func previousTrack() async {
        await transport(.previousTrack, pressedFor: currentPress)
    }

    var currentPress: NowPlayingPress {
        NowPlayingPress(route: route, player: scriptedPlayer, instance: scriptedInstance, session: commandSession)
    }

    /// A deliberate immediate seek captures what is playing at entry.
    func seek(to seconds: TimeInterval) async {
        guard let target = currentSeekTarget else { return }
        await seek(to: seconds, for: target)
    }
}

extension NowPlayingController {
    var currentSeekTarget: NowPlayingSeekTarget? {
        guard track != nil else { return nil }
        return NowPlayingSeekTarget(press: currentPress, revision: playbackRevision)
    }

    func transport(_ command: ScriptedCommand, pressedFor pressed: NowPlayingPress) async {
        guard stillAddresses(pressed), acceptsCommands else { return }
        await commands.run(.command) { [self] in
            guard stillAddresses(pressed), !Task.isCancelled else { return }
            switch pressed.route {
            case .adapter:
                switch command {
                case .play, .pause: await send(.togglePlayPause)
                case .nextTrack: await send(.nextTrack)
                case .previousTrack: await send(.previousTrack)
                case .seek: break
                }
            case .scripted:
                await sendScripted(pressed) { command }
            }
        }
    }

    /// The UI may only seek for the target recorded by the control when the edit began.
    /// Reject it before coalescing so a stale edit cannot replace a valid queued seek.
    func seek(to seconds: TimeInterval, for target: NowPlayingSeekTarget) async {
        guard stillAddresses(target), acceptsCommands else { return }
        await commands.run(.seek) { [self] in
            switch target.press.route {
            case .adapter:
                guard let runAdapter = services.runAdapter, let position = seekPosition(seconds, for: target) else { return }
                if await runAdapter(["seek", String(Int((position * 1_000_000).rounded()))]) != .exited(0) {
                    services.log(.warning, "the adapter's seek didn't complete")
                }
            case .scripted:
                guard seekPosition(seconds, for: target) != nil else { return }
                await sendScripted(target.press) {
                    // This runs immediately before dispatch, including with an existing grant.
                    seekPosition(seconds, for: target).map(ScriptedCommand.seek)
                }
            }
        }
    }

    private func seekPosition(_ seconds: TimeInterval, for target: NowPlayingSeekTarget) -> TimeInterval? {
        guard isRunning, !Task.isCancelled, stillAddresses(target), canSeek, let length = track?.duration else { return nil }
        return NowPlayingTrack.clamp(seconds, to: 0 ... length)
    }

    /// Drop presses made while Automation is being asked, so they can't queue behind the prompt.
    private var acceptsCommands: Bool {
        guard isRunning else { return false }
        if route == .scripted, isAskingForAutomation {
            services.log(.info, "a press while Automation is being asked for was dropped")
            return false
        }
        return true
    }

    private func stillAddresses(_ pressed: NowPlayingPress) -> Bool {
        guard pressed.session == commandSession else { return false }
        guard route == pressed.route, scriptedPlayer == pressed.player else {
            services.log(.info, "a press made before the route or player changed was dropped")
            return false
        }
        guard pressed.route == .scripted else { return true }
        guard let instance = pressed.instance, scriptedInstance == instance,
              services.runningPlayers().contains(instance.player),
              services.scripted?.runningInstance(of: instance.player) == instance else { return false }
        return true
    }

    private func stillAddresses(_ target: NowPlayingSeekTarget) -> Bool {
        guard stillAddresses(target.press) else { return false }
        guard playbackRevision == target.revision else {
            services.log(.info, "a seek made before playback changed was dropped")
            return false
        }
        return true
    }

    private func send(_ code: AdapterSendCode) async {
        guard isRunning, let runAdapter = services.runAdapter else { return }
        if await runAdapter(["send", String(code.rawValue)]) != .exited(0) {
            services.log(.warning, "the adapter's command \(code) didn't complete")
        }
    }

    /// Requests consent for the rendered instance, then resolves the command at dispatch time.
    private func sendScripted(_ pressed: NowPlayingPress, command: () -> ScriptedCommand?) async {
        guard isRunning, !Task.isCancelled, stillAddresses(pressed), let instance = pressed.instance,
              let scripted = services.scripted else { return }
        let player = instance.player
        let permission = NotchPermission.automation(bundleIdentifier: player.bundleIdentifier)
        defer {
            if commandSession == pressed.session { updateAutomationNeed() }
        }
        let status = services.permissionStatus(permission)
        if status == .denied {
            services.log(.warning, "Automation for \(player.displayName) is off; nothing was sent")
            return
        }
        if status != .granted {
            guard stillAddresses(pressed), command() != nil,
                  await askForAutomation(permission, target: instance, session: pressed.session) else { return }
        }
        guard isRunning, !Task.isCancelled, stillAddresses(pressed), let command = command() else { return }
        switch await scripted.send(command, to: instance) {
        case .sent:
            break
        case .notRunning:
            services.log(.warning, "\(player.displayName) isn't running; nothing was sent")
        case let .failed(status):
            services.log(.warning, "\(player.displayName) didn't take the command (OSStatus \(status))")
        }
    }

    private func askForAutomation(_ permission: NotchPermission, target: ScriptedPlayerInstance, session: UInt64) async -> Bool {
        // Only the press that asked counts. Other presses must not run after the answer.
        commands.dropWaiting()
        isAskingForAutomation = true
        let granted = await services.requestPermission(permission)
        guard commandSession == session else { return false }
        isAskingForAutomation = false
        if !granted { services.log(.warning, "Automation for \(target.player.displayName) wasn't granted; nothing was sent") }
        return granted
    }

    // MARK: Activities

    /// The ear shows the playing track, and the paused one unless hidden while paused.
    var wantsCompact: Bool {
        guard let track else { return false }
        return track.isPlaying || !hidesWhilePaused
    }

    /// Shows or ends the ear. A pause, with *Hide while paused* on, ends it only after
    /// `pauseGrace`, and playing again within it keeps it: each end and show runs the
    /// Island's transitions, which cost wakeups.
    func updateActivities() {
        if isRunning, wantsCompact {
            cancelPauseEnd?()
            cancelPauseEnd = nil
            if compactShownSince == nil {
                let since = services.clock()
                compactShownSince = since
                services.publish(Activity(
                    id: services.activityID(NowPlayingActivity.playing),
                    priority: 10,
                    interruption: .passive,
                    lanes: NowPlayingActivity.compactLanes,
                    createdAt: since
                ))
            }
        } else if compactShownSince != nil {
            if isRunning, let track, !track.isPlaying {
                guard cancelPauseEnd == nil else { return }
                cancelPauseEnd = services.schedule(Self.pauseGrace) { [weak self] in
                    guard let self else { return }
                    cancelPauseEnd = nil
                    if !(isRunning && wantsCompact) {
                        endCompact()
                    }
                }
            } else {
                cancelPauseEnd?()
                cancelPauseEnd = nil
                endCompact()
            }
        }
    }

    private func endCompact() {
        guard compactShownSince != nil else { return }
        compactShownSince = nil
        services.end(NowPlayingActivity.playing)
    }

    func showBanner() {
        let now = services.clock()
        services.publish(Activity(
            id: services.activityID(NowPlayingActivity.banner),
            priority: 10,
            interruption: .active,
            lanes: [.overlay],
            createdAt: now,
            expiresAt: now.addingTimeInterval(Self.bannerDuration)
        ))
    }
}

/// The keys of Now Playing's activities.
public enum NowPlayingActivity {
    /// The playing track in the notch's right ear (NS-MEDIA-012), or in the Floating Capsule's
    /// pill on a display without a notch.
    public static let playing = "playing"
    /// Where that activity may draw, best first: the arbiter takes the first lane each Surface
    /// offers, so the notch puts it in the right ear and the Capsule, which has only a centre
    /// lane, in its pill.
    public static let compactLanes: [ActivityLane] = [.trailing, .center]
    /// The track-change banner (NS-MEDIA-015).
    public static let banner = "track"
}

/// What a press was made for: the route, and the scripted player, at the moment it was made.
/// Queued work for it does nothing once either has changed.
public struct NowPlayingPress: Equatable, Sendable {
    public let route: NowPlayingController.Route
    public let player: ScriptedPlayer?
    let instance: ScriptedPlayerInstance?
    let session: UInt64

    var destinationName: String? { instance?.player.displayName }
}

struct NowPlayingSeekTarget: Equatable, Sendable {
    let press: NowPlayingPress
    let revision: UInt64
}
