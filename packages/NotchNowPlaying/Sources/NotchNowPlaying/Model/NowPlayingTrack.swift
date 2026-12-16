//
//  NowPlayingTrack.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CryptoKit
import Foundation

/// What is playing, as the adapter or a player's own notifications report it.
public struct NowPlayingTrack: Equatable, Sendable {
    /// The app playing, such as com.apple.Music, or a helper such as com.apple.WebKit.GPU.
    public var bundleIdentifier: String?
    /// The app a helper plays for, such as com.apple.Safari.
    public var parentBundleIdentifier: String?
    var processIdentifier: Int32?
    var contentItemIdentifier: String?
    var uniqueIdentifier: String?
    public var title: String
    public var artist: String?
    public var album: String?
    /// The track's length, when the player knows it.
    public var duration: TimeInterval?
    /// The position at `timestamp`.
    public var elapsed: TimeInterval?
    public var timestamp: Date?
    public var playbackRate: Double
    public var isPlaying: Bool
    /// A player-supplied image that we cannot read must not trigger an online search.
    var refusedArtwork = false
    public var hasPlayerArtwork: Bool { artworkID != nil || refusedArtwork }
    /// Names decoded player data, including images still awaiting a thumbnail.
    public var artworkID: String?
    /// The artwork's image bytes, only on the update that brought a new image: once decoded
    /// into a thumbnail they aren't kept. See `artworkID` for whether the image changed.
    public var artwork: Data?

    public init(
        bundleIdentifier: String? = nil,
        parentBundleIdentifier: String? = nil,
        processIdentifier: Int32? = nil,
        contentItemIdentifier: String? = nil,
        uniqueIdentifier: String? = nil,
        title: String,
        artist: String? = nil,
        album: String? = nil,
        duration: TimeInterval? = nil,
        elapsed: TimeInterval? = nil,
        timestamp: Date? = nil,
        playbackRate: Double = 1,
        isPlaying: Bool,
        artworkID: String? = nil,
        artwork: Data? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.parentBundleIdentifier = parentBundleIdentifier
        self.processIdentifier = processIdentifier
        self.contentItemIdentifier = contentItemIdentifier
        self.uniqueIdentifier = uniqueIdentifier
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.elapsed = elapsed
        self.timestamp = timestamp
        self.playbackRate = playbackRate
        self.isPlaying = isPlaying
        self.artworkID = artworkID ?? artwork.map(Self.artworkID(for:))
        self.artwork = artwork
    }

    /// A name for an image's bytes.
    public static func artworkID(for data: Data) -> String {
        SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// The app the user thinks of as playing: a helper's parent, or the player itself.
    public var appBundleIdentifier: String? {
        parentBundleIdentifier ?? bundleIdentifier
    }

    /// The track's identity, which changes when a different track starts.
    public var identity: String {
        [appBundleIdentifier ?? "", title, artist ?? "", album ?? ""].joined(separator: "\u{1F}")
    }

    var seekIdentity: SeekIdentity {
        SeekIdentity(
            bundle: bundleIdentifier,
            app: appBundleIdentifier,
            process: processIdentifier,
            content: contentItemIdentifier,
            unique: uniqueIdentifier,
            title: title,
            artist: artist,
            album: album
        )
    }

    struct SeekIdentity: Equatable {
        let bundle: String?
        let app: String?
        let process: Int32?
        let content: String?
        let unique: String?
        let title: String
        let artist: String?
        let album: String?
    }

    /// The position at `now`, counting forward from `timestamp` while playing, and kept
    /// within the track's length and `times`.
    public func position(at now: Date) -> TimeInterval? {
        guard let elapsed else { return nil }
        var position = elapsed
        if isPlaying, let timestamp {
            position += max(0, now.timeIntervalSince(timestamp)) * playbackRate
        }
        if let duration, duration > 0 {
            position = min(position, duration)
        }
        return Self.clamp(position, to: Self.times)
    }

    // MARK: Sane values

    /// Lengths and positions, in seconds: up to about 115 days. The stream and the players'
    /// announcements are read from other processes, and a distributed notification can come
    /// from any local process, so nothing larger, negative or not finite is trusted.
    public static let times: ClosedRange<Double> = 0 ... 10_000_000
    /// Timestamps, in seconds since 1970: up to the year 2286.
    public static let timestamps: ClosedRange<Double> = 0 ... 10_000_000_000
    /// Playback rates.
    public static let rates: ClosedRange<Double> = 0 ... 16

    /// `value` when it is finite and within `range`, else nil.
    public static func sane(_ value: Double?, within range: ClosedRange<Double> = times) -> Double? {
        guard let value, value.isFinite, range.contains(value) else { return nil }
        return value
    }

    /// `value` brought within `range`; zero when it isn't a number.
    public static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        value.isNaN ? range.lowerBound : min(max(value, range.lowerBound), range.upperBound)
    }
}
