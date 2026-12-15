//
//  FullScreenSpaceSignalTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import Thaw

/// The drawn-bar check counts a full-screen Space as "bar not drawn" unless the pointer is at the top, from public API
/// only (FullScreenSpaceSignal). Frames are the research's (2026-11-29): a notched 1728 × 1117 display, where the
/// full-screen window and a maximized one share the frame below the notch.
@MainActor
@Suite("A full-screen Space reads as the bar not drawn")
struct FullScreenSpaceSignalTests {
    typealias Signal = FullScreenSpaceSignal
    static let notched = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    static let belowNotch = CGRect(x: 0, y: 33, width: 1728, height: 1084)
    static let external = CGRect(x: 1728, y: 0, width: 1920, height: 1080)
    static let ownPID: pid_t = 10
    static let app: pid_t = 20

    @Test("A window spans its display from the top or from below the notch, to the bottom; a smaller one, or another display's, doesn't")
    func spans() {
        #expect(Signal.spans(Self.belowNotch, Self.notched))
        #expect(Signal.spans(Self.external, Self.external), "a display without a notch: the whole display")
        #expect(!Signal.spans(CGRect(x: 200, y: 485, width: 640, height: 432), Self.notched))
        #expect(!Signal.spans(CGRect(x: 0, y: 33, width: 1728, height: 900), Self.notched), "not down to the bottom")
        #expect(!Signal.spans(CGRect(x: 0, y: 120, width: 1728, height: 997), Self.notched), "starts too far down")
        #expect(!Signal.spans(Self.belowNotch, Self.external))
    }

    private func hides(
        _ windows: [Signal.Window],
        frontmost: pid_t? = Self.app,
        fullScreen: Set<pid_t>,
        pointerInTopBand: Bool = false,
        display: CGRect = Self.notched,
        asked: inout [pid_t]
    ) -> Bool {
        Signal.hidesBar(display: display, windows: windows, frontmostPID: frontmost, ownPID: Self.ownPID, pointerInTopBand: pointerInTopBand) {
            asked.append($0.pid)
            return fullScreen.contains($0.pid)
        }
    }

    @Test("The frontmost app's full-screen window hides the bar; its maximized one at the same frame doesn't")
    func bothWays() {
        var asked: [pid_t] = []
        let window = Signal.Window(pid: Self.app, bounds: Self.belowNotch)
        #expect(hides([window], fullScreen: [Self.app], asked: &asked))
        #expect(!hides([window], fullScreen: [], asked: &asked), "maximized: AXFullScreen is false")
        #expect(!hides([], fullScreen: [Self.app], asked: &asked), "a normal desktop with nothing spanning it")
        #expect(asked == [Self.app, Self.app])
    }

    @Test("With the pointer in the top band, where macOS slides the bar down, nothing is asked and the window server's answer stands")
    func pointerAtTop() {
        var asked: [pid_t] = []
        let window = Signal.Window(pid: Self.app, bounds: Self.belowNotch)
        #expect(!hides([window], fullScreen: [Self.app], pointerInTopBand: true, asked: &asked))
        #expect(asked.isEmpty)
    }

    @Test("A background app's spanning window is never asked about: only the frontmost app is, and only its spanning window")
    func onlyTheFrontmostApp() {
        var asked: [pid_t] = []
        let background = Signal.Window(pid: 30, bounds: Self.belowNotch)
        let small = Signal.Window(pid: Self.app, bounds: CGRect(x: 200, y: 485, width: 640, height: 432))
        #expect(!hides([background, small], fullScreen: [30, Self.app], asked: &asked), "a background app's maximized window")
        #expect(asked.isEmpty, "no Accessibility read at all")
        #expect(!hides([background], frontmost: nil, fullScreen: [30], asked: &asked), "no frontmost app")
        #expect(!hides([Signal.Window(pid: Self.ownPID, bounds: Self.belowNotch)], frontmost: Self.ownPID, fullScreen: [Self.ownPID], asked: &asked))
        #expect(asked.isEmpty, "Rebrab itself frontmost asks nothing")
        let spanning = Signal.Window(pid: Self.app, bounds: Self.belowNotch)
        #expect(hides([background, small, spanning], fullScreen: [Self.app], asked: &asked))
        #expect(asked == [Self.app], "one read, of the frontmost app")
        asked = []
        let external = Signal.Window(pid: Self.app, bounds: Self.external)
        #expect(!hides([external], fullScreen: [Self.app], asked: &asked), "its window on another display")
        #expect(hides([external], fullScreen: [Self.app], display: Self.external, asked: &asked), "on that display it counts")
    }

    // MARK: The cache

    /// Lets an observer on the main queue run, whether the center ran it inline or queued it.
    private static func settle() async {
        for _ in 0 ..< 5 { await Task.yield() }
    }

