//
//  ArtworkBase64Tests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import NotchNowPlaying
import Synchronization
import Testing

@Suite("Artwork base64")
struct ArtworkBase64Tests {
    /// The track a full line gives when its artwork is `json`, written into the line as it stands.
    private static func track(artworkJSON json: String) throws -> NowPlayingTrack {
        var decoder = AdapterStreamDecoder()
        let line = Data(#"{"type":"data","diff":false,"payload":{"title":"T","artworkData":"\#(json)"}}"#.utf8)
        guard case let .track(track?) = decoder.apply(line) else { throw NoTrack() }
        return track
    }

    private struct NoTrack: Error {}

    @Test(arguments: [1, 2, 3, 4, 255, 256, 257, 100_000])
    func validTextGivesItsBytesAndTheirID(count: Int) throws {
        let bytes = Data((0 ..< count).map { UInt8(truncatingIfNeeded: $0 &* 167 &+ 251) })
        // The adapter escapes each slash, as NSJSONSerialization does.
        let json = bytes.base64EncodedString().replacingOccurrences(of: "/", with: #"\/"#)

        let track = try Self.track(artworkJSON: json)

        #expect(track.artwork == bytes)
        #expect(track.artworkID == NowPlayingTrack.artworkID(for: bytes))
    }

    @Test(arguments: [
        "", "=", "Q", "QU", "QUI", "QQ", "QQ=", "QUJDQ", "QQ==QUJD",
        " QUJD", "QUJD ", "QU JD", #"QUJD\n"#, #"QUJD\r\n"#, #"QU\nJD"#, #"QUJD\t"#,
        #"\u0000"#, #"QUJD\u0000"#, #"QU\u0000D"#, "QU-_", "QUJ*", "%QUJD",
        "QUJ\u{E9}", "QUJ\u{FF24}", "QUJD\u{FEFF}", "QUJD\u{A0}", "QUJD\u{1F3B5}",
    ])
    func textThatIsntPlainBase64GivesNoArtwork(json: String) throws {
        let track = try Self.track(artworkJSON: json)

        #expect(track.artwork == nil)
        #expect(track.artworkID == nil)
        #expect(track.hasPlayerArtwork == !json.isEmpty, "an unreadable cover must not start an online search")
        #expect(track.title == "T")
    }

    /// What Foundation's String initializer, which read the artwork before, makes of a JSON string's text.
    private static func foundationsAnswer(artworkJSON json: String) throws -> Data? {
        let parsed = try JSONSerialization.jsonObject(with: Data("[\"\(json)\"]".utf8)) as? [String]
        let text = try #require(parsed?.first)
        return text.isEmpty ? nil : Data(base64Encoded: text)
    }

    /// Some text that isn't strict base64 gives artwork: Foundation takes extra padding, and the JSON parser drops a byte order
    /// mark in front.
    @Test(arguments: ["====", "QUJD=", "QUJD====", "QQ===", "QR==", "\u{FEFF}QUJD", "\u{FEFF}"])
    func looseTextGivesWhatFoundationsStringInitializerGives(json: String) throws {
        #expect(try Self.track(artworkJSON: json).artwork == Self.foundationsAnswer(artworkJSON: json))
    }

    @Test func randomTextGivesWhatFoundationsStringInitializerGives() throws {
        var random = Steps(state: 4242)
        let odd = ["=", #"\n"#, " ", "-", "_", "*", "\u{E9}", "\u{65E5}", #"\u0000"#, #"\/"#, "A", "+"]
        var accepted = 0, refused = 0
        for _ in 0 ..< 2000 {
            let bytes = Data((0 ..< random.next() % 40).map { _ in UInt8(truncatingIfNeeded: random.next()) })
            var pieces = bytes.base64EncodedString().map(String.init)
            for _ in 0 ..< random.next() % 3 {
                pieces.insert(odd[random.next() % odd.count], at: random.next() % (pieces.count + 1))
            }
            let json = pieces.joined()
            let expected = try Self.foundationsAnswer(artworkJSON: json)

            #expect(try Self.track(artworkJSON: json).artwork == expected, "\(json.debugDescription)")
            if expected == nil { refused += 1 } else { accepted += 1 }
        }
        #expect(accepted > 500 && refused > 500, "both answers are covered")
    }

    @Test func artworkAtTheLimitIsAcceptedAndOnePieceMoreIsRefused() throws {
        let atLimit = String(repeating: "QUJD", count: AdapterStreamDecoder.maxArtworkBase64 / 4)

        #expect(try Self.track(artworkJSON: atLimit).artwork?.count == AdapterStreamDecoder.maxArtworkBase64 / 4 * 3)
        #expect(try Self.track(artworkJSON: atLimit + "QUJD").artwork == nil)
    }

    @Test func aBadCoverClearsTheLastOneAndTheNextGoodOneShows() {
        var decoder = AdapterStreamDecoder()
        let good = sampleArtwork.base64EncodedString()
        _ = decoder.apply(streamLine(samplePayload()))

        _ = decoder.apply(streamLine(diff: true, ["artworkData": good + "\n"]))
        #expect(decoder.track?.artworkID == nil)

        #expect(decoder.apply(streamLine(diff: true, ["artworkData": good])) != .ignored)
        #expect(decoder.track?.artworkID == NowPlayingTrack.artworkID(for: sampleArtwork))
    }

    // MARK: How the text is read

    /// JSONSerialization's strings are bridged, so each read of one is a message. Asking for one
    /// character at a time takes over 250,000 for this cover, and stalled the main actor.
    @Test func artworkTextIsReadInBlocksNotCharacterByCharacter() throws {
        let bytes = Data((0 ..< 100_000).map { UInt8(truncatingIfNeeded: $0 &* 167) })
        let text = CountedText(bytes.base64EncodedString())

        #expect(AdapterStreamDecoder.decodeArtwork(text) == bytes)

        let reads = text.reads.withLock { $0 }
        #expect(reads.characters >= text.length, "the count sees the read")
        #expect(reads.messages < text.length / 50)
    }

    @Test func artworkOverTheLimitIsMeasuredButNeverCopied() {
        let text = CountedText(String(repeating: "QUJD", count: AdapterStreamDecoder.maxArtworkBase64 / 4 + 1))

        #expect(AdapterStreamDecoder.decodeArtwork(text) == nil)

        // Measuring it reads it once. Copying it would read it all again.
        #expect(text.reads.withLock { $0.characters } < text.length * 2)
    }
}

/// A string Swift bridges without copying, as it does JSONSerialization's, that counts how it is read.
private final class CountedText: NSString, @unchecked Sendable {
    struct Reads {
        var messages = 0
        var characters = 0
    }

    let reads = Mutex(Reads())
    private var text: NSString = ""

    convenience init(_ text: String) {
        self.init()
        self.text = NSString(string: text)
    }

    override var length: Int { text.length }

    override func character(at index: Int) -> unichar {
        count(1)
        return text.character(at: index)
    }

    override func getCharacters(_ buffer: UnsafeMutablePointer<unichar>, range: NSRange) {
        count(range.length)
        text.getCharacters(buffer, range: range)
    }

    override func copy(with _: NSZone? = nil) -> Any { self }

    private func count(_ characters: Int) {
        reads.withLock {
            $0.messages += 1
            $0.characters += characters
        }
    }
}

/// The same numbers on every run.
private struct Steps {
    var state: UInt64

    mutating func next() -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int(state >> 33)
    }
}
