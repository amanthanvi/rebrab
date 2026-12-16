//
//  NowPlayingModelTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchNowPlaying
import Synchronization
import Testing

/// One stream line, as the adapter prints it with --micros.
func streamLine(diff: Bool = false, _ payload: [String: Any]) -> Data {
    // swiftlint:disable:next force_try
    try! JSONSerialization.data(withJSONObject: ["type": "data", "diff": diff, "payload": payload])
}

let sampleArtwork = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])

func samplePayload(title: String = "Song A", playing: Bool = true) -> [String: Any] {
    [
        "bundleIdentifier": "com.apple.WebKit.GPU",
        "parentApplicationBundleIdentifier": "com.apple.Safari",
        "title": title,
        "artist": "Artist",
        "album": "Album",
        "durationMicros": 200_000_000,
        "elapsedTimeMicros": 30_000_000,
        "timestampEpochMicros": 1_800_000_000_000_000,
        "playbackRate": 1,
        "playing": playing,
        "artworkData": sampleArtwork.base64EncodedString(),
        "artworkMimeType": "image/png",
    ]
}

@Suite("AdapterStreamDecoder")
struct AdapterStreamDecoderTests {
    @Test func aFullLineGivesTheTrack() throws {
        var decoder = AdapterStreamDecoder()

        let outcome = decoder.apply(streamLine(samplePayload()))

        guard case let .track(track?) = outcome else {
            Issue.record("no track: \(outcome)")
            return
        }
        #expect(track.title == "Song A")
        #expect(track.artist == "Artist")
        #expect(track.album == "Album")
        #expect(track.appBundleIdentifier == "com.apple.Safari")
        #expect(track.bundleIdentifier == "com.apple.WebKit.GPU")
        #expect(track.duration == 200)
        #expect(track.elapsed == 30)
        #expect(track.timestamp == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(track.isPlaying)
        #expect(track.artwork == sampleArtwork)
    }

    @Test func aDiffChangesOnlyItsKeysAndNullRemovesOne() {
        var decoder = AdapterStreamDecoder()
        _ = decoder.apply(streamLine(samplePayload()))

        _ = decoder.apply(streamLine(diff: true, ["playing": false, "elapsedTimeMicros": 45_500_000, "album": NSNull()]))

        let track = decoder.track
        #expect(track?.isPlaying == false)
        #expect(track?.elapsed == 45.5)
        #expect(track?.album == nil)
        #expect(track?.title == "Song A")
        #expect(track?.artwork == nil, "the bytes come once, with the line that changed them")
        #expect(track?.artworkID == NowPlayingTrack.artworkID(for: sampleArtwork))

        _ = decoder.apply(streamLine(diff: true, ["artworkData": NSNull()]))
        #expect(decoder.track?.artworkID == nil)
    }

    @Test func anEmptyPayloadIsNothingPlayingAndOtherLinesAreIgnored() {
        var decoder = AdapterStreamDecoder()
        _ = decoder.apply(streamLine(samplePayload()))

        #expect(decoder.apply(streamLine([:])) == .track(nil))
        #expect(decoder.apply(Data("not json".utf8)) == .ignored)
        #expect(decoder.apply(Data(#"{"type":"error","payload":{}}"#.utf8)) == .ignored)
        #expect(decoder.apply(streamLine(["title": ""])) == .track(nil))
    }

    @Test func thePositionCountsForwardOnlyWhilePlayingAndStaysWithinTheTrack() {
        let start = Date(timeIntervalSince1970: 1000)
        var track = NowPlayingTrack(title: "T", duration: 100, elapsed: 10, timestamp: start, playbackRate: 1, isPlaying: true)

        #expect(track.position(at: start.addingTimeInterval(5)) == 15)
        #expect(track.position(at: start.addingTimeInterval(500)) == 100)
        track.isPlaying = false
        #expect(track.position(at: start.addingTimeInterval(5)) == 10)
        #expect(NowPlayingTrack(title: "T", isPlaying: true).position(at: start) == nil)
    }
}

@Suite("Sane values")
struct SaneValueTests {
    @Test func timesAndRatesOutsideTheirRangeAreUnknown() {
        #expect(NowPlayingTrack.sane(0) == 0)
        #expect(NowPlayingTrack.sane(10_000_000) == 10_000_000)
        #expect(NowPlayingTrack.sane(10_000_001) == nil)
        #expect(NowPlayingTrack.sane(-1) == nil)
        #expect(NowPlayingTrack.sane(.infinity) == nil)
        #expect(NowPlayingTrack.sane(.nan) == nil)
        #expect(NowPlayingTrack.sane(17, within: NowPlayingTrack.rates) == nil)
        #expect(NowPlayingTrack.clamp(.infinity, to: NowPlayingTrack.times) == 10_000_000)
        #expect(NowPlayingTrack.clamp(.nan, to: NowPlayingTrack.times) == 0)
    }

    @Test func thePositionStaysInRangeWhateverTheClock() {
        let track = NowPlayingTrack(title: "T", elapsed: 9_999_999, timestamp: Date(timeIntervalSince1970: 0), playbackRate: 16, isPlaying: true)
        #expect(track.position(at: Date(timeIntervalSince1970: 1e12)) == 10_000_000)
    }

