//
//  SettingsLinkTeardownTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation
import Testing
@testable import Thaw

/// What ends when the settings process's link ends, by the app's end closing or by a write that fails: each waiting request
/// once, each page's hold once, then the process, in that order and once (#428).
@Suite("Settings link teardown", .serialized, .scratchDefaults)
@MainActor
struct SettingsLinkTeardownTests {
    /// The settings process's end of a link, joined to pipes this test holds the far ends of.
    @MainActor
    private final class Rig {
        var events = [String]()
        /// Whether the endpoint was still open when the requests were told the link is lost.
        var wasOpenAtDisconnect: Bool?
        let toApp = Pipe()
        let fromApp = Pipe()
        private(set) var session: SettingsProcessSession!
        private(set) var remote: SettingsRemote!

        init(pages: [SettingsChildFeature] = []) {
            remote = SettingsRemote(writeLine: { [unowned self] in session.writeLine($0) })
            session = SettingsProcessSession(
                navigationState: AppNavigationState(),
                side: SettingsProcessSession.ProcessSide(
                    reloadSettings: {},
                    showSettings: {},
                    terminate: {},
                    features: pages + [SettingsChildFeature(linkClosed: { [unowned self] in events.append("linkClosed") })],
                    disconnected: { [unowned self] in
                        wasOpenAtDisconnect = session.isLinkOpen
                        events.append("disconnected")
                        remote.disconnect()
                    }
                )
            )
            session.start(input: fromApp.fileHandleForReading, output: toApp.fileHandleForWriting, onClose: { [unowned self] in
                events.append("onClose")
            })
        }

        /// Bytes the app's end has not read yet.
        var unread: Int {
            var count: Int32 = 0
            _ = ioctl(toApp.fileHandleForReading.fileDescriptor, 0x4004_667F /* FIONREAD */, &count)
            return Int(count)
        }

        /// Waits for the first line the session writes at start, so what a test breaks next is its own to break.
        func started() async -> Bool {
            await settingsLinkWait(timeout: .seconds(10)) { unread > 0 }
        }

        func closeAppReader() throws {
            try toApp.fileHandleForReading.close()
        }

        func ask(patience: Duration = .seconds(10)) async -> SettingsRequestError? {
            do {
                let _: Int = try await remote.request("test.request", 1, patience: patience)
                return nil
            } catch {
                return error as? SettingsRequestError
            }
        }
    }

    @Test("A request whose write fails ends the link: the waiter is resumed once, then each page's hold, then the process, once")
    func failedWriteEndsTheLinkOnce() async throws {
        let rig = Rig()
        try #require(await rig.started())
        try rig.closeAppReader()
        #expect(await rig.ask() == .disconnected)
        #expect(rig.events == ["disconnected", "linkClosed", "onClose"])
        #expect(rig.wasOpenAtDisconnect == false, "the endpoint is closed before anything is told")
        #expect(rig.remote.waitingCount == 0)
        #expect(!rig.session.isLinkOpen, "the endpoint is closed first, so nothing more is read from the app")
        rig.session.linkEnded()
        #expect(rig.events == ["disconnected", "linkClosed", "onClose"], "ending twice does nothing the second time")
        // The link is closed: another request has nowhere to go, and nothing runs again.
        #expect(await rig.ask() == .disconnected)
        #expect(rig.events == ["disconnected", "linkClosed", "onClose"])
        try rig.fromApp.fileHandleForWriting.close()
        try await Task.sleep(for: .milliseconds(100))
        #expect(rig.events == ["disconnected", "linkClosed", "onClose"], "the app's end closing afterwards finds it done")
    }

    @Test("A write that fails ends a request already waiting, and the one that failed, each once")
    func failedWriteEndsEveryWaiter() async throws {
        let rig = Rig()
        try #require(await rig.started())
        let first = Task { await rig.ask() }
        #expect(await settingsLinkWait(timeout: .seconds(10)) { rig.remote.waitingCount == 1 })
        try rig.closeAppReader()
        #expect(await rig.ask() == .disconnected)
        #expect(await first.value == .disconnected)
        #expect(rig.remote.waitingCount == 0)
        #expect(rig.events == ["disconnected", "linkClosed", "onClose"])
    }

