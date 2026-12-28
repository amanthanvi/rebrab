//
//  CaptureTicketReadTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarModel
import os.lock
import Testing
@testable import ThawCapture

/// When a ticket reads the Screen Recording grant live, which is slow once it's given: never with no UI open, and as
/// before with one. Verdicts are compared with the order before, which read the grant first. They are the same but for
/// one, meant to differ: see opensDuringTheOldRead.
@Suite("Capture tickets: when they read the grant")
struct CaptureTicketReadTests {
    enum Surface: CaseIterable, Sendable {
        case closed, open, leased, openAndLeased

        var state: CaptureUIState {
            var state = CaptureUIState()
            if self == .closed || self == .leased { state.setActive(false) }
            if self == .leased || self == .openAndLeased { state.beginOneshot() }
            return state
        }
    }

    /// Everything a ticket looks at, this test's own: the UI, the app's verdict on the grant, and what macOS answers.
    struct Fixture: Sendable {
        let ui: OSAllocatedUnfairLock<CaptureUIState>
        var granted = true
        var seenTrue = true
        var answer = true
        let reads = OSAllocatedUnfairLock(initialState: 0)
        /// What happens while macOS answers.
        var duringRead: @Sendable (OSAllocatedUnfairLock<CaptureUIState>) -> Void = { _ in }

        init(_ ui: Surface) {
            self.ui = OSAllocatedUnfairLock(initialState: ui.state)
        }

        var readCount: Int { reads.withLock { $0 } }

        func run<T: Sendable>(_ body: @Sendable () async -> T) async -> T {
            await ScreenCapture.$captureUIState.withValue(ui) {
                await ScreenCapture.$preflightSeenTrue.withValue(OSAllocatedUnfairLock(initialState: seenTrue)) {
                    await ScreenCapture.$screenRecordingGrantOverride.withValue(granted) {
                        await ScreenCapture.$preflightOverride.withValue({
                            reads.withLock { $0 += 1 }
                            duringRead(ui)
                            return answer
                        }, operation: body)
                    }
                }
            }
        }
    }

    /// The order before: the grant, then the UI.
    @Sendable private static func ticketGrantFirst() -> UInt64? {
        guard !CaptureRefusal.isOn, ScreenCapture.isScreenRecordingGranted, !ScreenCapture.isRevokedSincePreflightSeen else { return nil }
        return ScreenCapture.captureUIState.withLock { $0.ticket }
    }

    @Test("Every ticket is given or refused as when the grant was read first, and with no UI open nothing reads it", arguments: Surface.allCases, [false, true])
    func verdicts(ui: Surface, refusedForTesting: Bool) async {
        for granted in [true, false] {
            for seenTrue in [true, false] {
                for answer in [true, false] {
                    var now = Fixture(ui), before = Fixture(ui)
                    (now.granted, now.seenTrue, now.answer) = (granted, seenTrue, answer)
                    (before.granted, before.seenTrue, before.answer) = (granted, seenTrue, answer)
                    let (ticket, expected) = await CaptureRefusal.$overrideForTesting.withValue(refusedForTesting) {
                        await (now.run { ScreenCapture.captureUITicket() }, before.run { Self.ticketGrantFirst() })
                    }
                    let row = "granted \(granted), seen true \(seenTrue), macOS says \(answer)"
                    #expect(ticket == expected, "\(row)")
                    #expect(now.readCount == (ui == .closed ? 0 : before.readCount), "\(row)")
                    let accepts = await CaptureRefusal.$overrideForTesting.withValue(refusedForTesting) {
                        await now.run { ScreenCapture.acceptsCaptures }
                    }
                    #expect(accepts == (expected != nil), "\(row)")
                }
            }
        }
    }

