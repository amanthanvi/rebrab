//
//  OwnedModalTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import Testing
@testable import Thaw

/// A04: a withdrawal, a quit, Escape and the Intent bound stop the approval dialog's own modal session, never another
/// window's that is on top of it. What was asked for while that window was up reaches the dialog once it is current
/// again. End sent through a live settings process link while the dialog waits ends access before the dialog returns
/// (#414, §2.3).
@MainActor
@Suite("Withdrawal closes only the owning modal (A04)", .serialized, .scratchDefaults, .approvalDialogsOffScreen)
struct OwnedModalTests {
    /// Every dialog and panel here runs a real modal session, never on the person's screen (B-W).
    init() throws {
        try #require(SettingsURIApprovalAlert.isKeptOffScreen, "the suite's dialogs must stay off every screen")
    }

    typealias Link = ApprovalsSettingsLink
    private static let unrelatedResponse = NSApplication.ModalResponse(rawValue: 4_242)
    private let display = SettingsURIApprovalAlert.Display(name: "Example", identifier: "com.example.app", teamIdentifier: "TEAM123456")

    /// What happened to the unrelated modal window.
    @MainActor
    fileprivate final class Unrelated {
        var response: NSApplication.ModalResponse?
        var wasStillOnTop = false
        var actedWhileOnTop = false
    }

