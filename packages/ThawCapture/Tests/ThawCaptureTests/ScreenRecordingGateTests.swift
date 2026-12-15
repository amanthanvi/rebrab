//
//  ScreenRecordingGateTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarModel
import Testing
@testable import ThawCapture

/// #201: no capture starts without Screen Recording. Every capture takes a ticket first, so the ticket is the spy: with
/// the grant reported missing there is none, even under a one-shot lease, and every capture entry returns nothing.
@Suite("Captures wait for Screen Recording")
struct ScreenRecordingGateTests {
    @Test("Without the grant there is no ticket, even with a lease, and a ticket taken earlier stops admitting its capture")
    func noGrantNoTicket() async throws {
        let taken = await ScreenCapture.$screenRecordingGrantOverride.withValue(true) {
            await ScreenCapture.withOneshotCaptureTicket { ScreenCapture.captureUITicket() }
        }
        let earlier = try #require(taken)
        await ScreenCapture.$screenRecordingGrantOverride.withValue(false) {
            await ScreenCapture.withOneshotCaptureTicket {
                #expect(ScreenCapture.captureUITicket() == nil)
                #expect(!ScreenCapture.acceptsCaptures)
                #expect(!ScreenCapture.isCaptureUITicketCurrent(earlier))
            }
        }
    }

    @Test("Without the grant every capture entry returns nothing: windows, the composite, the hosting window and the strip")
    func noGrantNoCapture() async {
        await ScreenCapture.$screenRecordingGrantOverride.withValue(false) {
            await ScreenCapture.withOneshotCaptureTicket {
                // A broken gate must fail here, never reach a real capture (which could raise the prompt).
                guard ScreenCapture.captureUITicket() == nil else {
                    Issue.record("a ticket without the grant; the captures weren't tried")
                    return
                }
                #expect(await ScreenCapture.captureWindows(with: [1], screenBounds: CGRect(x: 0, y: 0, width: 8, height: 8)) == nil)
                #expect(await ScreenCapture.compositeWindows([1], in: CGRect(x: 0, y: 0, width: 8, height: 8), options: []) == nil)
                #expect(await ScreenCapture.captureMenuBarHostingWindowAsync(displayID: CGMainDisplayID()) == nil)
                #expect(await ScreenCapture.captureMenuBarDisplayStripAsync(displayID: CGMainDisplayID()) == nil)
            }
        }
    }

    @Test("With the grant, as before: a lease gives a ticket, and it admits its capture")
    func grantedAsBefore() async throws {
        let admitted = await ScreenCapture.$screenRecordingGrantOverride.withValue(true) {
            await ScreenCapture.withOneshotCaptureTicket {
                ScreenCapture.captureUITicket().map { (ScreenCapture.isCaptureUITicketCurrent($0), ScreenCapture.acceptsCaptures) }
            }
        }
        let (current, accepts) = try #require(admitted)
        #expect(current)
        #expect(accepts)
    }

    @Test("Refused for testing, there is no ticket even with the grant and a lease, and every capture entry returns nothing")
    func refusedForTesting() async {
        let before = CaptureRefusal.refusedCount
        await CaptureRefusal.$overrideForTesting.withValue(true) {
            await ScreenCapture.$screenRecordingGrantOverride.withValue(true) {
                await ScreenCapture.withOneshotCaptureTicket {
                    // A broken gate must fail here, never reach a real capture (which could raise the prompt).
                    guard ScreenCapture.captureUITicket() == nil else {
                        Issue.record("a ticket while captures are refused; the captures weren't tried")
                        return
                    }
                    #expect(!ScreenCapture.acceptsCaptures)
                    #expect(await ScreenCapture.captureWindows(with: [1], screenBounds: CGRect(x: 0, y: 0, width: 8, height: 8)) == nil)
                    #expect(await ScreenCapture.compositeWindows([1], in: CGRect(x: 0, y: 0, width: 8, height: 8), options: []) == nil)
                    #expect(await ScreenCapture.captureMenuBarHostingWindowAsync(displayID: CGMainDisplayID()) == nil)
                    #expect(await ScreenCapture.captureMenuBarDisplayStripAsync(displayID: CGMainDisplayID()) == nil)
                }
            }
        }
        #expect(CaptureRefusal.refusedCount > before, "the refusals were counted")
    }

    @Test("A ticket taken before the refusal stops admitting its capture once it is on")
    func refusalRetiresATicket() async throws {
        let taken = await ScreenCapture.$screenRecordingGrantOverride.withValue(true) {
            await ScreenCapture.withOneshotCaptureTicket { ScreenCapture.captureUITicket() }
        }
        let earlier = try #require(taken)
        await ScreenCapture.$screenRecordingGrantOverride.withValue(true) {
            await ScreenCapture.withOneshotCaptureTicket {
                #expect(ScreenCapture.isCaptureUITicketCurrent(earlier))
                CaptureRefusal.$overrideForTesting.withValue(true) {
                    #expect(!ScreenCapture.isCaptureUITicketCurrent(earlier))
                }
            }
        }
    }

    @Test("The app's tickets wait for the grant; the capture helper's, which the app's ticket already gated, don't")
    func onlyTheAppWaits() {
        #expect(ScreenCapture.ticketsNeedScreenRecording, "on by default, so a new process fails closed")
        #expect(!ScreenCapture.grantAdmits(needsGrant: true, granted: false))
        #expect(ScreenCapture.grantAdmits(needsGrant: true, granted: true))
        #expect(ScreenCapture.grantAdmits(needsGrant: false, granted: false))
    }
}