    @Test func aForgedAnnouncementsTimesAreDropped() {
        let fields = PlayerAnnouncement.Fields(name: "S", state: "Playing", lengthMillis: .infinity, position: -3)
        let track = PlayerAnnouncement(player: .spotify, fields: fields, at: .now).track
        #expect(track?.duration == nil)
        #expect(track?.elapsed == nil)
        #expect(track?.position(at: .now) == nil)
        let huge = PlayerAnnouncement(player: .music, fields: PlayerAnnouncement.Fields(name: "S", lengthMillis: 1e300), at: .now)
        #expect(huge.track?.duration == nil)
    }

    @Test func invalidPlayerDataDoesNotAuthorizeOnlineLookup() {
        var decoder = AdapterStreamDecoder()
        var payload = samplePayload()
        payload["artworkData"] = "invalid!base64"
        _ = decoder.apply(streamLine(payload))
        #expect(decoder.track?.hasPlayerArtwork == true)
        #expect(decoder.track?.artworkID == nil)
        _ = decoder.apply(streamLine(diff: true, ["playing": false]))
        #expect(decoder.track?.hasPlayerArtwork == true)
        _ = decoder.apply(streamLine(diff: true, ["artworkData": NSNull()]))
        #expect(decoder.track?.hasPlayerArtwork == false)
        _ = decoder.apply(streamLine(diff: true, ["artworkData": 42]))
        #expect(decoder.track?.hasPlayerArtwork == true)
        payload["artworkData"] = nil
        _ = decoder.apply(streamLine(payload))
        #expect(decoder.track?.hasPlayerArtwork == false)
    }

    @Test func artworkOverTheLimitIsRefusedAndRepeatedArtworkIsntHandedOverAgain() {
        var decoder = AdapterStreamDecoder()
        var payload = samplePayload()
        payload["artworkData"] = String(repeating: "A", count: AdapterStreamDecoder.maxArtworkBase64 + 4)
        guard case let .track(track?) = decoder.apply(streamLine(payload)) else {
            Issue.record("no track")
            return
        }
        #expect(track.artwork == nil)
        #expect(track.artworkID == nil)
        #expect(track.hasPlayerArtwork)
        _ = decoder.apply(streamLine(diff: true, ["elapsedTimeMicros": 33_000_000]))
        #expect(decoder.track?.hasPlayerArtwork == true)

        guard case let .track(first?) = decoder.apply(streamLine(samplePayload())),
              case let .track(again?) = decoder.apply(streamLine(samplePayload()))
        else {
            Issue.record("no track")
            return
        }
        #expect(first.artwork == sampleArtwork)
        #expect(again.artwork == nil, "a full line with the same image brings no new bytes")
        #expect(again.artworkID == first.artworkID)
    }

    @Test func aDiffAfterAnEmptyLineMeansTheStreamSaysSomething() {
        var decoder = AdapterStreamDecoder()
        _ = decoder.apply(streamLine([:]))
        _ = decoder.apply(streamLine(diff: true, ["title": "T"]))
        _ = decoder.apply(streamLine(diff: true, ["title": NSNull()]))

        #expect(decoder.track == nil)
        #expect(!decoder.saysNothingPlays, "only a full empty line says nothing plays")
    }

    @Test func theDecoderSaysWhenTheStreamSaysNothingPlays() {
        var decoder = AdapterStreamDecoder()
        #expect(!decoder.saysNothingPlays, "nothing read yet")
        _ = decoder.apply(streamLine([:]))
        #expect(decoder.saysNothingPlays)
        _ = decoder.apply(streamLine(diff: true, ["title": "T"]))
        #expect(!decoder.saysNothingPlays)
        _ = decoder.apply(streamLine(samplePayload()))
        _ = decoder.apply(streamLine(diff: true, ["title": NSNull()]))
        #expect(decoder.track == nil)
        #expect(!decoder.saysNothingPlays, "a diff that drops the title isn't the adapter saying nothing plays")
    }
}

@Suite("PlayerAnnouncement")
struct PlayerAnnouncementTests {
    private let now = Date(timeIntervalSince1970: 5000)

    @Test func musicsNotificationGivesTheTrack() {
        let fields = PlayerAnnouncement.Fields(userInfo: [
            "Name": "Song", "Artist": "Artist", "Album": "Album", "Genre": "Pop",
            "Player State": "Playing", "Total Time": NSNumber(value: 218_000),
        ])

        let announcement = PlayerAnnouncement(player: .music, fields: fields, at: now)

        #expect(announcement.isPlaying)
        #expect(announcement.track?.title == "Song")
        #expect(announcement.track?.duration == 218)
        #expect(announcement.track?.bundleIdentifier == "com.apple.Music")
        #expect(announcement.track?.elapsed == nil)
    }

