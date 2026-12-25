//
//  AXPrimitivesTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import ApplicationServices
import CoreGraphics
import Foundation
import Testing
@testable import ThawAXCore

struct AXPrimitivesTests {
    @Test
    func `only this process counts as its own`() {
        #expect(AXPrimitives.isOwnProcess(getpid()))
        #expect(!AXPrimitives.isOwnProcess(getppid()))
        #expect(!AXPrimitives.isOwnProcess(0))
    }

    @Test
    func `frame is within uses the midpoint`() {
        let display = CGRect(x: 0, y: 0, width: 100, height: 100)
        #expect(AXPrimitives.frame(CGRect(x: 90, y: 90, width: 20, height: 20), isWithin: display))
        #expect(!AXPrimitives.frame(CGRect(x: 95, y: 95, width: 20, height: 20), isWithin: display))
    }

    @Test
    func `a parked frame belongs to no display`() {
        let display = CGRect(x: 0, y: 0, width: 100, height: 100)
        #expect(AXPrimitives.frame(CGRect(x: -1, y: 500, width: 20, height: 20), isWithin: display))
    }

    @Test
    func `an item frame overflowing the bar is cut to the bar its centre implies`() {
        // A 24 pt item reported as a 258 pt box centred on a 31 pt bar.
        let frame = CGRect(x: 3411, y: -113.5, width: 24, height: 258)
        #expect(AXPrimitives.itemFrame(frame, maximumHeight: 40, displayTop: 0)
            == CGRect(x: 3411, y: 0, width: 24, height: 31))
    }

    @Test
    func `popovers and off-centre boxes stay rejected`() {
        // Hangs below the bar.
        #expect(AXPrimitives.itemFrame(CGRect(x: 100, y: 24, width: 300, height: 250), maximumHeight: 40, displayTop: 0) == nil)
        // Reaches above the display but its centre implies no bar.
        #expect(AXPrimitives.itemFrame(CGRect(x: 100, y: -300, width: 24, height: 258), maximumHeight: 40, displayTop: 0) == nil)
        // Display unknown.
        #expect(AXPrimitives.itemFrame(CGRect(x: 100, y: -113.5, width: 24, height: 258), maximumHeight: 40, displayTop: nil) == nil)
    }

    @Test
    func `an ordinary item frame is kept as is`() {
        let frame = CGRect(x: 100, y: 3.5, width: 24, height: 24)
        #expect(AXPrimitives.itemFrame(frame, maximumHeight: 40, displayTop: nil) == frame)
        #expect(AXPrimitives.itemFrame(CGRect(x: 100, y: 0, width: 24, height: 0), maximumHeight: 40, displayTop: 0) == nil)
    }

    private func press(answering error: AXError, ownerPID: @escaping () -> pid_t? = { nil }) -> AXPrimitives.AXPressCommitResult {
        AXPrimitives.press(mayCommit: { true }, perform: { error }, ownerPID: ownerPID)
    }

    @Test
    func `press treats success as pressed`() {
        var askedOwner = false
        let result = press(answering: .success) {
            askedOwner = true
            return nil
        }
        #expect(result == .pressed)
        #expect(!askedOwner)
    }

    @Test
    func `press treats a plain failure as not pressed`() {
        #expect(press(answering: .failure) == .notPressed)
    }

    @Test
    func `press that cannot complete and shows no menu is uncertain`() {
        // The test process has no window on the popup menu layer. The app may still act on the press.
        #expect(press(answering: .cannotComplete) == .uncertain)
        #expect(press(answering: .cannotComplete) { getpid() } == .uncertain)
    }

    @Test
    func `no process is tracking an open menu at a bogus pid`() {
        #expect(!AXPrimitives.isTrackingOpenMenu(pid: -1))
    }

    @Test
    func `commit-gated press refuses before perform when authorization ended`() {
        var performCalls = 0
        let outcome = AXPrimitives.press(
            mayCommit: { false },
            perform: {
                performCalls += 1
                return .success
            },
            ownerPID: { nil }
        )
        #expect(outcome == .refused)
        #expect(performCalls == 0)
    }

    @Test
    func `commit-gated press invokes perform when still authorized`() {
        var performCalls = 0
        let outcome = AXPrimitives.press(
            mayCommit: { true },
            perform: {
                performCalls += 1
                return .success
            },
            ownerPID: { nil }
        )
        #expect(outcome == .pressed)
        #expect(performCalls == 1)
    }

    @Test
    func `attribute absence statuses stay distinct from AX error statuses`() {
        #expect(AXPrimitives.isAttributeAbsenceStatus(.noValue))
        #expect(AXPrimitives.isAttributeAbsenceStatus(.attributeUnsupported))
        #expect(!AXPrimitives.isAttributeAbsenceStatus(.cannotComplete))
        #expect(!AXPrimitives.isAttributeAbsenceStatus(.invalidUIElement))
        #expect(!AXPrimitives.isAttributeAbsenceStatus(.apiDisabled))
        #expect(!AXPrimitives.isAttributeAbsenceStatus(.failure))
        #expect(!AXPrimitives.isAttributeAbsenceStatus(.notImplemented))
    }

    @Test
    func `strict label extraction returns timedOut immediately when deadline already elapsed`() {
        let now = ContinuousClock.now
        let element = AXUIElementCreateApplication(getpid())
        let outcome = AXRawElementLabels.extractStrict(
            from: element,
            messagingTimeout: 0.05,
            deadline: now - .milliseconds(1),
            now: { now }
        )
        #expect(outcome == .timedOut)
    }

    @Test
    func `lenient listing extract keeps remaining fields when one attribute times out`() {
        let element = AXUIElementCreateApplication(getpid())
        let reader = AXLabelReader(
            stringAttribute: { _, attr in
                switch attr {
                case kAXIdentifierAttribute: .value("battery.status")
                case kAXDescriptionAttribute: .error(.cannotComplete)
                case kAXTitleAttribute: .value("100%")
                default: .absent
                }
            },
            children: { _ in .absent },
            setMessagingTimeout: { _, _ in .success }
        )
        let labels = AXRawElementLabels.extract(from: element, reader: reader)
        #expect(labels.identifier == "battery.status")
        #expect(labels.accessibilityDescription == nil)
        #expect(labels.title == "100%")
    }

    @Test
    func `strict label extraction re-arms timeout per message, declines below floor, and fails on setter error`() {
        let element = AXUIElementCreateApplication(getpid())
        let baseNow = ContinuousClock.now
        var virtualNow = baseNow
        let deadline = baseNow + .milliseconds(50)
        var armed: [(String, Float)] = []

        // 1. Happy path re-arms shrinking timeout before every attribute read.
        let trackingReader = AXLabelReader(
            stringAttribute: { _, attr in
                virtualNow += .milliseconds(10)
                switch attr {
                case kAXIdentifierAttribute: return .value("id.ok")
                case kAXDescriptionAttribute: return .value("desc.ok")
                case kAXTitleAttribute: return .value("title.ok")
                default: return .absent
                }
            },
            children: { _ in .absent },
            setMessagingTimeout: { _, timeout in
                armed.append(("set", timeout))
                return .success
            }
        )
        let ok = AXRawElementLabels.extractStrict(
            from: element,
            messagingTimeout: 0.05,
            deadline: deadline,
            now: { virtualNow },
            reader: trackingReader
        )
        #expect(ok == .labels(AXRawElementLabels(identifier: "id.ok", accessibilityDescription: "desc.ok", title: "title.ok")))
        #expect(armed.count == 3)
        #expect(abs(armed[0].1 - 0.05) < 0.001)
        #expect(abs(armed[1].1 - 0.04) < 0.001)
        #expect(abs(armed[2].1 - 0.03) < 0.001)

        // 2. Remainder below the 5 ms floor (4 ms left) declines without rounding up or calling stringAttribute.
        virtualNow = deadline - .milliseconds(4)
        var floorReads = 0
        var floorSets = 0
        let floorReader = AXLabelReader(
            stringAttribute: { _, _ in
                floorReads += 1
                return .value("nope")
            },
            children: { _ in .absent },
            setMessagingTimeout: { _, _ in
                floorSets += 1
                return .success
            }
        )
        let belowFloor = AXRawElementLabels.extractStrict(
            from: element,
            messagingTimeout: 0.05,
            deadline: deadline,
            now: { virtualNow },
            reader: floorReader
        )
        #expect(belowFloor == .timedOut)
        #expect(floorSets == 0)
        #expect(floorReads == 0)

        // 3. Failing messaging timeout setter fails closed immediately without sending any attribute message.
        virtualNow = baseNow
        var setterErrReads = 0
        let failingSetterReader = AXLabelReader(
            stringAttribute: { _, _ in
                setterErrReads += 1
                return .value("nope")
            },
            children: { _ in .absent },
            setMessagingTimeout: { _, _ in .invalidUIElement }
        )
        let setterErr = AXRawElementLabels.extractStrict(
            from: element,
            messagingTimeout: 0.05,
            deadline: deadline,
            now: { virtualNow },
            reader: failingSetterReader
        )
        #expect(setterErr == .error(.invalidUIElement))
        #expect(setterErrReads == 0)
    }

    @Test
    func `bounded messaging timeout compares exact duration against floor and never rounds Float upward`() {
        // 1 ps below the exact 5 ms floor is still above Float(0.005) (~4.999999888 ms): clean code
        // declines via the exact Duration floor, while M11z_floorRoundUp returns Float(0.005).
        let onePicosecondBelowFloor = Duration(secondsComponent: 0, attosecondsComponent: 5_000_000_000_000_000 - 1_000_000)
        #expect(AXPrimitives.boundedMessagingTimeout(remaining: onePicosecondBelowFloor, cap: 0.05) == nil)
        #expect(AXPrimitives.boundedMessagingTimeout(remaining: .milliseconds(5), cap: 0.05) == AXPrimitives.minimumElementMessagingTimeout)

        // 1 attosecond below an exact binary32 Float boundary (31.25 ms = 1/32 s): Double rounds up
        // to 0.03125, so exact component comparison must step down to Float(0.03125).nextDown.
        let exactBoundary = Duration(secondsComponent: 0, attosecondsComponent: 31_250_000_000_000_000)
        let oneAttosecondBelowBoundary = Duration(secondsComponent: 0, attosecondsComponent: 31_250_000_000_000_000 - 1)
        #expect(AXPrimitives.boundedMessagingTimeout(remaining: exactBoundary, cap: 0.05) == Float(0.03125))
        #expect(AXPrimitives.boundedMessagingTimeout(remaining: oneAttosecondBelowBoundary, cap: 0.05) == Float(0.03125).nextDown)

        // Float(0.05) is ~0.050000000745 > 0.05; downward rounding keeps the Float <= exact 50 ms.
        let fiftyMs = AXPrimitives.boundedMessagingTimeout(remaining: .milliseconds(50), cap: 0.05)
        #expect(fiftyMs != nil)
        if let fiftyMs {
            #expect(Double(fiftyMs) <= 0.05)
            #expect(fiftyMs >= AXPrimitives.minimumElementMessagingTimeout)
        }
        // Cap below floor is declined (M11z_floorRoundUp_clamp).
        #expect(AXPrimitives.boundedMessagingTimeout(remaining: .milliseconds(50), cap: 0.004) == nil)
    }

    @Test
    func `strict label extraction refuses with zero attribute reads if setter succeeds after deadline`() {
        let element = AXUIElementCreateApplication(getpid())
        let baseNow = ContinuousClock.now
        var virtualNow = baseNow
        let deadline = baseNow + .milliseconds(50)
        var attributeReads = 0
        let lateSetterReader = AXLabelReader(
            stringAttribute: { _, _ in
                attributeReads += 1
                return .value("never")
            },
            children: { _ in .absent },
            setMessagingTimeout: { _, _ in
                virtualNow = deadline + .milliseconds(1)
                return .success
            }
        )
        let outcome = AXRawElementLabels.extractStrict(
            from: element,
            messagingTimeout: 0.05,
            deadline: deadline,
            now: { virtualNow },
            reader: lateSetterReader
        )
        #expect(outcome == .timedOut)
        #expect(attributeReads == 0)
    }
}
