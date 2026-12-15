//
//  SettingsURIDispatchInventoryTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// Inspect source to enforce the whitelist boundary without a live AppDelegate, sender Apple Event or modal alert.
/// Missing declarations must fail so renames cannot silently disable enforcement; gate behaviour lives in SettingsURIWhitelistTests.
@Suite("Settings URI dispatch inventory")
struct SettingsURIDispatchInventoryTests {
    private static var repositoryRoot: URL {
        // ThawTests/System/<this file> -> repository root
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static func sourceLines(_ relativePath: String) throws -> [String] {
        let url = repositoryRoot.appendingPathComponent(relativePath)
        try #require(
            FileManager.default.fileExists(atPath: url.path),
            "\(relativePath) has moved; update this test to follow it"
        )
        let lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
        try #require(!lines.isEmpty, "\(relativePath) is empty")
        return lines
    }

    /// The body of functionName, by brace count from its declaration.
    private static func body(of functionName: String, in lines: [String]) throws -> ArraySlice<String> {
        let start = try #require(
            lines.firstIndex { $0.contains("func \(functionName)(") },
            "\(functionName) no longer exists; the boundary it guarded needs a new test"
        )
        var depth = 0
        var sawOpeningBrace = false
        for index in start ..< lines.count {
            for character in lines[index] {
                if character == "{" {
                    depth += 1
                    sawOpeningBrace = true
                } else if character == "}" {
                    depth -= 1
                }
            }
            if sawOpeningBrace, depth == 0 {
                return lines[start ... index]
            }
        }
        Issue.record("Could not find the end of \(functionName)")
        return []
    }

    /// Indices of every line that sits inside a #if DEBUG region.
    private static func debugGatedLineNumbers(in lines: [String]) -> Set<Int> {
        var gated: Set<Int> = []
        var stack: [Bool] = []
        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#if ") {
                stack.append(trimmed == "#if DEBUG")
                continue
            }
            if trimmed.hasPrefix("#elseif") || trimmed == "#else" {
                // The other arm of a DEBUG condition is a release arm.
                if !stack.isEmpty {
                    stack[stack.count - 1] = false
                }
                continue
            }
            if trimmed == "#endif" {
                if !stack.isEmpty {
                    stack.removeLast()
                }
                continue
            }
            if stack.contains(true) {
                gated.insert(index)
            }
        }
        return gated
    }

    @Test("The manual sender override stays out of release builds", arguments: ["Thaw/App/AppDelegate.swift", "Thaw/App/TestingLaunchOptions.swift"])
    func manualBundleOverrideIsDebugOnly(file: String) throws {
        // Terminal testing can override sender identity through manualSenderBundleIdentifier; this bypass must stay debug-only.
        let lines = try Self.sourceLines(file)
        let gated = Self.debugGatedLineNumbers(in: lines)

        let mentions = lines.indices.filter { lines[$0].contains("manualSenderBundleIdentifier") }
        try #require(
            !mentions.isEmpty,
            "manualSenderBundleIdentifier is gone from \(file); if the override was removed, delete this test with it"
        )

        for index in mentions {
            #expect(
                gated.contains(index),
                "\(file):\(index + 1) uses manualSenderBundleIdentifier outside #if DEBUG: \(lines[index].trimmingCharacters(in: .whitespaces))"
            )
        }
    }

    @Test("Every settings action is dispatched with the authorized sender")
    func everySettingsActionCarriesTheApprovedSender() throws {
        let lines = try Self.sourceLines("Thaw/App/AppDelegate.swift")
        let gate = try Self.body(of: "handleSettingsURL", in: lines)
        let dispatch = try Self.body(of: "dispatchAuthorizedRoute", in: lines)

        // The gate has to be consulted before the routes are dispatched, not after. Since #414 the app hands both to
        // admitAndDispatch, which checks an ordinary Allow's attempt once more between them.
        let handoffIndex = try #require(
            gate.firstIndex { $0.contains("SettingsURIHandler.admitAndDispatch(") },
            "handleSettingsURL no longer hands admission and dispatch to admitAndDispatch"
        )
        let gateIndex = try #require(
            gate.firstIndex { $0.contains("SettingsURIHandler.admit(forDispatch:") },
            "handleSettingsURL no longer asks admit, which consults the whitelist"
        )
        let dispatchIndex = try #require(
            gate.firstIndex { $0.contains("dispatchAuthorizedRoute(request.route, sender: identity, deputy: deputy, url: url)") },
            "handleSettingsURL no longer dispatches with the identified sender and deputy admission"
        )
        #expect(handoffIndex < gateIndex && gateIndex < dispatchIndex, "The whitelist check must run before the action is dispatched")
        #expect(gateIndex == handoffIndex + 1, "admit is the handoff's admit closure")
        #expect(
            gate.contains { $0.trimmingCharacters(in: .whitespaces) == "let isZen = { self.appState.menuBarManager.isZenModeActive }" },
            "Zen Mode is read live from the menu bar manager"
        )
        #expect(gate[gateIndex].contains("isZenModeActive: isZen"), "admit is told whether Zen Mode is on (#245)")
        #expect(gate[handoffIndex].contains("isZenModeActive: isZen"), "the handoff is told whether Zen Mode is on (#414)")
        #expect(
            gate[dispatchIndex - 1].trimmingCharacters(in: .whitespaces) == "} dispatch: { deputy in",
            "Nothing but the handoff's dispatch closure may lead to the dispatch"
        )

        // And the handoff dispatches only what admit's `.run` let through, once.
        let consentLines = try Self.sourceLines("Thaw/System/SettingsURIHandler+Consent.swift")
        let handoffStart = try #require(consentLines.firstIndex { $0.contains("static func admitAndDispatch(") })
        let handoffEnd = try #require(consentLines[handoffStart...].firstIndex { $0 == "    }" })
        let handoff = consentLines[handoffStart ... handoffEnd].map { $0.trimmingCharacters(in: .whitespaces) }
        let runIndex = try #require(
            handoff.firstIndex(of: "guard case let .run(deputy) = admission else { return admission }"),
            "admitAndDispatch no longer stops at anything but admit's `.run`"
        )
        let handoffDispatch = try #require(handoff.firstIndex(of: "dispatch(deputy)"), "admitAndDispatch no longer dispatches")
        let admitIndex = try #require(
            handoff.firstIndex(of: "let admission = admit(consent)"),
            "admitAndDispatch no longer guards on what admit returned"
        )
        #expect(admitIndex < runIndex, "The `.run` guard is on admit's own result")
        #expect(runIndex < handoffDispatch, "The dispatch must sit under admit's `.run`")
        #expect(handoff.filter { $0.contains("dispatch(") }.count == 1, "admitAndDispatch dispatches in one place")

        // The gate is the only way into the dispatch.
        let dispatchCalls = lines.filter { $0.contains("dispatchAuthorizedRoute(") && !$0.contains("func dispatchAuthorizedRoute(") }
        #expect(dispatchCalls.count == 1, "Expected one dispatchAuthorizedRoute call, found \(dispatchCalls.count)")

        // Each mutating action must be handed the identity the gate approved, or its bundle id.
        // A call passing anything else is a route around the check.
        let actions = [
            "handleSetRequest", "handleToggleRequest", "handleHoldRoute",
            "handleLauncherRequest", "handleProxyPressRequest", "handleDumpItemsRequest", "dispatchAppRoute",
        ]
        for action in actions {
            let calls = dispatch.filter { $0.contains("\(action)(") && !$0.contains("func \(action)(") }
            #expect(calls.count == 1, "Expected exactly one \(action) call in dispatchAuthorizedRoute, found \(calls.count)")
            for call in calls {
                #expect(
                    call.contains("sender: identity"),
                    "\(action) is dispatched with an unverified sender: \(call.trimmingCharacters(in: .whitespaces))"
                )
            }
        }
    }

    @Test("The only request served without approval is the version read, and it never drops the sender")
    func theOnlyUnauthenticatedRouteIsVersion() throws {
        let lines = try Self.sourceLines("Thaw/App/AppDelegate.swift")
        let gate = try Self.body(of: "handleSettingsURL", in: lines)
        let dispatch = try Self.body(of: "dispatchAuthorizedRoute", in: lines)

        // No route in handleSettingsURL or dispatchAuthorizedRoute may discard the sender with sender: nil.
        #expect(!dispatch.contains { $0.contains("sender: nil") }, "An approved route is dispatched without its sender")
        #expect(!gate.contains { $0.contains("sender: nil") }, "handleSettingsURL must preserve the event-identified sender")

        let admitIndex = try #require(
            gate.indices.first { gate[$0].contains("SettingsURIHandler.admit(") },
            "handleSettingsURL no longer consults admit"
        )
        let effectiveIndex = try #require(
            gate.indices.first { gate[$0].contains("determineEffectiveSender(") },
            "handleSettingsURL no longer resolves effective sender"
        )
        let versionIndex = try #require(
            gate.indices.first { gate[$0].contains("handleVersionRead(") },
            "handleSettingsURL no longer routes version reads through handleVersionRead"
        )
        #expect(versionIndex < effectiveIndex, "Version read must bypass determineEffectiveSender (excluding Debug manual sender)")
        #expect(versionIndex < admitIndex, "Version read is the sole pre-admit route")
        #expect(gate[versionIndex].contains("sender: sender"), "Version read must receive raw event sender")
        let preceding = gate[max(gate.startIndex, versionIndex - 2) ..< versionIndex]
        #expect(
            preceding.contains { $0.contains("request.isVersionRead") },
            "The pre-admit branch is no longer restricted to request.isVersionRead"
        )
    }

    @Test("Every launcher operation is routed through the whitelist gate")
    func launcherOperationsAreGated() throws {
        let lines = try Self.sourceLines("Thaw/App/AppDelegate.swift")
        let router = try Self.body(of: "handleURL", in: lines)
        let dispatch = try Self.body(of: "dispatchAuthorizedRoute", in: lines)
        let handler = try Self.body(of: "handleLauncherRequest", in: lines)

        // A route that does not require authorization falls through to the ungated switch;
        // one missing from the dispatch passes the gate and then does nothing.
        #expect(router.contains { $0.contains("if request.requiresAuthorization {") })
        for operation in LauncherURIOperation.allCases {
            let request = try SettingsURIParser.parse(#require(URL(string: "rebrab://\(operation.rawValue)")))
            #expect(request.requiresAuthorization, "\(operation.rawValue) is not routed to handleSettingsURL")
            guard case let .launcher(parsed, _) = request.route else {
                Issue.record("\(operation.rawValue) is not parsed as a launcher operation")
                continue
            }
            #expect(parsed == operation)
        }
        #expect(dispatch.contains { $0.contains("case let .launcher(") }, "Launcher operations are not dispatched after the whitelist check")

        // handleLauncherRequest is the only caller, so nothing else can reach the operations.
        let callers = lines.filter { $0.contains("SettingsURIHandler.handleLauncherRequest(") }
        #expect(callers.count == 1, "Expected one handleLauncherRequest call, found \(callers.count)")
        #expect(handler.contains { $0.contains("SettingsURIHandler.handleLauncherRequest(") })
    }

    @Test("Every gated route is dispatched after the whitelist check and never in the ungated switch")
    func everyGatedRouteIsDispatchedBehindTheGate() throws {
        let lines = try Self.sourceLines("Thaw/App/AppDelegate.swift")
        let router = try Self.body(of: "handleURL", in: lines)
        let dispatch = try Self.body(of: "dispatchAuthorizedRoute", in: lines)

        // The item and section holds and the Spaces requests share one case, which hands the whole route to handleHoldRoute;
        // the Thaw Bar toggle and the prefilled search share another, which hands it to dispatchAppRoute.
        let gatedCases = [
            ".set(", ".toggle(", ".get(", ".revealItem,", ".releaseItem,", ".revealSection,", ".releaseSection,", ".watchSpaces,", ".unwatchSpaces,", ".watchNowPlaying,", ".unwatchNowPlaying:",
            ".launcher(", ".proxyPress(", ".toggleThawBar,", ".searchPrefilled:", ".dumpItems(",
        ]
        for gatedCase in gatedCases {
            #expect(
                dispatch.contains { $0.contains("case") && $0.contains(gatedCase) },
                "\(gatedCase) passes the gate and then does nothing"
            )
            #expect(
                !router.contains { $0.contains("case") && $0.contains(gatedCase) },
                "\(gatedCase) also has an ungated branch in handleURL"
            )
        }
    }

    @Test("The Now Playing watch store is reached only from the hold handler, and the hold handler only from the dispatch")
    func nowPlayingStoreHasOneWay() throws {
        let root = Self.repositoryRoot.appendingPathComponent("Thaw")
        let files = try FileManager.default.subpathsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".swift") }
        var callers: [String: [String]] = [:]
        for file in files {
            let text = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            for call in ["NowPlayingReporter.shared.watch(", "NowPlayingReporter.shared.unwatch(", "handleHoldRoute(", "NowPlayingReporter.shared.processExited(", "NowPlayingReporter.shared.moduleQuit("] {
                let count = text.components(separatedBy: call).count - 1
                if count > 0 { callers[call, default: []].append("\(file)×\(count)") }
            }
        }
        #expect(callers["NowPlayingReporter.shared.watch("] == ["App/AppDelegate+ModuleHolds.swift×1"], "\(callers)")
        #expect(callers["NowPlayingReporter.shared.unwatch("] == ["App/AppDelegate+ModuleHolds.swift×1"], "\(callers)")
        // The definition and its one call, in the dispatch.
        #expect(Set(callers["handleHoldRoute("] ?? []) == ["App/AppDelegate+ModuleHolds.swift×1", "App/AppDelegate.swift×1"], "\(callers)")
        #expect(callers["NowPlayingReporter.shared.processExited("] == nil && callers["NowPlayingReporter.shared.moduleQuit("] == nil, "Removals go through releaseHolds")
    }

    @Test("Every hold route sent to handleHoldRoute is handled there")
    func everyHoldRouteIsHandled() throws {
        let lines = try Self.sourceLines("Thaw/App/AppDelegate+ModuleHolds.swift")
        let handler = try Self.body(of: "handleHoldRoute", in: lines)
        for route in [".revealItem(", ".releaseItem(", ".revealSection(", ".releaseSection", ".watchSpaces", ".unwatchSpaces", ".watchNowPlaying", ".unwatchNowPlaying"] {
            #expect(handler.contains { $0.contains("case") && $0.contains(route) }, "\(route) reaches handleHoldRoute and then does nothing")
        }
    }

    @Test("Callback URLs still refuse the schemes that can run code or read files")
    func callbackSchemeBlocklistIsIntact() throws {
        // Callback responses open URLs as Thaw; scheme restrictions prevent arbitrary file or code handlers.
        let lines = try Self.sourceLines("Thaw/System/SettingsURIHandler.swift")
        let declaration = try #require(
            lines.first { $0.contains("blockedCallbackSchemes") && $0.contains("=") },
            "blockedCallbackSchemes is gone; callback URLs are no longer filtered"
        )

        for scheme in ["file", "javascript", "data", "about", "blob", "rebrab", "rebrab-test"] {
            #expect(declaration.contains("\"\(scheme)\""), "\(scheme): was dropped from the callback blocklist")
        }

        #expect(
            lines.contains { $0.contains("hasPrefix(\"x-apple-\")") },
            "The x-apple- prefix guard is gone; a callback could target a system handler"
        )
        #expect(
            lines.contains { $0.contains("func isBlockedCallbackScheme(") },
            "The shared callback scheme blocker helper is missing"
        )
    }
}
