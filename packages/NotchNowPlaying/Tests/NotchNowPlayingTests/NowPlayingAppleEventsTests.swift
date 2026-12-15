//
//  NowPlayingAppleEventsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import NotchNowPlaying
import Synchronization
import Testing

@MainActor
struct NowPlayingAppleEventsTests {
    private static func code(_ text: String) -> FourCharCode {
        NowPlayingAppleEvents.code(text)
    }

    @Test("Each command is its player's own event, from its scripting dictionary")
    func eventCodes() {
        let expected: [(ScriptedCommand, String)] = [(.play, "Play"), (.pause, "Paus"), (.nextTrack, "Next"), (.previousTrack, "Prev")]
        for (player, suite) in [(ScriptedPlayer.music, "hook"), (.spotify, "spfy")] {
            for (command, id) in expected {
                let event = NowPlayingAppleEvents.event(for: .init(instance: .init(player: player, pid: 4242), command: command))
                #expect(event.eventClass == Self.code(suite), "\(command) to \(player)")
                #expect(event.eventID == Self.code(id), "\(command) to \(player)")
                #expect(event.paramDescriptor(forKeyword: Self.code("----")) == nil)
            }
        }
    }

    @Test("A seek sets the application's player position, in seconds")
    func seekEvent() throws {
        let event = NowPlayingAppleEvents.event(for: .init(instance: .init(player: .spotify, pid: 4242), command: .seek(42.5)))

        #expect(event.eventClass == Self.code("core"))
        #expect(event.eventID == Self.code("setd"))
        let specifier = try #require(event.paramDescriptor(forKeyword: Self.code("----")))
        #expect(specifier.descriptorType == Self.code("obj "))
        let record = try #require(specifier.coerce(toDescriptorType: Self.code("reco")))
        #expect(record.forKeyword(Self.code("want"))?.typeCodeValue == Self.code("prop"))
        #expect(record.forKeyword(Self.code("form"))?.enumCodeValue == Self.code("prop"))
        #expect(record.forKeyword(Self.code("seld"))?.typeCodeValue == Self.code("pPos"))
        #expect(record.forKeyword(Self.code("from"))?.descriptorType == Self.code("null"), "of the application")
        #expect(event.paramDescriptor(forKeyword: Self.code("data"))?.doubleValue == 42.5)
    }

    @Test("Events go to the player's process, which can't launch it")
    func targetsTheProcess() {
        let event = NowPlayingAppleEvents.event(for: .init(instance: .init(player: .music, pid: 4242), command: .play))
        let target = event.attributeDescriptor(forKeyword: Self.code("addr"))
        #expect(target?.descriptorType == Self.code("kpid"))
        // A kpid descriptor doesn't coerce to an integer, so read its bytes.
        #expect(target?.data.withUnsafeBytes { $0.load(as: pid_t.self) } == 4242)
    }

    @Test("A player that isn't running gets nothing")
    func nothingForAQuitPlayer() async {
        let sent = Mutex(0)
        let events = NowPlayingAppleEvents(resolve: { _ in nil }, deliver: { _ in
            sent.withLock { $0 += 1 }
            return OSStatus(noErr)
        })

        #expect(await events.send(.play, to: .init(player: .music, pid: 4242)) == .notRunning)
        #expect(sent.withLock { $0 } == 0)
        let zero = NowPlayingAppleEvents(resolve: { ScriptedPlayerInstance(player: $0, pid: 0) }, deliver: { _ in
            sent.withLock { $0 += 1 }
            return OSStatus(noErr)
        })
        #expect(await zero.send(.play, to: .init(player: .music, pid: 0)) == .notRunning, "no process 0")
        let negative = NowPlayingAppleEvents(resolve: { ScriptedPlayerInstance(player: $0, pid: -1) }, deliver: { _ in
            sent.withLock { $0 += 1 }
            return OSStatus(noErr)
        })
        #expect(await negative.send(.play, to: .init(player: .music, pid: -1)) == .notRunning, "no process -1")
        #expect(sent.withLock { $0 } == 0)
        #expect(NowPlayingAppleEvents.send(.init(instance: .init(player: .music, pid: 0), command: .play)) == OSStatus(procNotFound))
    }

    @Test("Sending runs off the main thread and reports the player's answer")
    func sendsOffTheMainThread() async {
        let calls = Mutex<[(request: NowPlayingAppleEvents.Request, onMain: Bool)]>([])
        let status = Mutex(OSStatus(noErr))
        let events = NowPlayingAppleEvents(resolve: { $0 == .music ? ScriptedPlayerInstance(player: .music, pid: 4242) : nil }, deliver: { request in
            // Traps unless the send runs on the one serial queue.
            dispatchPrecondition(condition: .onQueue(NowPlayingAppleEvents.sendQueue))
            let onMain = pthread_main_np() != 0
            calls.withLock { $0.append((request, onMain)) }
            return status.withLock { $0 }
        })

        #expect(await events.send(.nextTrack, to: .init(player: .music, pid: 4242)) == .sent)
        status.withLock { $0 = OSStatus(-1712) } // errAETimeout
        #expect(await events.send(.pause, to: .init(player: .music, pid: 4242)) == .failed(-1712), "the code is kept for the log")

        let recorded = calls.withLock { $0 }
        #expect(recorded.map(\.request) == [.init(instance: .init(player: .music, pid: 4242), command: .nextTrack), .init(instance: .init(player: .music, pid: 4242), command: .pause)])
        #expect(recorded.allSatisfy { !$0.onMain })
    }

    @Test func aReusedPIDDoesNotReplaceThePressedInstance() async {
        let sent = Mutex(0)
        let old = ScriptedPlayerInstance(player: .spotify, pid: 4242, launchedAt: Date(timeIntervalSince1970: 1))
        let replacement = ScriptedPlayerInstance(player: .spotify, pid: 4242, launchedAt: Date(timeIntervalSince1970: 2))
        let events = NowPlayingAppleEvents(resolve: { _ in replacement }, deliver: { _ in
            sent.withLock { $0 += 1 }
            return OSStatus(noErr)
        })
        #expect(await events.send(.seek(30), to: old) == .notRunning)
        #expect(sent.withLock { $0 } == 0)
    }

    @Test func theSendQueueRejectsAPIDReusedAfterAdmission() async {
        let first = ScriptedPlayerInstance(player: .spotify, pid: 4242, launchedAt: Date(timeIntervalSince1970: 1))
        let replacement = ScriptedPlayerInstance(player: .spotify, pid: 4242, launchedAt: Date(timeIntervalSince1970: 2))
        let current = Mutex(first)
        let deliveries = Mutex(0)
        let queue = DispatchQueue(label: "now-playing.fixture.delivery")
        let sender = NowPlayingAppleEvents(resolve: { _ in current.withLock { $0 } }, queue: queue, deliver: { _ in
            deliveries.withLock { $0 += 1 }
            return OSStatus(noErr)
        })
        queue.suspend()
        let pending = Task.immediate { await sender.send(.seek(30), to: first) }
        current.withLock { $0 = replacement }
        queue.resume()
        #expect(await pending.value == .notRunning)
        #expect(deliveries.withLock { $0 } == 0)
        #expect(await sender.send(.seek(30), to: replacement) == .sent)
        #expect(deliveries.withLock { $0 } == 1)
    }
}
