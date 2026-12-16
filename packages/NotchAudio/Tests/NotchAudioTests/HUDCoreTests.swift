//
//  HUDCoreTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
@testable import NotchAudio
import Testing

/// The HUDs' pure rules: key parsing, modifiers, the take rule, the press memory and liveness
/// (S10 plan §3, §6, §7).
@Suite("HUD keys and the take rule")
struct HUDCoreTests {
    private static let start = ContinuousClock.now

    /// A snapshot that takes every key: admitted, live, permitted, both parts on.
    private static func ready(at now: ContinuousClock.Instant = start) -> HUDSnapshot {
        var snapshot = HUDSnapshot()
        snapshot.admission = HUDAdmissionSnapshot(display: 1, surface: "notch-1", generation: 1, validUntil: now + .seconds(30), displayIsBuiltIn: true)
        snapshot.permissionsGranted = true
        snapshot.enabled = [.volume, .brightness]
        snapshot.volume = HUDVolumeCapability(canSet: true, canSetMute: true, isMuted: false)
        snapshot.volumeFeedbackOn = false
        snapshot.brightnessReady = true
        return snapshot
    }

    private func step(_ key: HUDKey, flags: UInt64 = 0, _ snapshot: HUDSnapshot = ready(), secure: Bool = false, at now: ContinuousClock.Instant = start) -> HUDStep? {
        HUDTakeRule.step(for: key, flags: flags, snapshot: snapshot, secureInput: secure, now: now)
    }

    // MARK: Parsing and modifiers

    @Test("A subtype-8 event's data1 gives its key, down, repeat or up; another key state is nothing")
    func parsesData1() throws {
        let down = try #require(HUDKeyEvent(data1: (0 << 16) | 0x0A00, flags: 0, time: Self.start))
        #expect(down.key == .soundUp)
        #expect(down.phase == .down)
        #expect(HUDKeyEvent(data1: (7 << 16) | 0x0A01, flags: 0, time: Self.start)?.phase == .repeat)
        #expect(HUDKeyEvent(data1: (3 << 16) | 0x0B00, flags: 0, time: Self.start)?.phase == .up)
        #expect(HUDKeyEvent(data1: (2 << 16) | 0x0C00, flags: 0, time: Self.start) == nil)
        #expect(HUDKeyEvent(data1: (16 << 16) | 0x0A00, flags: 0, time: Self.start)?.key == nil, "Play is never a HUD key")
    }

    @Test("Media and track keys pass. Illumination keys can only be observed.")
    func keySet() {
        #expect(Set(HUDKey.allCases.map(\.rawValue)) == [0, 1, 2, 3, 7, 21, 22, 23])
        for other in [16, 17, 18, 19, 20] {
            #expect(HUDKey(rawValue: other) == nil)
        }
    }

    @Test("No modifier is a plain step, ⇧⌥ a quarter step, and every other combination passes")
    func modifiers() {
        let shift = HUDStep.shift, control = HUDStep.control, option = HUDStep.option, command = HUDStep.command
        #expect(HUDStep.forFlags(0) == .plain)
        #expect(HUDStep.forFlags(shift | option) == .quarter)
        for passing in [shift, control, option, command, shift | control, option | command, shift | option | command, control | option] {
            #expect(HUDStep.forFlags(passing) == nil, "flags \(passing)")
        }
        // Fn, Caps Lock, the device bits and maskNonCoalesced are ignored.
        let ignored: UInt64 = 0x0080_0000 | 0x0001_0000 | 0x0000_0002 | 0x0000_0020 | 0x0000_0100
        #expect(HUDStep.forFlags(ignored) == .plain)
        #expect(HUDStep.forFlags(ignored | shift | option) == .quarter)
    }

    @Test("A step snaps to the step's boundaries and stays within 0 and 1")
    func stepping() {
        #expect(HUDLevelMath.stepped(0.5, direction: 1, step: .plain) == 0.5625)
        #expect(HUDLevelMath.stepped(0.5, direction: -1, step: .plain) == 0.4375)
        #expect(HUDLevelMath.stepped(0.53, direction: 1, step: .plain) == 0.5625, "Between steps: to the next boundary")
        #expect(HUDLevelMath.stepped(0.53, direction: -1, step: .plain) == 0.5)
        #expect(HUDLevelMath.stepped(1, direction: 1, step: .plain) == 1)
        #expect(HUDLevelMath.stepped(0, direction: -1, step: .plain) == 0)
        #expect(HUDLevelMath.stepped(0.5, direction: 1, step: .quarter) == 0.515625)
    }

    // MARK: The take rule

    @Test("Every key is taken when everything holds; secure input, permissions, a part off or admission gone pass it")
    func takeRule() {
        for key in HUDKey.allCases where key.part == .keyboard {
            var snapshot = Self.ready()
            snapshot.enabled.insert(.keyboard)
            #expect(step(key, snapshot) == nil)
        }
        for key in HUDKey.allCases where key.part != .keyboard {
            #expect(step(key) == .plain, "\(key)")
        }
        #expect(step(.soundUp, secure: true) == nil)
        var snapshot = Self.ready()
        snapshot.permissionsGranted = false
        #expect(step(.soundUp, snapshot) == nil)
        snapshot = Self.ready()
        snapshot.enabled = [.brightness]
        #expect(step(.soundUp, snapshot) == nil)
        #expect(step(.brightnessUp, snapshot) == .plain)
        snapshot = Self.ready()
        snapshot.admission.surface = nil
        #expect(step(.brightnessUp, snapshot) == nil)
        #expect(step(.soundUp, at: Self.start + .seconds(31)) == nil, "Admission past its lifetime is unknown")
    }