    /// Runs approval, which shows the dialog. While it is up, an unrelated modal window opens on top of it; act runs
    /// while that window is current; 1.5 s later the test checks it is still current and stops it itself. A watchdog
    /// ends anything still modal after 10 s.
    private func withUnrelatedModal<T>(act: @escaping @MainActor () -> Void, approval: () -> T) -> (T, Unrelated) {
        let unrelated = Unrelated()
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 240, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        let open = Timer(timeInterval: 0.4, repeats: false) { _ in
            MainActor.assumeIsolated {
                let during = Timer(timeInterval: 0.2, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        unrelated.actedWhileOnTop = NSApp.modalWindow === window
                        act()
                    }
                }
                let check = Timer(timeInterval: 1.5, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        unrelated.wasStillOnTop = NSApp.modalWindow === window
                        if unrelated.wasStillOnTop { NSApp.stopModal(withCode: Self.unrelatedResponse) }
                    }
                }
                RunLoop.main.add(during, forMode: .common)
                RunLoop.main.add(check, forMode: .common)
                let keeper = SettingsURIApprovalAlert.keepOffScreen(window)
                unrelated.response = NSApp.runModal(for: window)
                keeper.invalidate()
                window.orderOut(nil)
            }
        }
        let watchdog = Timer(timeInterval: 10, repeats: true) { _ in
            MainActor.assumeIsolated {
                if NSApp.modalWindow != nil {
                    Issue.record("a modal was still up after 10 seconds")
                    NSApp.abortModal()
                }
            }
        }
        RunLoop.main.add(open, forMode: .common)
        RunLoop.main.add(watchdog, forMode: .common)
        defer {
            open.invalidate()
            watchdog.invalidate()
            SettingsURIApprovalAlert.endedByQuit = false
        }
        return (approval(), unrelated)
    }

    @Test("A withdrawal while another window is modal waits for it, then closes the dialog")
    func withdrawalClosesOnlyTheOwningModal() {
        var withdrawn = false
        let (approved, unrelated) = withUnrelatedModal(act: { withdrawn = true }) {
            SettingsURIApprovalAlert.runWithdrawable(display) { withdrawn }
        }
        #expect(unrelated.actedWhileOnTop)
        #expect(unrelated.wasStillOnTop && unrelated.response == Self.unrelatedResponse, "the other window kept its session")
        #expect(!approved)
        #expect(SettingsURIApprovalAlert.owned == nil)
    }

    @Test("A quit while another window is modal leaves that window, and closes the dialog as a quit once it is current")
    func quitWaitsForTheOwner() {
        let (approved, unrelated) = withUnrelatedModal(act: { SettingsURIApprovalAlert.cancelForQuit() }) {
            let approved = SettingsURIApprovalAlert.run(display)
            #expect(SettingsURIApprovalAlert.endedByQuit)
            return approved
        }
        #expect(unrelated.wasStillOnTop && unrelated.response == Self.unrelatedResponse)
        #expect(!approved)
    }

    @Test("The Intent bound passing while another window is modal times the dialog out once it is current")
    func boundWaitsForTheOwner() {
        var now = ContinuousClock.now
        let start = now
        let (outcome, unrelated) = withUnrelatedModal(act: { now = start.advanced(by: .seconds(61)) }) {
            SettingsURIApprovalAlert.runBounded(display, timeout: 60, now: { now }, shouldClose: { false })
        }
        #expect(unrelated.wasStillOnTop && unrelated.response == Self.unrelatedResponse)
        #expect(outcome == .timedOut)
    }

    @Test("Escape passes through to another window that is modal, and is not taken as the dialog's Deny")
    func escapePassesThrough() throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53
        ))
        let owner = NSWindow()
        let other = NSWindow()
        SettingsURIApprovalAlert.owned = .init(owner)
        defer { SettingsURIApprovalAlert.owned = nil }
        #expect(SettingsURIApprovalAlert.escape(event, modalWindow: { other }) === event)
        #expect(SettingsURIApprovalAlert.owned?.pending == nil, "nothing is recorded against the dialog")
    }

    @Test("End sent through a live settings process link while the dialog waits ends access before the dialog returns")
    func detachedEndCommitsDuringTheModal() async throws {
        let stores = PrivacyStores()
        Defaults.set(true, forKey: .settingsURIEnabled)
        let peer = ModalPeer()
        var ended: (@Sendable (Int32) -> Void)?
        let host = SettingsProcessHost(
            app: .init(
                reloadSettings: {}, openInApp: { _ in }, pageChanged: { _ in }, quit: {},
                features: [Link.app(context: stores.context())]
            ),
            isEnabled: { true },
            launch: { _, onEnd in
                ended = onEnd
                peer.connect()
                return .init(
                    processIdentifier: -1, isRunning: { true },
                    fromChild: peer.fromPeer.fileHandleForReading, toChild: peer.toPeer.fileHandleForWriting
                )
            }
        )
        defer {
            peer.close()
            ended?(0)
        }
        #expect(host.show(pane: "General", simpleMode: false))
        #expect(await settingsLinkWait { host.isLinked && peer.end != nil })
        let payload = try #require(SettingsLinkPayload.encode(Link.Edit.endAccess))
        let epoch = stores.grants.epoch
        let seen = EndSeen()
        // Watches for the handler from inside the modal loops.
        let watch = Timer(timeInterval: 0.05, repeats: true) { _ in
            MainActor.assumeIsolated {
                if seen.whileUp == nil, stores.grants.epoch != epoch {
                    seen.whileUp = SettingsURIApprovalAlert.isShowing
                }
            }
        }
        RunLoop.main.add(watch, forMode: .common)
        defer { watch.invalidate() }
        // The dialog runs from a run-loop source, as a URL's does from its Apple Event. A modal session started inside a
        // main-actor job, as the test's own body is, would not drain the link's main-actor delivery until it closed; the
        // intents' dialog avoids that by running from the run loop too (`IntentDeputy.onRunLoop`, tested below).
        let result = ModalResult()
        let display = display
        let start = Timer(timeInterval: 0, repeats: false) { _ in
            MainActor.assumeIsolated {
                result.value = withUnrelatedModal(act: {
                    peer.end?.send(.request(id: UUID(), name: Link.edit, payload: payload))
                }) {
                    SettingsURIApprovalAlert.runWithdrawable(display) { stores.grants.epoch != epoch }
                }
            }
        }
        RunLoop.main.add(start, forMode: .common)
        #expect(await settingsLinkWait(timeout: .seconds(30)) { result.value != nil })
        let (approved, unrelated) = try #require(result.value)
        #expect(seen.whileUp == true, "the epoch moved before the dialog returned")
        #expect(unrelated.wasStillOnTop && unrelated.response == Self.unrelatedResponse)
        #expect(!approved)
        #expect(await settingsLinkWait { peer.replies == 1 })
    }

    /// The windows of this process that the window server lists on a display with alpha above 0: what a person could see.
    /// Only the window number and layer are read.
    private static func visibleHostWindows() -> [String] {
        let own = ProcessInfo.processInfo.processIdentifier
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return [] }
        let displays: [CGRect] = NSScreen.screens.map(\.frame)
        return info.compactMap { window in
            guard (window[kCGWindowOwnerPID as String] as? Int32) == own,
                  let alpha = window[kCGWindowAlpha as String] as? Double, alpha > 0,
                  let boundsDictionary = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDictionary),
                  let main = NSScreen.screens.first, displays.contains(where: { $0.intersects(CGRect(
                      x: bounds.minX, y: main.frame.maxY - bounds.maxY, width: bounds.width, height: bounds.height
                  )) })
            else { return nil }
            return "window \(window[kCGWindowNumber as String] as? Int ?? -1) (layer \(window[kCGWindowLayer as String] as? Int ?? 0), alpha \(alpha))"
        }
    }

    @Test("The dialog and the panel over it are invisible, out of reach and off every screen, and the host stays behind")
    func dialogsStayOffEveryScreen() {
        var withdrawn = false
        var dialog: (onScreen: Bool, alpha: CGFloat, ignoresMouse: Bool)?
        var panel: (onScreen: Bool, alpha: CGFloat, ignoresMouse: Bool)?
        var frontmostWhileUp: pid_t?
        var seenOnScreen: [String]?
        let (approved, unrelated) = withUnrelatedModal(act: {
            if let window = SettingsURIApprovalAlert.owned?.window {
                dialog = (SettingsURIApprovalAlert.isOnAnyScreen(window.frame), window.alphaValue, window.ignoresMouseEvents)
            }
            if let window = NSApp.modalWindow {
                panel = (SettingsURIApprovalAlert.isOnAnyScreen(window.frame), window.alphaValue, window.ignoresMouseEvents)
            }
            frontmostWhileUp = FocusCheck.frontmostPID()
            seenOnScreen = Self.visibleHostWindows()
            withdrawn = true
        }) {
            SettingsURIApprovalAlert.runWithdrawable(display) { withdrawn }
        }
        #expect(unrelated.actedWhileOnTop && !approved)
        #expect(dialog != nil && panel != nil, "both windows were seen while up")
        #expect(seenOnScreen == [], "the window server lists no window of the host a person could see while the dialog is up: \(seenOnScreen ?? [])")
        #expect(dialog?.alpha == 0, "the dialog is fully transparent")
        #expect(dialog?.ignoresMouse == true, "the dialog takes no clicks")
        #expect(dialog?.onScreen == false, "the dialog is off every screen")
        #expect(panel?.alpha == 0, "the panel is fully transparent")
        #expect(panel?.ignoresMouse == true, "the panel takes no clicks")
        #expect(panel?.onScreen == false, "the panel is off every screen")
        // Strict: the host is never frontmost while the dialog is up (FocusCheck; the tripwire and the per-test check keep
        // earlier tests from bringing it forward).
        FocusCheck.apply(
            frontmostBefore: nil, frontmostAfter: frontmostWhileUp, strict: true,
            record: { Issue.record(Comment(rawValue: $0)) }, yieldKeys: { NSApp.deactivate() }
        )
    }

    // MARK: - The intents' dialog (Shortcuts), started from a main-actor job as an intent's perform is

    /// A host linked to a stand-in settings process over real pipes, with the Privacy feature on stores.
    private func linkedHost(_ stores: PrivacyStores) async throws -> (SettingsProcessHost, ModalPeer, @MainActor () -> Void) {
        let peer = ModalPeer()
        let ended = EndedBox()
        let host = SettingsProcessHost(
            app: .init(
                reloadSettings: {}, openInApp: { _ in }, pageChanged: { _ in }, quit: {},
                features: [Link.app(context: stores.context())]
            ),
            isEnabled: { true },
            launch: { _, onEnd in
                ended.onEnd = onEnd
                peer.connect()
                return .init(
                    processIdentifier: -1, isRunning: { true },
                    fromChild: peer.fromPeer.fileHandleForReading, toChild: peer.toPeer.fileHandleForWriting
                )
            }
        )
        #expect(host.show(pane: "General", simpleMode: false))
        #expect(await settingsLinkWait { host.isLinked && peer.end != nil })
        return (host, peer, {
            peer.close()
            ended.onEnd?(0)
        })
    }

    /// Runs action once after seconds on the main run loop, in every mode, so it runs inside a modal session too.
    @discardableResult
    private func after(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: seconds, repeats: false) { _ in
            MainActor.assumeIsolated { action() }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    @Test("Off or End sent through a live link while the Shortcuts dialog is up withdraws it before a later Allow counts",
          arguments: [Link.Edit.endAccess, .setSwitch(on: false)])
    func intentDialogIsWithdrawnThroughTheLink(_ edit: Link.Edit) async throws {
        let session = try #require(SettingsURIApprovalGate.ownAuditSession)
        let stores = PrivacyStores(session: session)
        Defaults.set(true, forKey: .settingsURIEnabled)
        let (host, peer, close) = try await linkedHost(stores)
        defer { close() }
        _ = host
        let payload = try #require(SettingsLinkPayload.encode(edit))
        let epoch = stores.grants.epoch
        let seen = EndSeen()
        let watch = Timer(timeInterval: 0.05, repeats: true) { _ in
            MainActor.assumeIsolated {
                if seen.whileUp == nil, stores.grants.epoch != epoch { seen.whileUp = SettingsURIApprovalAlert.isShowing }
            }
        }
        RunLoop.main.add(watch, forMode: .common)
        // The edit arrives over the pipe at 0.4 s; at 1.5 s the person clicks Allow if the dialog is still up.
        let send = after(0.4) { peer.end?.send(.request(id: UUID(), name: Link.edit, payload: payload)) }
        let allow = after(1.5) {
            if SettingsURIApprovalAlert.isShowing { NSApp.stopModal(withCode: SettingsURIApprovalAlert.allowResponse) }
        }
        defer { [watch, send, allow].forEach { $0.invalidate() } }
        let start = ContinuousClock.now
        // As perform does: the intent's main-actor job hands its admission, and with it the dialog, to the run loop.
        let admission = try await IntentDeputy.onRunLoop {
            IntentDeputy.admit(.read, grants: stores.grants, session: .open, isZenModeActive: { false }) {
                IntentDeputy.ask(gate: stores.gate, grants: stores.grants, session: .open, isZenModeActive: { false }, timeout: 8)
            }
        }
        #expect(seen.whileUp == true, "the edit committed while the dialog was up")
        if case .run = admission { Issue.record("the Allow after the edit was used") }
        #expect(!stores.grants.allowsIntents(.read))
        #expect(start.duration(to: .now) < .seconds(8), "withdrawn, not timed out")
        #expect(stores.gate.cooldownCount == 0, "a withdrawn dialog records no Deny")
        #expect(await settingsLinkWait { peer.replies == 1 })
    }

    @Test("While the Shortcuts dialog is up, another intent run and URL requests meet the one-dialog rule: no second dialog")
    func intentDialogKeepsOneDialogAtATime() async throws {
        let session = try #require(SettingsURIApprovalGate.ownAuditSession)
        let stores = PrivacyStores(session: session)
        Defaults.set(true, forKey: .settingsURIEnabled)
        let sender = SettingsURIApprovalGateTests.sender("com.example.reentrant.\(UUID().uuidString)", session: session)
        let second = ReentrantRuns()
        // Main-actor work started while the dialog is up: it runs only because the dialog runs from the run loop.
        let arrive = after(0.4) {
            Task { @MainActor in
                second.ranWhileUp = SettingsURIApprovalAlert.isShowing
                second.gateAnswer = stores.gate.evaluate(sender: sender)
                second.intent = try? await IntentDeputy.onRunLoop {
                    IntentDeputy.admit(.read, grants: stores.grants, session: .open, isZenModeActive: { false }) {
                        IntentDeputy.ask(gate: stores.gate, grants: stores.grants, session: .open, isZenModeActive: { false }) { _, _, _ in
                            second.dialogs += 1
                            return .allow
                        }
                    }
                }
                var dispatched = 0
                for request in [PrivacyRequests.listItems, PrivacyRequests.authorize] {
                    let admission = PrivacyRequests.admitAndDispatch(
                        request, sender, stores: stores,
                        consent: stores.consentContext { _, _ in
                            second.dialogs += 1
                            return true
                        },
                        dispatched: &dispatched
                    )
                    second.urlRuns += admission.runs ? 1 : 0
                }
                second.urlRuns += dispatched
                second.done = true
            }
        }
        let deny = after(2.5) {
            if SettingsURIApprovalAlert.isShowing { NSApp.stopModal(withCode: SettingsURIApprovalAlert.denyResponse) }
        }
        defer { [arrive, deny].forEach { $0.invalidate() } }
        let admission = try await IntentDeputy.onRunLoop {
            IntentDeputy.admit(.read, grants: stores.grants, session: .open, isZenModeActive: { false }) {
                IntentDeputy.ask(gate: stores.gate, grants: stores.grants, session: .open, isZenModeActive: { false }, timeout: 8)
            }
        }
        #expect(await settingsLinkWait(timeout: .seconds(10)) { second.done })
        #expect(second.ranWhileUp == true, "the second requests arrived while the first dialog was up")
        #expect(second.gateAnswer == .refuse(.dialogUp))
        #expect(second.dialogs == 0, "no second dialog")
        if case .run = second.intent { Issue.record("the second intent ran without a yes") }
        #expect(second.urlRuns == 0)
        if case .run = admission { Issue.record("the first dialog was denied") }
        #expect(!stores.grants.allowsIntents(.read))
    }

    @Test("List Menu Bar Items' perform hands its admission and dialog to the run loop")
    func performRunsFromTheRunLoop() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Thaw/App/Intents/ListMenuBarItemsIntent.swift"), encoding: .utf8)
        let lines = source.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let results = lines.filter { $0.contains(".result(value:") }
        #expect(results == ["return try .result(value: await Self.listFromRunLoop { try Self.listing(only: section) })"])
        #expect(lines.contains("let listing = try await IntentDeputy.onRunLoop(read)"), "the read runs from the run loop")
    }

    @Test("A URL dialog has no expiry: it waits past the Shortcuts dialog's minute for an answer")
    func urlDialogWaitsWithoutExpiry() {
        let (approved, ticks) = afterADay { SettingsURIApprovalAlert.runWithdrawable(display, now: $0, shouldClose: $1) }
        #expect(approved && ticks == 4, "still up a day later, and the person's Allow is what closed it")
    }

    @Test("The same day takes the Shortcuts dialog down at the timer's first look, so the test above can see an expiry")
    func shortcutsDialogExpiresWithinTheDay() {
        let (outcome, ticks) = afterADay { SettingsURIApprovalAlert.runBounded(display, now: $0, shouldClose: $1) }
        #expect(outcome == .timedOut && ticks == 1)
    }

    /// The same in real time, for an expiry that doesn't go by the dialog's own clock. CI runs it.
    @Test("A URL dialog is still up after 62 real seconds", .enabled(if: ProcessInfo.processInfo.environment["REBRAB_REAL_TIME_TESTS"] == "1"))
    func urlDialogWaitsInRealTime() {
        var answered = false
        let allow = after(62) {
            answered = SettingsURIApprovalAlert.isShowing
            if answered { NSApp.stopModal(withCode: SettingsURIApprovalAlert.allowResponse) }
        }
        defer { allow.invalidate() }
        let approved = SettingsURIApprovalAlert.runWithdrawable(display) { false }
        #expect(answered && approved, "still up after 62 s, and the person's Allow is what closed it")
    }

    /// Shows a dialog whose clock jumps a day ahead at its timer's first look, and clicks Allow at the fourth if it is
    /// still up. Returns the dialog's answer and how often its timer looked.
    private func afterADay<Answer>(
        _ show: (_ now: @escaping @MainActor () -> ContinuousClock.Instant, _ shouldClose: @escaping @MainActor () -> Bool) -> Answer
    ) -> (Answer, ticks: Int) {
        var now = ContinuousClock.now
        var ticks = 0
        // Only for a timer that never looks: without it the dialog would stay up for good.
        let giveUp = after(20) { NSApp.stopModal(withCode: SettingsURIApprovalAlert.denyResponse) }
        defer { giveUp.invalidate() }
        let answer = show({ now }) {
            ticks += 1
            if ticks == 1 { now = now.advanced(by: .seconds(86400)) }
            if ticks == 4 { NSApp.stopModal(withCode: SettingsURIApprovalAlert.allowResponse) }
            return false
        }
        return (answer, ticks)
    }
}