    @Test func spotifysPositionAndAStoppedPlayer() {
        let paused = PlayerAnnouncement(
            player: .spotify,
            fields: PlayerAnnouncement.Fields(name: "S", state: "Paused", lengthMillis: 180_000, position: 12.5),
            at: now
        )
        #expect(!paused.isPlaying)
        #expect(paused.track?.position(at: now.addingTimeInterval(30)) == 12.5)

        let stopped = PlayerAnnouncement(player: .spotify, fields: PlayerAnnouncement.Fields(name: "S", state: "Stopped"), at: now)
        #expect(stopped.track == nil)
        #expect(ScriptedPlayer(bundleIdentifier: "com.spotify.client") == .spotify)
        #expect(ScriptedPlayer(bundleIdentifier: "com.example") == nil)
    }
}

@Suite("AdapterCommandRunner")
struct AdapterCommandRunnerTests {
    private static let framework = URL(fileURLWithPath: "/tmp/MediaRemoteAdapter.framework")
    private static let stream = AdapterCommand(
        executable: "/usr/bin/perl",
        arguments: [],
        environment: [:],
        framework: framework
    )

    @Test func itBuildsTheSameCheckedCommandAsTheStream() throws {
        let runner = try #require(AdapterCommandRunner(stream: Self.stream, codeCheck: .skipped, launcher: ImmediateLauncher(exit: .exited(0))))

        let command = runner.command(["send", "2"])

        #expect(command.executable == "/usr/bin/perl")
        #expect(Array(command.arguments.suffix(2)) == ["send", "2"])
        #expect(Array(command.arguments.prefix(AdapterCommand.perlPrologue.count)) == AdapterCommand.perlPrologue)
        #expect(command.environment["NO_PERL_PREPENDTOPATH"] == "1")
        #expect(command.framework == Self.framework)
        #expect(AdapterCommandRunner(stream: AdapterCommand(executable: "/usr/bin/perl", arguments: [], environment: [:]), codeCheck: .skipped) == nil)
    }

    @Test func runReportsTheExit() async throws {
        let launcher = ImmediateLauncher(exit: .exited(0))
        let runner = try #require(AdapterCommandRunner(stream: Self.stream, codeCheck: .skipped, launcher: launcher))

        #expect(await runner.run(["seek", "30000000"]) == .exited(0))
        #expect(launcher.launched.withLock { $0 } == 1)
    }

    @Test func aRefusedCheckLaunchesNothing() async throws {
        let launcher = ImmediateLauncher(exit: .exited(0))
        let refusing = AdapterCodeCheck { _ in throw AdapterCodeCheckError(subject: "x", reason: "refused") }
        let runner = try #require(AdapterCommandRunner(stream: Self.stream, codeCheck: refusing, launcher: launcher))

        #expect(await runner.run(["send", "2"]) == nil)
        #expect(launcher.launched.withLock { $0 } == 0)
    }

    @Test func aRefusedCheckReportsItsReason() async throws {
        let refusing = AdapterCodeCheck { _ in throw AdapterCodeCheckError(subject: "x", reason: "isn't signed by the team") }
        var runner = try #require(AdapterCommandRunner(stream: Self.stream, codeCheck: refusing, launcher: ImmediateLauncher(exit: .exited(0))))
        let reasons = Mutex<[String]>([])
        runner.onRefused = { reason in reasons.withLock { $0.append(reason) } }

        #expect(await runner.run(["send", "2"]) == nil)
        #expect(reasons.withLock { $0 } == ["isn't signed by the team"])
    }

    @Test func aCancelledCallerChecksAndLaunchesNothing() async throws {
        let checks = Mutex(0)
        let counting = AdapterCodeCheck { _ in checks.withLock { $0 += 1 } }
        let launcher = ImmediateLauncher(exit: .exited(0))
        let runner = try #require(AdapterCommandRunner(stream: Self.stream, codeCheck: counting, launcher: launcher))

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await runner.run(["send", "2"])
        }

        #expect(await task.value == nil)
        #expect(checks.withLock { $0 } == 0)
        #expect(launcher.launched.withLock { $0 } == 0)
    }

    @Test func aChildThatOutlivesTheTimeoutIsStopped() async throws {
        let launcher = ImmediateLauncher(exit: nil)
        let runner = try #require(AdapterCommandRunner(stream: Self.stream, codeCheck: .skipped, launcher: launcher, timeout: .milliseconds(50)))

        #expect(await runner.run(["send", "2"]) == nil)
        #expect(launcher.stopped.withLock { $0 } == 1)
    }
}

/// A launcher whose child ends at once with `exit`, or never when it is nil.
final class ImmediateLauncher: AdapterLaunching {
    let exit: AdapterExit?
    let launched = Mutex(0)
    let stopped = Mutex(0)

    init(exit: AdapterExit?) {
        self.exit = exit
    }

    func launch(_: AdapterCommand, events: AdapterChildEvents) throws -> any AdapterChild {
        launched.withLock { $0 += 1 }
        if let exit {
            events.exit(exit)
        }
        return Child(stopped: { self.stopped.withLock { $0 += 1 } })
    }

    final class Child: AdapterChild {
        let pid: pid_t = 4242
        let onStop: @Sendable () -> Void

        init(stopped: @escaping @Sendable () -> Void) {
            onStop = stopped
        }

        func stop() {
            onStop()
        }
    }
}
