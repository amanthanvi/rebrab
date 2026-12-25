//
//  AdapterStreamDecoder.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreFoundation
import Foundation

/// Folds the adapter's stream, run with `--micros`, into the current track.
///
/// Each line is `{"type": "data", "diff": Bool, "payload": {…}}`. A full line replaces
/// what is known, and an empty payload means nothing is playing. A diff line changes only
/// the keys it carries for the same item, and a key set to null is gone. The artwork
/// arrives as base64 and is decoded only when its key changes. Neither its text nor its bytes
/// are kept: a track carries the bytes only on the update that changed them, and an ID
/// after. Base64 over `maxArtworkBase64` is refused. Times and the rate outside a sane range
/// read as unknown (`NowPlayingTrack.sane`).
public struct AdapterStreamDecoder {
    /// What a line did.
    public enum Outcome: Equatable {
        /// The line was read; the track is what is known now, or nil for nothing playing.
        case track(NowPlayingTrack?)
        /// The line wasn't a data line the decoder understands, so nothing changed.
        case ignored
    }

    /// The longest artwork accepted, as base64: about 6 MB of image.
    public static let maxArtworkBase64 = 8 << 20

    /// Parsed on the main actor after delivery. The supervisor and decoder use the same
    /// envelope decision for startup readiness and playback.
    struct Envelope {
        let diff: Bool
        let payload: [String: Any]

        init?(_ line: Data) {
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  object["type"] as? String == "data",
                  let rawDiff = object["diff"] as? NSNumber, CFGetTypeID(rawDiff) == CFBooleanGetTypeID(),
                  let payload = object["payload"] as? [String: Any] else { return nil }
            diff = rawDiff.boolValue
            self.payload = payload
        }
    }

    private var fields: [String: Any] = [:]
    private var hasFullSnapshot = false
    private var artworkID: String?
    private var refusedArtwork = false
    /// The bytes of artwork that changed on the line being applied, handed out once.
    private var freshArtwork: Data?
    private var lastFullWasEmpty = false

    /// The stream's last full line said nothing plays, and no diff since gave a title. Only
    /// then is an empty stream the adapter's answer rather than a gap.
    public var saysNothingPlays: Bool {
        lastFullWasEmpty && track == nil
    }

    public init() {}

    public mutating func apply(_ line: Data) -> Outcome {
        guard let envelope = Envelope(line) else { return .ignored }
        return apply(envelope)
    }

    mutating func apply(_ envelope: Envelope) -> Outcome {
        guard !envelope.diff || hasFullSnapshot else { return .ignored }
        let payload = envelope.payload
        freshArtwork = nil
        if envelope.diff {
            for (key, value) in payload {
                if value is NSNull {
                    fields[key] = nil
                } else {
                    fields[key] = value
                }
            }
            if payload.keys.contains("artworkData") {
                setArtwork(payload["artworkData"])
            }
            // Anything a diff brings means the stream no longer says nothing plays.
            if !payload.isEmpty {
                lastFullWasEmpty = false
            }
        } else {
            hasFullSnapshot = true
            fields = payload
            setArtwork(payload["artworkData"])
            lastFullWasEmpty = payload.isEmpty
        }
        fields["artworkData"] = nil
        let track = track
        freshArtwork = nil
        return .track(track)
    }

    struct PlaybackSource {
        let bundle: String?
        let parentBundle: String?
        let process: Int32?

        var isIdentified: Bool { bundle != nil || parentBundle != nil || process != nil }

        func isFromQuittingApp(bundle: String, pid: Int32) -> Bool {
            if let process {
                return process == pid || (parentBundle == bundle && self.bundle != bundle)
            }
            return parentBundle == bundle || self.bundle == bundle
        }
    }

    /// A full snapshot can identify its source before the app supplies a title.
    var playbackSource: PlaybackSource {
        PlaybackSource(
            bundle: fields["bundleIdentifier"] as? String,
            parentBundle: fields["parentApplicationBundleIdentifier"] as? String,
            process: (fields["processIdentifier"] as? Int32).flatMap { $0 > 0 ? $0 : nil }
        )
    }

    /// What is known, or nil while nothing with a title plays.
    public var track: NowPlayingTrack? {
        guard let title = fields["title"] as? String, !title.isEmpty else { return nil }
        let source = playbackSource
        var result = NowPlayingTrack(
            bundleIdentifier: source.bundle,
            parentBundleIdentifier: source.parentBundle,
            processIdentifier: source.process,
            contentItemIdentifier: Self.text(fields["contentItemIdentifier"]),
            uniqueIdentifier: Self.identifier(fields["uniqueIdentifier"]),
            title: title,
            artist: Self.text(fields["artist"]),
            album: Self.text(fields["album"]),
            duration: NowPlayingTrack.sane(Self.seconds(fields["durationMicros"])),
            elapsed: NowPlayingTrack.sane(Self.seconds(fields["elapsedTimeMicros"])),
            timestamp: NowPlayingTrack.sane(Self.seconds(fields["timestampEpochMicros"]), within: NowPlayingTrack.timestamps)
                .map(Date.init(timeIntervalSince1970:)),
            playbackRate: NowPlayingTrack.sane((fields["playbackRate"] as? NSNumber)?.doubleValue, within: NowPlayingTrack.rates) ?? 1,
            isPlaying: (fields["playing"] as? Bool) ?? false,
            artworkID: artworkID,
            artwork: freshArtwork
        )
        result.refusedArtwork = refusedArtwork
        return result
    }

    private static func text(_ value: Any?) -> String? {
        guard let text = value as? String, !text.isEmpty else { return nil }
        return text
    }

    private static func identifier(_ value: Any?) -> String? {
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            return number.stringValue
        }
        return text(value)
    }

    private static func seconds(_ micros: Any?) -> TimeInterval? {
        (micros as? NSNumber).map { $0.doubleValue / 1_000_000 }
    }

    private mutating func setArtwork(_ value: Any?) {
        let data = Self.decodeArtwork(value)
        // Preserve the refusal across position-only diffs. Only a new full snapshot or
        // the player's explicit clear can turn an unreadable image into missing artwork.
        refusedArtwork = data == nil && value != nil && !(value is NSNull) && (value as? String) != ""
        let id = data.map(NowPlayingTrack.artworkID(for:))
        if id != artworkID {
            freshArtwork = data
        }
        artworkID = id
    }

    static func decodeArtwork(_ value: Any?) -> Data? {
        guard let base64 = value as? String, !base64.isEmpty, base64.utf8.count <= maxArtworkBase64 else { return nil }
        // The adapter escapes each slash, and a JSON string that had an escape comes bridged with no plain buffer.
        // Foundation's String initializer reads that a character at a time, tens of milliseconds on the main actor
        // for a 4 MB cover, where `Data` copies it in blocks. Text without an escape is quick either way.
        return Data(base64Encoded: Data(base64.utf8))
    }
}