/// What the second requests, made while the intents' dialog was up, came to.
@MainActor
private final class ReentrantRuns {
    var ranWhileUp: Bool?
    var gateAnswer: SettingsURIApprovalGate.Decision?
    var intent: SettingsURIHandler.Admission?
    var dialogs = 0
    var urlRuns = 0
    var done = false
}

/// The host's end handler, kept for the test's cleanup.
@MainActor
private final class EndedBox {
    var onEnd: (@Sendable (Int32) -> Void)?
}

/// What the dialog run from the run loop answered, and what happened to the window over it.
@MainActor
private final class ModalResult {
    var value: (Bool, OwnedModalTests.Unrelated)?
}

/// Whether the dialog was still up when End's clear was first seen.
@MainActor
private final class EndSeen {
    var whileUp: Bool?
}

/// A stand-in settings process's end of the pipes, counting the replies it reads.
@MainActor
private final class ModalPeer {
    let toPeer = Pipe()
    let fromPeer = Pipe()
    private(set) var end: SettingsLinkEndpoint?
    private(set) var replies = 0

    func connect() {
        end = SettingsLinkEndpoint(input: toPeer.fileHandleForReading, output: fromPeer.fileHandleForWriting) { [weak self] message in
            if case .reply = message { self?.replies += 1 }
        }
    }

    func close() {
        end?.close()
    }
}