    @Test("Volume: feedback on passes; ⇧⌥ passes; mute needs canSetMute; up and down while muted need it too")
    func volumeRules() {
        var snapshot = Self.ready()
        snapshot.volumeFeedbackOn = true
        #expect(step(.soundUp, snapshot) == nil)
        #expect(step(.soundUp, flags: HUDStep.shift | HUDStep.option) == nil, "⇧ inverts the feedback sound")
        #expect(step(.brightnessUp, flags: HUDStep.shift | HUDStep.option) == .quarter)
        snapshot = Self.ready()
        snapshot.volume = HUDVolumeCapability(canSet: true, canSetMute: false, isMuted: false)
        #expect(step(.mute, snapshot) == nil)
        #expect(step(.soundUp, snapshot) == .plain)
        snapshot.volume.isMuted = true
        #expect(step(.soundUp, snapshot) == nil, "Up unmutes, so it needs canSetMute")
        snapshot.volume = HUDVolumeCapability(canSet: false, canSetMute: true, isMuted: false)
        #expect(step(.soundDown, snapshot) == nil)
        #expect(step(.mute, snapshot) == .plain)
    }

    @Test("Brightness needs a succeeded probe and the built-in display as the target")
    func brightnessRules() {
        var snapshot = Self.ready()
        snapshot.brightnessReady = false
        #expect(step(.brightnessDown, snapshot) == nil)
        snapshot = Self.ready()
        snapshot.admission.displayIsBuiltIn = false
        #expect(step(.brightnessDown, snapshot) == nil, "An external display holds the active bar")
        #expect(step(.soundUp, snapshot) == .plain)
    }

    @Test("A frozen writer, a frozen main actor or an unanswered HUD request pass the key, the first down after the freeze included")
    func liveness() {
        var snapshot = Self.ready()
        snapshot.liveness.writerOldestPending = Self.start - .milliseconds(300)
        #expect(step(.soundUp, snapshot) == nil)
        snapshot.liveness.writerOldestPending = Self.start - .milliseconds(100)
        #expect(step(.soundUp, snapshot) == .plain, "Busy, but under the window")
        snapshot = Self.ready()
        snapshot.liveness.mainBusySince = Self.start - .milliseconds(260)
        #expect(step(.soundUp, snapshot) == nil)
        snapshot = Self.ready()
        snapshot.liveness.presenterPending = (request: 1, since: Self.start - .milliseconds(20))
        #expect(step(.soundUp, snapshot) == nil, "A new down waits for the previous acknowledgement, however recent")
        snapshot.liveness.presenterPending = nil
        #expect(step(.soundUp, snapshot) == .plain)
    }

    // MARK: The press memory

    @Test("The down's answer holds for its repeats and up; a repeat or up with no down passes; a second down gets the held answer")
    func pressMemory() {
        var memory = HUDPressMemory()
        let at = Self.start
        let down = memory.route(HUDKeyEvent(keyType: 0, phase: .down, time: at)) { _ in .plain }
        #expect(down.press != nil)
        #expect(memory.route(HUDKeyEvent(keyType: 0, phase: .repeat, time: at)) { _ in nil } == down)
        #expect(memory.route(HUDKeyEvent(keyType: 0, phase: .down, time: at)) { _ in nil } == down, "Held")
        #expect(memory.route(HUDKeyEvent(keyType: 0, phase: .up, time: at)) { _ in nil } == down)
        #expect(memory.route(HUDKeyEvent(keyType: 0, phase: .up, time: at)) { _ in .plain } == .pass, "An orphan up")
        #expect(memory.route(HUDKeyEvent(keyType: 1, phase: .repeat, time: at)) { _ in .plain } == .pass, "An orphan repeat")
        let passing = memory.route(HUDKeyEvent(keyType: 1, phase: .down, time: at)) { _ in nil }
        #expect(passing == .pass)
        #expect(memory.route(HUDKeyEvent(keyType: 1, phase: .repeat, time: at)) { _ in .plain } == .pass, "A passed press stays passed")
    }

    @Test("A press flipped to pass passes its repeats and up; clearing forgets every press")
    func passRestAndClear() throws {
        var memory = HUDPressMemory()
        let at = Self.start
        let press = try #require(memory.route(HUDKeyEvent(keyType: 2, phase: .down, time: at)) { _ in .plain }.press)
        memory.passRest(of: press)
        #expect(memory.route(HUDKeyEvent(keyType: 2, phase: .repeat, time: at)) { _ in .plain } == .pass)
        #expect(memory.route(HUDKeyEvent(keyType: 2, phase: .up, time: at)) { _ in .plain } == .pass)
        _ = memory.route(HUDKeyEvent(keyType: 3, phase: .down, time: at)) { _ in .plain }
        memory.clear()
        #expect(memory.route(HUDKeyEvent(keyType: 3, phase: .up, time: at)) { _ in .plain } == .pass)
    }

    @Test("The module never posts an event: no CGEventPost, postToPid or postToPSN in its sources or the app's HUD glue")
    func noPosting() throws {
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let files = try #require(FileManager.default.enumerator(at: package.appendingPathComponent("Sources"), includingPropertiesForKeys: nil)?.allObjects as? [URL])
        let glue = package.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Thaw/Notch/NotchSuiteController+HUDs.swift")
        let swift = files.filter { $0.pathExtension == "swift" } + [glue]
        #expect(swift.count > 1)
        for file in swift {
            let text = try String(contentsOf: file, encoding: .utf8)
            for posting in ["CGEventPost", ".post(tap", "postToPid", "postToPSN", ".post(to"] {
                #expect(!text.contains(posting), "\(file.lastPathComponent): \(posting)")
            }
        }
    }
}
