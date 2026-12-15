//
//  OverflowSpacerDebugGuardTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import ApplicationServices
import CoreGraphics
import Foundation
import Testing
@testable import Thaw

/// Debug-only gate, resumed-probe live trust guard, structural-only AX reader,
/// teardown cleanup, role-allowlist redaction, and injected width for `OverflowSpacer`
/// (wringer 04#1.1, RC8, Sol 7, Opus S3).
@MainActor
@Suite("OverflowSpacer Debug gate and privacy guards", .serialized, .scratchDefaults)
struct OverflowSpacerDebugGuardTests {
    @Test("AppDelegate.shouldStartOverflowSpacer matches compilation configuration")
    func shouldStartOverflowSpacerMatchesBuildConfiguration() {
        #if DEBUG
            #expect(AppDelegate.shouldStartOverflowSpacer)
        #else
            #expect(!AppDelegate.shouldStartOverflowSpacer)
        #endif
    }

    #if DEBUG
        @Test("Revoking trust after scheduleProbe runs zero AX queries upon resume")
        func resumedProbeSkipsAXWhenTrustRevoked() async throws {
            let trusted = FixtureState(true)
            let sleepGate = ProbeSleepGate()
            defer { sleepGate.resume() }
            var axCalls = 0
            var logs: [String] = []

            let fakeSource = OverflowSpacerAXSource(
                menuBarRoots: { _, _ in axCalls += 1; return [] },
                structuralAttributes: { _, _, _ in axCalls += 1; return nil },
                hitTest: { _, _ in axCalls += 1; return nil },
                structuralFrame: { _, _ in axCalls += 1; return nil },
                structuralRole: { _, _ in axCalls += 1; return nil },
                structuralOverflowFrames: { _, _ in axCalls += 1; return [] },
                screens: { [(1, 120)] }
            )
            let spacer = OverflowSpacer(
                isTrusted: { trusted.value },
                configuredWidth: { 0 },
                probeSleep: { _ in try await sleepGate.wait() },
                axSource: fakeSource,
                logSink: { logs.append($0) }
            )
            defer { spacer.stop() }

            spacer.scheduleProbe(context: "width=120pt")
            for _ in 0 ..< 10 where !sleepGate.isWaiting { await Task.yield() }
            #expect(sleepGate.isWaiting)

            // Flip trust before the probe resumes (without calling handleAccessibilityRevoked).
            trusted.value = false
            sleepGate.resume()
            for _ in 0 ..< 20 { await Task.yield() }

            #expect(axCalls == 0, "resumed probe must recheck live trust and perform zero AX calls")
            #expect(logs.isEmpty, "untrusted resumed probe must emit zero probe logs")
        }

        @Test("apply() uses injected width without touching real defaults and handleAccessibilityRevoked cancels pending probe (RC8, Opus S3)")
        func applyAndRevokeEnforceTrust() async {
            let trusted = FixtureState(false)
            let sleepGate = ProbeSleepGate()
            defer { sleepGate.resume() }
            var axCalls = 0

            let fakeSource = OverflowSpacerAXSource(
                menuBarRoots: { _, _ in axCalls += 1; return [] },
                structuralAttributes: { _, _, _ in axCalls += 1; return nil },
                hitTest: { _, _ in axCalls += 1; return nil },
                structuralFrame: { _, _ in axCalls += 1; return nil },
                structuralRole: { _, _ in axCalls += 1; return nil },
                structuralOverflowFrames: { _, _ in axCalls += 1; return [] },
                screens: { [(1, 120)] }
            )
            // Inject width directly so tests NEVER write UserDefaults.standard (Opus S3).
            let spacer = OverflowSpacer(
                isTrusted: { trusted.value },
                configuredWidth: { 120 },
                probeSleep: { _ in try await sleepGate.wait() },
                axSource: fakeSource,
                logSink: { _ in }
            )
            defer { spacer.stop() }

            spacer.apply()
            #expect(spacer.statusItem == nil, "apply() must never create a status item while untrusted")

            trusted.value = true
            spacer.scheduleProbe(context: "cancel-test")
            for _ in 0 ..< 10 where !sleepGate.isWaiting { await Task.yield() }
            spacer.handleAccessibilityRevoked()
            sleepGate.resume()
            for _ in 0 ..< 20 { await Task.yield() }
            #expect(axCalls == 0, "handleAccessibilityRevoked must cancel pending probeTask")
        }

