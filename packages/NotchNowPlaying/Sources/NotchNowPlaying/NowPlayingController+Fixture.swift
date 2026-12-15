//
//  NowPlayingController+Fixture.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Debug's `-RebrabNowPlayingFixture playing|paused|alternating|rotating`: a track with no player, adapter,
/// audio or MediaRemote traffic behind it, so the ear, the visualizer and their energy can be
/// checked without music.
public enum NowPlayingFixture: String, Sendable {
    case playing
    case paused
    /// Plays during even wall-clock minutes and pauses during odd ones, so an energy run can compare
    /// the two halves of every two minutes on the system clock it shares with the app.
    case alternating
    /// Plays, and changes the title every 2 seconds, so a widget showing the title is seen to follow it on the bar.
    case rotating

    /// How often the rotating fixture changes its title.
    public static let rotationInterval: TimeInterval = 2

    public var track: NowPlayingTrack {
        track(at: Date())
    }

    func track(at date: Date) -> NowPlayingTrack {
        let plays = switch self {
        case .playing, .rotating: true
        case .paused: false
        case .alternating: Self.alternatingPlays(at: date)
        }
        let title = self == .rotating ? Self.rotatingTitle(at: date) : "Fixture Track"
        return NowPlayingTrack(title: title, artist: "Rebrab", duration: 240, elapsed: 30, timestamp: date, isPlaying: plays)
    }

    /// The rotating fixture's title at `date`: it counts, one number every `rotationInterval`, since 1970, UTC.
    public static func rotatingTitle(at date: Date) -> String {
        "Fixture Track \(Int(floor(date.timeIntervalSince1970 / rotationInterval)) % 1000)"
    }

    /// The next time `fixture` changes after `date`, nil for one that never does.
    static func nextChange(of fixture: NowPlayingFixture, after date: Date) -> Date? {
        switch fixture {
        case .alternating: nextSwitch(after: date)
        case .rotating: Date(timeIntervalSince1970: (floor(date.timeIntervalSince1970 / rotationInterval) + 1) * rotationInterval)
        case .playing, .paused: nil
        }
    }

    /// Whether the alternating fixture plays at `date`: during even minutes since 1970, UTC.
    public static func alternatingPlays(at date: Date) -> Bool {
        Int(floor(date.timeIntervalSince1970 / 60)).isMultiple(of: 2)
    }

    /// The next whole minute after `date`, when the alternating fixture switches.
    public static func nextSwitch(after date: Date) -> Date {
        Date(timeIntervalSince1970: (floor(date.timeIntervalSince1970 / 60) + 1) * 60)
    }
}

extension NowPlayingController {
    /// Starts on the fixture's track alone: nothing is read, announced or sent. The alternating
    /// fixture switches on each whole minute, and the rotating one changes its title every 2 seconds,
    /// until the controller stops or goes away.
    public func startFixture(_ fixture: NowPlayingFixture) {
        guard !isRunning else { return }
        isRunning = true
        setTrack(fixture.track)
        guard NowPlayingFixture.nextChange(of: fixture, after: Date()) != nil else { return }
        Task { [weak self] in
            while true {
                guard let next = NowPlayingFixture.nextChange(of: fixture, after: Date()) else { return }
                let wait = next.timeIntervalSinceNow + 0.05
                try? await Task.sleep(for: .seconds(max(0.05, wait)))
                guard let self, isRunning else { return }
                setTrack(fixture.track)
            }
        }
    }
}