    @Test("What happens to the UI during the read counts as before: a UI that closes stops the capture, one that reopens admits a new one")
    func changesDuringTheRead() async {
        let changes: [(String, Surface, @Sendable (OSAllocatedUnfairLock<CaptureUIState>) -> Void)] = [
            ("closes", .open, { ui in ui.withLock { $0.setActive(false) } }),
            ("closes and opens", .open, { ui in ui.withLock { $0.setActive(false); $0.setActive(true) } }),
            ("the lease ends", .leased, { ui in ui.withLock { $0.endOneshot() } }),
            ("a UI opens during a lease", .leased, { ui in ui.withLock { $0.setActive(true) } }),
            ("the UI closes during a lease", .openAndLeased, { ui in ui.withLock { $0.setActive(false) } }),
        ]
        for (name, ui, change) in changes {
            var now = Fixture(ui), before = Fixture(ui)
            now.duringRead = change
            before.duringRead = change
            let ticket = await now.run { ScreenCapture.captureUITicket() }
            #expect(await ticket == before.run { Self.ticketGrantFirst() }, "\(name)")
            #expect(now.readCount == 1, "\(name)")
        }
    }

    @Test("The one intended difference: a UI that opens during the read the old order made got a ticket; now the capture is refused unread, and the next one, which the UI asks for itself, gets it", arguments: [true, false])
    func opensDuringTheOldRead(asLease: Bool) async {
        var now = Fixture(.closed), before = Fixture(.closed)
        let open: @Sendable (OSAllocatedUnfairLock<CaptureUIState>) -> Void = { ui in
            ui.withLock { asLease ? $0.beginOneshot() : $0.setActive(true) }
        }
        now.duringRead = open
        before.duringRead = open
        #expect(await before.run { Self.ticketGrantFirst() } != nil)
        #expect(await now.run { ScreenCapture.captureUITicket() } == nil)
        #expect(now.readCount == 0)
        now.duringRead = { _ in }
        open(now.ui)
        #expect(await now.run { ScreenCapture.captureUITicket() } != nil)
        #expect(now.readCount == 1)
    }

    @Test("With no UI open, nothing a picture pass asks for reads the grant; once one opens, the next ticket is given and read for")
    func noUIOpen() async {
        let fixture = Fixture(.closed)
        await fixture.run {
            // A broken gate must fail here, never reach a real capture (which could raise the prompt).
            guard ScreenCapture.captureUITicket() == nil else {
                Issue.record("a ticket with no UI open; the captures weren't tried")
                return
            }
            #expect(await ScreenCapture.captureMenuBarHostingWindowAsync(displayID: CGMainDisplayID()) == nil)
            #expect(await ScreenCapture.captureOwnerBarWindow(windowID: 1, frame: CGRect(x: 0, y: 0, width: 8, height: 8)) == nil)
            #expect(await ScreenCapture.captureMenuBarDisplayStripAsync(displayID: CGMainDisplayID()) == nil)
            #expect(await ScreenCapture.captureWindows(with: [1], screenBounds: CGRect(x: 0, y: 0, width: 8, height: 8)) == nil)
            #expect(await Self.unreachableClient.captureMenuBarHostingWindow(displayID: CGMainDisplayID()) == nil)
            #expect(!ScreenCapture.acceptsCaptures)
        }
        #expect(fixture.readCount == 0)
        fixture.ui.withLock { $0.setActive(true) }
        #expect(await fixture.run { ScreenCapture.captureUITicket() } != nil)
        #expect(fixture.readCount == 1)
    }

    @Test("With a UI open or a lease, every check still reads live: one for the ticket, one each time it's checked, all before a capture is sent", arguments: [Surface.open, .leased])
    func readsAsBefore(ui: Surface) async throws {
        let fixture = Fixture(ui)
        let taken = await fixture.run { ScreenCapture.captureUITicket() }
        let ticket = try #require(taken)
        #expect(fixture.readCount == 1)
        #expect(await fixture.run { ScreenCapture.isCaptureUITicketCurrent(ticket) })
        #expect(fixture.readCount == 2)
        // The client can't reach a helper, so it stops where it would send: after two checks of its own.
        _ = await fixture.run { await Self.unreachableClient.captureMenuBarHostingWindow(displayID: CGMainDisplayID(), visibilityGeneration: ticket) }
        #expect(fixture.readCount == 4)
        var revoked = fixture
        revoked.answer = false
        #expect(await revoked.run { !ScreenCapture.isCaptureUITicketCurrent(ticket) })
    }

    /// No such service exists, so nothing this client asks for can be captured.
    private static let unreachableClient = MenuBarCaptureServiceClient(serviceName: "com.amanthanvi.rebrab-test.no-such-service")
}
