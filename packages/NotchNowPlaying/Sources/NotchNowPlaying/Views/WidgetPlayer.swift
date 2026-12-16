//
//  WidgetPlayer.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI
import SwiftUI

/// A widget may bring the displayed player forward. A notification or a piece of
/// track metadata is never a reason to launch an app, even after a click.
struct WidgetPlayer: Equatable {
    let bundleID: String
    private let pid: pid_t?
    private let launchedAt: Date?

    init?(track: NowPlayingTrack?, scripted: ScriptedPlayerInstance?) {
        if let scripted {
            bundleID = scripted.player.bundleIdentifier
            pid = scripted.pid
            launchedAt = scripted.launchedAt
        } else {
            guard let app = track?.appBundleIdentifier, !app.isEmpty else { return nil }
            bundleID = app
            // A browser's helper doesn't have the PID of the browser itself.
            pid = track?.bundleIdentifier == app ? track?.processIdentifier : nil
            launchedAt = nil
        }
    }

    func matches(pid: pid_t, launchedAt: Date?) -> Bool {
        (self.pid == nil || self.pid == pid) && (self.launchedAt == nil || self.launchedAt == launchedAt)
    }

    @MainActor
    static func activate(_ player: Self) {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: player.bundleID)
        guard let app = running.first(where: {
            !$0.isTerminated && $0.activationPolicy == .regular && player.matches(pid: $0.processIdentifier, launchedAt: $0.launchDate)
        }) else { return }
        NSApp.yieldActivation(to: app)
        app.activate(options: [.activateAllWindows])
    }
}

/// Behind the track and artwork, leaving the transport buttons in front.
struct WidgetPlayerButton: View {
    let controller: NowPlayingController
    let activate: @MainActor (WidgetPlayer) -> Void

    private var destination: WidgetPlayer? {
        WidgetPlayer(track: controller.track, scripted: controller.scriptedInstance)
    }

    var body: some View {
        if let player = destination {
            NotchTrayWidgetButton(String(localized: "Show the current player")) {
                guard destination == player else { return }
                activate(player)
            }
        }
    }
}