    @Test("Within a second the cache answers without a read; after a second, or a Space or app change, it reads again")
    func cache() {
        var elapsed: Duration = .zero
        let start = ContinuousClock.now
        let cache = FullScreenSpaceCache(now: { start + elapsed })
        let key = FullScreenSpaceCache.Key(displayID: 1, pid: Self.app, bounds: Self.belowNotch)
        var reads = 0
        func read() -> Bool {
            reads += 1
            return true
        }
        #expect(cache.answer(for: key, read: read))
        elapsed = .milliseconds(999)
        #expect(cache.answer(for: key, read: read))
        #expect(reads == 1, "reused within a second")
        elapsed = .seconds(1)
        _ = cache.answer(for: key, read: read)
        #expect(reads == 2, "read again after a second")

        cache.invalidate() // What a Space change or the frontmost app changing does.
        _ = cache.answer(for: key, read: read)
        #expect(reads == 3, "read again at once after a Space change")

        var moved = key
        moved.bounds = CGRect(x: 0, y: 33, width: 1728, height: 1000)
        _ = cache.answer(for: moved, read: read)
        var otherApp = key
        otherApp.pid = 99
        _ = cache.answer(for: otherApp, read: read)
        #expect(reads == 5, "another window or another frontmost app is another key")
        #expect(cache.reads == 5)
    }

    @Test("A read the app didn't answer counts as no full-screen Space and is kept ten seconds, unless the Space or app changes")
    func failedReadKept() {
        var elapsed: Duration = .zero
        let start = ContinuousClock.now
        let cache = FullScreenSpaceCache(now: { start + elapsed })
        let key = FullScreenSpaceCache.Key(displayID: 1, pid: Self.app, bounds: Self.belowNotch)
        var reads = 0
        var reply: Bool? // nil: timed out
        func read() -> Bool? {
            reads += 1
            return reply
        }
        #expect(!cache.answer(for: key, read: read), "a hung app reads as no full-screen Space")
        elapsed = .milliseconds(9_999)
        #expect(!cache.answer(for: key, read: read))
        #expect(reads == 1, "one timeout in ten seconds, not one a second")
        elapsed = .seconds(10)
        reply = true
        #expect(cache.answer(for: key, read: read))
        #expect(reads == 2, "asked again after ten seconds")
        elapsed += .seconds(1)
        #expect(cache.answer(for: key, read: read))
        #expect(reads == 3, "an answer is kept one second, as before")

        reply = nil
        elapsed += .seconds(1)
        _ = cache.answer(for: key, read: read)
        cache.invalidate()
        reply = false
        _ = cache.answer(for: key, read: read)
        #expect(reads == 5, "a Space or app change asks again at once, failed or not")
    }

    @Test("The live cache drops its answers when macOS reports a Space change or another app activating")
    func liveCacheInvalidation() async {
        let cache = Signal.cache
        let key = FullScreenSpaceCache.Key(displayID: 777, pid: Self.app, bounds: Self.belowNotch)
        var reads = 0
        _ = cache.answer(for: key) { reads += 1; return false }
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: NSWorkspace.shared)
        await Self.settle()
        _ = cache.answer(for: key) { reads += 1; return false }
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: NSWorkspace.shared)
        await Self.settle()
        _ = cache.answer(for: key) { reads += 1; return false }
        #expect(reads == 3)
    }

    @Test("Only a drawn answer is turned into not drawn; hidden and unknown stay, and aren't asked about")
    func combined() {
        #expect(Signal.drawn(windowServer: true, fullScreenHidesBar: true) == false)
        #expect(Signal.drawn(windowServer: true, fullScreenHidesBar: false) == true)
        var asked = 0
        func ask() -> Bool {
            asked += 1
            return true
        }
        #expect(Signal.drawn(windowServer: false, fullScreenHidesBar: ask()) == false)
        #expect(Signal.drawn(windowServer: nil, fullScreenHidesBar: ask()) == nil, "unknown still writes, as before")
        #expect(asked == 0)
    }

    // MARK: The callers' refusals

    /// What isSystemMenuBarDrawn answers in a full-screen Space with the pointer away from the top: the bar's window is at
    /// the top, so the window server says drawn.
    static var fullScreenAnswer: Bool? {
        Signal.drawn(windowServer: true, fullScreenHidesBar: true)
    }

    @Test("In a full-screen Space a Layout edit is refused with the hidden-bar reason, and an automatic pass skips")
    func hiddenBarGate() {
        #expect(HiddenBarGate.decision(barDrawn: Self.fullScreenAnswer, isExplicit: true) == .refuse)
        #expect(HiddenBarGate.decision(barDrawn: Self.fullScreenAnswer, isExplicit: false) == .skip)
        #expect(HiddenBarGate.decision(barDrawn: Signal.drawn(windowServer: true, fullScreenHidesBar: false), isExplicit: true) == .write)
    }

    @Test("In a full-screen Space Organize refuses with the hidden-bar reason")
    func organize() {
        let barHidden = HiddenBarGate.decision(barDrawn: Self.fullScreenAnswer, isExplicit: true) != .write
        let gates = OrganizeRun.Gates(underRebrab: true, canWriteTable: true, stoodDown: false, screenLocked: false, barHidden: barHidden)
        #expect(gates.refusal == HiddenBarGate.refusal.message)
    }

    @Test("In a full-screen Space drift correction stands aside")
    func driftStandsAside() {
        let eligibility = DriftCorrection.Eligibility(barHidden: Self.fullScreenAnswer == false)
        #expect(!eligibility.allowsCorrection)
        #expect(DriftCorrection.Eligibility(barHidden: Signal.drawn(windowServer: true, fullScreenHidesBar: false) == false).allowsCorrection)
    }
}