        /// #508: a trusted `apply()` writes the spacer's visibility keys through `Defaults.store`, so a test's scratch store
        /// takes them and the test host's own defaults never collect them. The item is on the test run's stand-in bar
        /// (`OwnStatusBar`), never on screen, so the test runs only with the flag; the probe's sleep throws.
        @Test(
            "A trusted apply() writes its visibility keys to the injected store, not the host's standard defaults",
            .enabled(if: DrawingAvailability.isPreviewRun, "without the flag this would put an item on the real bar")
        )
        func trustedApplyWritesVisibilityKeysToTheInjectedStore() throws {
            let keys = ["NSStatusItem Visible", "NSStatusItem VisibleCC"].map { "\($0) Thaw.ControlItem.OverflowSpacer" }
            let host = UserDefaults.standard
            let before = keys.map { host.object(forKey: $0) as? NSObject }
            // Runs after the spacer's teardown: puts back any key a regression wrote to the host's own defaults.
            defer {
                for (key, value) in zip(keys, before) where (host.object(forKey: key) as? NSObject) != value {
                    if let value { host.set(value, forKey: key) } else { host.removeObject(forKey: key) }
                }
            }
            let spacer = OverflowSpacer(
                isTrusted: { true },
                configuredWidth: { 120 },
                probeSleep: { _ in throw CancellationError() },
                axSource: OverflowSpacerAXSource(
                    menuBarRoots: { _, _ in nil },
                    structuralAttributes: { _, _, _ in nil },
                    hitTest: { _, _ in nil },
                    structuralFrame: { _, _ in nil },
                    structuralRole: { _, _ in nil },
                    structuralOverflowFrames: { _, _ in nil },
                    screens: { [] }
                ),
                logSink: { _ in }
            )
            defer { spacer.stop() }
            try #require(Defaults.store !== UserDefaults.standard, "the scratch store is installed")

            spacer.apply()

            try #require(spacer.statusItem != nil, "the spacer's item was made")
            for (key, value) in zip(keys, before) {
                #expect(Defaults.store.bool(forKey: key), "\(key) is in the injected store")
                #expect((host.object(forKey: key) as? NSObject) == value, "\(key) in the host's own defaults is unchanged")
            }
        }

        @Test("Structural-only reader requests zero AX text, checks trust per call, and redacts custom roles (Sol 7)")
        func structuralReaderChecksTrustPerCallAndRedactsRoles() async {
            let probeState = StructuralProbeRecorder()
            let spacer = OverflowSpacer(
                isTrusted: { probeState.trusted },
                configuredWidth: { 0 },
                probeSleep: { _ in },
                axSource: probeState.makeSource(),
                logSink: { probeState.logs.append($0) }
            )
            defer { spacer.stop() }

            spacer.scheduleProbe(context: "structural")
            for _ in 0 ..< 30 where probeState.requestedSteps.isEmpty { await Task.yield() }
            for _ in 0 ..< 20 { await Task.yield() }

            #expect(probeState.requestedSteps.contains("structural:rootNode"))
            #expect(probeState.requestedSteps.contains("structural:secretChild"))
            #expect(probeState.requestedSteps.contains("hitTest:0"))
            #expect(probeState.requestedSteps.contains("frame"))
            #expect(!probeState.requestedSteps.contains("role"), "revoking trust after frame read must block the very next AX role call")
            #expect(!probeState.requestedSteps.contains("overflow"), "revoking trust during scanStrip must block overflow AX calls")

            #expect(Set(AXHelpers.structuralAttributeNames) == Set([kAXRoleAttribute, "AXFrame"]))
            #expect(!AXHelpers.structuralAttributeNames.contains(kAXTitleAttribute))
            #expect(!AXHelpers.structuralAttributeNames.contains(kAXDescriptionAttribute))
            #expect(!AXHelpers.structuralAttributeNames.contains(kAXIdentifierAttribute))
            #expect(!AXHelpers.structuralAttributeNames.contains(kAXHelpAttribute))
            #expect(!AXHelpers.structuralAttributeNames.contains(kAXValueAttribute))

            let combined = probeState.logs.joined(separator: "\n")
            #expect(combined.contains("role=AXMenuBar"))
            #expect(combined.contains("role=other"), "non-allowlisted role from structural reader must redact to other")
            #expect(!combined.contains("AXSecretPrivateWidget"))
            #expect(!combined.contains("AXPrivateVendorItem"))
            #expect(!combined.contains("owner=") && !combined.contains("id=") && !combined.contains("title=") && !combined.contains("desc="))
        }

        @Test("The structural reader asks only for role and frame, then rechecks before reading children")
        func structuralReaderRechecksTrustBeforeChildren() {
            var authorized = true
            var requestedAttributes = [String]()
            var childrenReads = 0
            let reading = AXHelpers.structuralAttributes(
                includingChildren: true,
                isAuthorized: { authorized },
                readValues: { attributes in
                    requestedAttributes = attributes
                    authorized = false
                    return [kAXRoleAttribute: "AXMenuBar"]
                },
                readChildren: {
                    childrenReads += 1
                    return []
                }
            )

            #expect(Set(requestedAttributes) == Set([kAXRoleAttribute, "AXFrame"]))
            #expect(childrenReads == 0)
            #expect(reading == nil)
        }

