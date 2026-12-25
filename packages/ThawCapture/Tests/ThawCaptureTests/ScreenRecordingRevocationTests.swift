//
//  ScreenRecordingRevocationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import os.lock
import ScreenCaptureKit
import Testing
@testable import ThawCapture

/// Screen Recording turned off while the app runs (ONB-016): a ticket refuses once the preflight that read true reads
/// false, but never for a grant only the probe established; only the person's refusal (userDeclined) marks the grant
/// lost from a failed capture; a revocation retires every stream through one entry point.
@Suite("Screen Recording revocation", .serialized, OwnPreflightSeen())
struct ScreenRecordingRevocationTests {
    private final class Box: @unchecked Sendable {
        let value = OSAllocatedUnfairLock(initialState: true)
        var current: Bool { value.withLock { $0 } }
        func set(_ new: Bool) { value.withLock { $0 = new } }
    }

    private func ticket(preflight: Box) async -> UInt64? {
        await ScreenCapture.$preflightOverride.withValue({ preflight.current }, operation: {
            await ScreenCapture.$screenRecordingGrantOverride.withValue(true) {
                await ScreenCapture.withOneshotCaptureTicket { ScreenCapture.captureUITicket() }
            }
        })
    }

    @Test("A preflight seen true and now false refuses tickets, and an earlier ticket stops admitting its capture")
    func seenTrueThenFalseRefuses() async throws {
        let preflight = Box()
        // The app's watcher reads the preflight while the grant holds, which notes it true.
        let readTrue = ScreenCapture.$preflightOverride.withValue({ preflight.current }, operation: { ScreenCapture.preflightScreenRecording() })
        #expect(readTrue)
        #expect(ScreenCapture.preflightSeenTrue.withLock { $0 })
        let earlier = try #require(await ticket(preflight: preflight))
        preflight.set(false)
        #expect(await ticket(preflight: preflight) == nil)
        let current = await ScreenCapture.$preflightOverride.withValue({ preflight.current }, operation: {
            await ScreenCapture.$screenRecordingGrantOverride.withValue(true) {
                await ScreenCapture.withOneshotCaptureTicket { ScreenCapture.isCaptureUITicketCurrent(earlier) }
            }
        })
        #expect(!current)
    }

    @Test("A grant the probe established while the preflight still lags it is never refused")
    func lagIsNotRevocation() async {
        let preflight = Box()
        preflight.set(false)
        #expect(await ticket(preflight: preflight) != nil)
        #expect(!ScreenCapture.preflightSeenTrue.withLock { $0 })
    }

    @Test("Only ScreenCaptureKit's user-declined error counts as the person's refusal")
    func onlyUserDeclined() {
        let declined = NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.userDeclined.rawValue)
        let otherStream = NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.failedToStart.rawValue)
        let other = NSError(domain: NSCocoaErrorDomain, code: SCStreamError.Code.userDeclined.rawValue)
        #expect(ScreenCapture.isUserDeclined(declined))
        #expect(!ScreenCapture.isUserDeclined(otherStream))
        #expect(!ScreenCapture.isUserDeclined(other))
        #expect(!ScreenCapture.isUserDeclined(CancellationError()))
    }

    @Test("A declined capture marks the grant lost and tells the app; any other failure changes nothing")
    func declinedFailure() {
        let told = OSAllocatedUnfairLock(initialState: 0)
        let previous = ScreenCapture.onCaptureDeclined
        defer {
            ScreenCapture.onCaptureDeclined = previous
            ScreenCapture.cachedPermissionResult.withLock { $0 = nil }
        }
        ScreenCapture.onCaptureDeclined = { told.withLock { $0 += 1 } }
        ScreenCapture.adoptCachedScreenRecordingPermission(true)
        ScreenCapture.noteCaptureFailure(NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.failedToStart.rawValue))
        ScreenCapture.noteCaptureFailure(CancellationError())
        #expect(ScreenCapture.cachedPermissionResult.withLock { $0 } == true)
        #expect(told.withLock { $0 } == 0)
        ScreenCapture.noteCaptureFailure(NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.userDeclined.rawValue))
        #expect(ScreenCapture.cachedPermissionResult.withLock { $0 } == false)
        #expect(told.withLock { $0 } == 1)
    }

    @Test("A revocation retires through its one entry point")
    func retireAll() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let previous = ScreenCapture.retireForRevocation
        defer { ScreenCapture.retireForRevocation = previous }
        ScreenCapture.retireForRevocation = { calls.withLock { $0 += 1 } }
        ScreenCapture.retireAllForRevocation()
        for _ in 0 ..< 100 where calls.withLock({ $0 }) == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(calls.withLock { $0 } == 1)
        // The live retirer with nothing open retires nothing and returns.
        await previous()
    }

    @Test("Adopting the app's verdict sets the cache with no read")
    func adopt() {
        defer { ScreenCapture.cachedPermissionResult.withLock { $0 = nil } }
        ScreenCapture.adoptCachedScreenRecordingPermission(false)
        #expect(ScreenCapture.hasCachedScreenRecordingPermission == false)
        ScreenCapture.adoptCachedScreenRecordingPermission(true)
        #expect(ScreenCapture.hasCachedScreenRecordingPermission)
    }
}

/// Gives each test its own preflightSeenTrue, unset, so the tests that run beside it don't see a revocation.
private struct OwnPreflightSeen: SuiteTrait, TestTrait, TestScoping {
    let isRecursive = true

    func provideScope(for _: Test, testCase _: Test.Case?, performing test: @concurrent @Sendable () async throws -> Void) async throws {
        try await ScreenCapture.$preflightSeenTrue.withValue(OSAllocatedUnfairLock(initialState: false)) { try await test() }
    }
}
