//
//  ImmediateCommands.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import NotchNowPlaying

/// Presses for whatever is playing at the call; a control records its target when the press or edit begins.
extension NowPlayingController {
    func togglePlayPause() async {
        await transport(isPlaying ? .pause : .play, pressedFor: currentPress)
    }

    func nextTrack() async {
        await transport(.nextTrack, pressedFor: currentPress)
    }

    func previousTrack() async {
        await transport(.previousTrack, pressedFor: currentPress)
    }

    func seek(to seconds: TimeInterval) async {
        guard let target = currentSeekTarget else { return }
        await seek(to: seconds, for: target)
    }
}