        @Test("Role allowlist redacts custom roles and formatters omit owner, title, description, and AXIdentifier")
        func roleAllowlistAndFormatterRedaction() {
            for allowed in OverflowSpacer.allowedAXRoles {
                #expect(OverflowSpacer.sanitizedRole(allowed) == allowed)
            }
            #expect(OverflowSpacer.sanitizedRole("AXSecretCustomRole") == "other")
            #expect(OverflowSpacer.sanitizedRole(nil) == "?")

            let dumpLine = OverflowSpacer.formatDumpLine(
                context: "test",
                depth: 1,
                label: "·",
                role: "AXSecretPrivateWidget",
                frame: CGRect(x: 10, y: 0, width: 24, height: 24)
            )
            #expect(dumpLine.contains("role=other"))
            #expect(!dumpLine.contains("AXSecretPrivateWidget"))
            #expect(!dumpLine.contains("owner="))
            #expect(!dumpLine.contains("id="))
            #expect(!dumpLine.contains("title="))
            #expect(!dumpLine.contains("desc="))

            let scanLine = OverflowSpacer.formatScanLine(
                context: "test",
                x: 120,
                role: "AXMenuBarItem",
                frame: CGRect(x: 110, y: 0, width: 24, height: 24)
            )
            #expect(scanLine.contains("role=AXMenuBarItem"))
            #expect(!scanLine.contains("owner="))
            #expect(!scanLine.contains("id="))

            let redactedScan = OverflowSpacer.formatScanLine(
                context: "test",
                x: 120,
                role: "AXPrivateVendorItem",
                frame: CGRect(x: 110, y: 0, width: 24, height: 24)
            )
            #expect(redactedScan.contains("role=other"))
            #expect(!redactedScan.contains("AXPrivateVendorItem"))
        }
    #endif
}

@MainActor
private final class ProbeSleepGate {
    private var continuation: CheckedContinuation<Void, any Error>?
    private var isResumed = false
    var isWaiting: Bool { continuation != nil }

    func wait() async throws {
        guard !isResumed else { return }
        try await withCheckedThrowingContinuation { continuation = $0 }
    }

    func resume() {
        isResumed = true
        let cont = continuation
        continuation = nil
        cont?.resume()
    }
}

#if DEBUG
    @MainActor
    private final class StructuralProbeRecorder {
        var trusted = true
        var requestedSteps: [String] = []
        var logs: [String] = []

        func makeSource() -> OverflowSpacerAXSource {
            OverflowSpacerAXSource(
                menuBarRoots: { [weak self] bundleID, isAuthorized in
                    guard let self, isAuthorized() else { return nil }
                    requestedSteps.append("roots:\(bundleID)")
                    return [("extras", "rootNode")]
                },
                structuralAttributes: { [weak self] node, _, isAuthorized in
                    guard let self, isAuthorized() else { return nil }
                    let name = (node as? String) ?? "?"
                    requestedSteps.append("structural:\(name)")
                    if name == "rootNode" {
                        return OverflowSpacerStructuralReading(
                            role: "AXMenuBar",
                            frame: CGRect(x: 0, y: 0, width: 1512, height: 24),
                            children: ["secretChild"]
                        )
                    }
                    return OverflowSpacerStructuralReading(
                        role: "AXSecretPrivateWidget",
                        frame: CGRect(x: 1200, y: 0, width: 24, height: 24),
                        children: []
                    )
                },
                hitTest: { [weak self] point, isAuthorized in
                    guard let self, isAuthorized() else { return nil }
                    requestedSteps.append("hitTest:\(Int(point.x))")
                    return "hitNode"
                },
                structuralFrame: { [weak self] _, isAuthorized in
                    guard let self, isAuthorized() else { return nil }
                    requestedSteps.append("frame")
                    trusted = false
                    return CGRect(x: 100, y: 0, width: 24, height: 24)
                },
                structuralRole: { [weak self] _, isAuthorized in
                    guard let self, isAuthorized() else { return nil }
                    requestedSteps.append("role")
                    return "AXPrivateVendorItem"
                },
                structuralOverflowFrames: { [weak self] _, isAuthorized in
                    guard let self, isAuthorized() else { return nil }
                    requestedSteps.append("overflow")
                    return [CGRect(x: 900, y: 0, width: 16, height: 24)]
                },
                screens: { [(1, 60)] }
            )
        }
    }
#endif