    @MainActor
    private final class Outcome {
        private(set) var error: (any Error)?
        private(set) var isDone = false
        private var task: Task<Void, Never>?

        init(_ run: @escaping @MainActor () async throws -> Void) {
            task = Task { @MainActor [self] in
                do { try await run() } catch { self.error = error }
                isDone = true
            }
        }

        /// Waits for the end, and cancels a task that has none, so a failing test fails and does not hang.
        func settled() async -> Bool {
            let done = await settingsLinkWait(timeout: .seconds(10)) { isDone }
            task?.cancel()
            return done
        }
    }

    @Test("A failed write settles a Tools task and a request that were waiting, with the endpoint closed before either is told")
    func failedWriteSettlesTheToolsTaskAndTheRequest() async throws {
        let app = AppState()
        let report = app.settings.tools.appReport
        let rig = Rig(pages: [SettingsChildFeature.tools(app, followLog: { _ in }, mirrorSwitches: { _ in })])
        try #require(await rig.started())
        let tools = Outcome { try await report.perform(.openRecovery, via: rig.remote, report: { _ in }) }
        let ordinary = Outcome { let _: Int = try await rig.remote.request("test.request", 1, patience: .seconds(10)) }
        try #require(await settingsLinkWait(timeout: .seconds(10)) { report.waitingCount == 1 && rig.remote.waitingCount == 1 })
        try rig.closeAppReader()
        #expect(await rig.ask() == .disconnected, "the request whose write failed")
        #expect(await tools.settled())
        #expect(await ordinary.settled())
        #expect(tools.error as? ToolsTaskFailure == ToolsTaskFailure(message: SettingsRequestError.disconnected.localizedDescription))
        #expect(ordinary.error as? SettingsRequestError == .disconnected)
        #expect(rig.wasOpenAtDisconnect == false)
        #expect(rig.events == ["disconnected", "linkClosed", "onClose"])
        #expect(report.waitingCount == 0)
    }

    @Test("The app's end closing ends the waiting requests, then each page's hold, then the process, once")
    func endOfFileEndsTheLinkOnce() async throws {
        let rig = Rig()
        try #require(await rig.started())
        let waiting = Task { await rig.ask() }
        #expect(await settingsLinkWait(timeout: .seconds(10)) { rig.remote.waitingCount == 1 })
        try rig.fromApp.fileHandleForWriting.close()
        #expect(await settingsLinkWait(timeout: .seconds(10)) { rig.events.contains("onClose") })
        #expect(await waiting.value == .disconnected)
        #expect(rig.events == ["disconnected", "linkClosed", "onClose"])
        try rig.closeAppReader()
        #expect(await rig.ask() == .disconnected)
        try await Task.sleep(for: .milliseconds(100))
        #expect(rig.events == ["disconnected", "linkClosed", "onClose"], "a write after the end finds the link closed")
    }

    @Test("Disconnecting empties the waiting requests before resuming any, and a late answer for one is dropped")
    func disconnectTakesTheMapFirst() async throws {
        let written = Written()
        let remote = SettingsRemote(writeLine: { written.lines.append($0); return true })
        let waiting = Task { () -> SettingsRequestError? in
            do {
                let _: Int = try await remote.request("test.request", 1, patience: .seconds(10))
                return nil
            } catch {
                return error as? SettingsRequestError
            }
        }
        #expect(await settingsLinkWait(timeout: .seconds(10)) { remote.waitingCount == 1 })
        remote.disconnect()
        try #require(remote.waitingCount == 0)
        #expect(await waiting.value == .disconnected)
        remote.disconnect()
        remote.answered(id: UUID(), payload: Data("1".utf8), failure: nil)
        #expect(remote.waitingCount == 0)
        #expect(written.lines.count == 1)
    }

    @MainActor
    private final class Written {
        var lines = [Data]()
    }

    @Test("A page with no override of its own ends the waiting requests of the process's remote")
    func defaultDisconnectReachesTheProcessRemote() throws {
        let session = try SettingsLinkSources.read("Thaw/Settings/Process/SettingsProcessSession.swift")
        #expect(session.contains("var disconnected: () -> Void = { SettingsRemote.current?.disconnect() }"))
    }
}
