//
//  SettingsLinkToolsLostTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// What the Troubleshooting page hears when its link closes, an answer can't be read, or a task's end is too large to send (#428).
@Suite("Troubleshooting when the link is lost", .serialized, .scratchDefaults)
@MainActor
struct SettingsLinkToolsLostTests {
    @MainActor
    private final class Sink {
        var lines = [Data]()
        var accepts = true
        /// Runs as each line is written, before the writer answers.
        var onWrite: (() -> Void)?
    }

    private func remote(bound: Int = SettingsLinkMessage.maximumLineBytes, sink: Sink) -> SettingsRemote {
        SettingsRemote(maximumLineBytes: bound, writeLine: { line in
            sink.lines.append(line)
            sink.onWrite?()
            return sink.accepts
        })
    }

    /// A task waiting on `report`, its command already written. Its end is waited for with a bound: a task still waiting
    /// then is cancelled, so a test whose task never ends fails instead of hanging.
    @MainActor
    private final class Pending {
        private var isDone = false
        private var task: Task<(any Error)?, Never>?
        /// What the task reported to its page.
        private(set) var reported = [ToolsTaskEvent]()

        init(_ report: ToolsAppReport, _ remote: SettingsRemote, _ tool: ToolsTask) {
            task = Task { @MainActor [self] in
                defer { isDone = true }
                do {
                    try await report.perform(tool, via: remote, report: { reported.append($0) })
                    return nil
                } catch {
                    return error
                }
            }
        }

        func cancel() {
            task?.cancel()
        }

        /// How the task ended.
        var error: (any Error)? {
            get async {
                _ = await settingsLinkWait(timeout: .seconds(10)) { isDone }
                task?.cancel()
                return await task?.value ?? nil
            }
        }
    }

    private func waiting(_ report: ToolsAppReport, via remote: SettingsRemote, task: ToolsTask = .openRecovery) -> Pending {
        Pending(report, remote, task)
    }

    private func isWaiting(_ report: ToolsAppReport, _ count: Int) async -> Bool {
        await settingsLinkWait(timeout: .seconds(10)) { report.waitingCount == count }
    }

    @Test("A command that wasn't sent says why to the page")
    func errorsForEachResult() {
        #expect(ToolsAppReport.error(for: .sent) == nil)
        #expect(ToolsAppReport.error(for: .tooLarge) == .frameTooLarge)
        #expect(ToolsAppReport.error(for: .closed) == .disconnected)
        #expect(ToolsAppReport.error(for: .unencodable) == .unreadable)
    }

    @Test("A task whose command is refused by the link throws at once, why, and waits for nothing")
    func refusedCommandThrows() async throws {
        let sink = Sink()
        let report = ToolsAppReport()
        let path = String(repeating: "a", count: 600)
        let large = waiting(report, via: remote(bound: 512, sink: sink), task: .restoreBackup(URL(fileURLWithPath: path)))
        #expect(await large.error as? SettingsRequestError == .frameTooLarge)
        #expect(sink.lines.isEmpty)
        sink.accepts = false
        let closed = waiting(report, via: remote(sink: sink))
        #expect(await closed.error as? SettingsRequestError == .disconnected)
        #expect(sink.lines.count == 1, "it was tried, once")
        #expect(report.waitingCount == 0)
    }

    @Test("A task that is cancelled throws CancellationError, not a lost link")
    func cancelledTaskThrowsCancellation() async throws {
        let report = ToolsAppReport()
        let task = waiting(report, via: remote(sink: Sink()))
        try #require(await isWaiting(report, 1))
        task.cancel()
        #expect(await task.error is CancellationError)
        #expect(report.waitingCount == 0)
    }

    @Test("A task cancelled before it enters sends nothing, even to a writer that refuses, and says it was cancelled")
    func cancelledBeforeEntrySendsNothing() async throws {
        let sink = Sink()
        sink.accepts = false
        let report = ToolsAppReport()
        let task = waiting(report, via: remote(sink: sink), task: .run(.resetSettings))
        task.cancel()
        #expect(await task.error is CancellationError)
        #expect(sink.lines.isEmpty, "Reset Settings was not sent")
        #expect(report.waitingCount == 0)
    }

    @Test("A task cancelled while its command is written says it was cancelled, not that the link is lost")
    func cancelledDuringTheSendIsCancellation() async throws {
        let sink = Sink()
        sink.accepts = false
        let report = ToolsAppReport()
        var task: Pending?
        sink.onWrite = { task?.cancel() }
        task = waiting(report, via: remote(sink: sink))
        #expect(await task?.error is CancellationError)
        #expect(sink.lines.count == 1)
    }

    @Test("A task cancelled while an answer is on its way acts on none of it", arguments: [
        ToolsTaskEvent.message("Done."), .itemListFileName("a.json"), .finished, .failed("No."),
    ])
    func cancelledWithAnAnswerReadyActsOnNothing(event: ToolsTaskEvent) async throws {
        let sink = Sink()
        let report = ToolsAppReport()
        let task = waiting(report, via: remote(sink: sink))
        try #require(await isWaiting(report, 1))
        report.received(ToolsTaskAnswer(request: try #require(lastRequest(sink)), event: event))
        task.cancel()
        #expect(await task.error is CancellationError)
        #expect(task.reported.isEmpty)
    }

    @Test("A task cancelled as the link is lost says it was cancelled")
    func cancelWinsOverALostLink() async throws {
        let report = ToolsAppReport()
        let task = waiting(report, via: remote(sink: Sink()))
        try #require(await isWaiting(report, 1))
        report.disconnect()
        task.cancel()
        #expect(await task.error is CancellationError)
    }

    @Test("Disconnecting ends every waiting task with a lost link, each once")
    func disconnectEndsEveryTask() async throws {
        let report = ToolsAppReport()
        let remote = remote(sink: Sink())
        let first = waiting(report, via: remote)
        let second = waiting(report, via: remote)
        try #require(await isWaiting(report, 2))
        report.disconnect()
        #expect(report.waitingCount == 0)
        let lost = ToolsTaskFailure(message: SettingsRequestError.disconnected.localizedDescription)
        #expect(await first.error as? ToolsTaskFailure == lost)
        #expect(await second.error as? ToolsTaskFailure == lost)
        report.disconnect()
        report.received(ToolsTaskAnswer(request: UUID(), event: .finished))
    }

    @Test("An answer that can't be read fails every waiting task with the unreadable words, each once")
    func failAllEndsEveryTask() async throws {
        let report = ToolsAppReport()
        let remote = remote(sink: Sink())
        let first = waiting(report, via: remote)
        let second = waiting(report, via: remote)
        try #require(await isWaiting(report, 2))
        let words = SettingsRequestError.unreadable.localizedDescription
        report.failAll(words)
        #expect(report.waitingCount == 0)
        #expect(await first.error as? ToolsTaskFailure == ToolsTaskFailure(message: words))
        #expect(await second.error as? ToolsTaskFailure == ToolsTaskFailure(message: words))
    }

    /// The id of the task the last command asked for.
    private func lastRequest(_ sink: Sink) -> UUID? {
        guard let line = sink.lines.last, case let .command(_, payload)? = SettingsLinkMessage(line: line.dropLast()) else { return nil }
        return SettingsLinkPayload.decode(ToolsTaskRequest.self, from: payload)?.id
    }

    // MARK: The page's feature

    @Test("The page's feature fails the waiting tasks for an answer it can't decode, and ends them when the link closes")
    func featureWiring() async throws {
        let child = AppState()
        let report = child.settings.tools.appReport
        let feature = SettingsChildFeature.tools(child, followLog: { _ in }, mirrorSwitches: { _ in })
        let remote = remote(sink: Sink())
        let unreadable = waiting(report, via: remote)
        try #require(await isWaiting(report, 1))
        let answer = try #require(feature.statuses[ToolsLink.answer])
        answer(Data("not an answer".utf8))
        #expect(await unreadable.error as? ToolsTaskFailure == ToolsTaskFailure(message: SettingsRequestError.unreadable.localizedDescription))
        let lost = waiting(report, via: remote)
        try #require(await isWaiting(report, 1))
        feature.linkClosed()
        #expect(await lost.error as? ToolsTaskFailure == ToolsTaskFailure(message: SettingsRequestError.disconnected.localizedDescription))
    }

    // MARK: A task's end that is too large to send

    @MainActor
    private final class App {
        var sent = [ToolsTaskAnswer]()
        var attempts = 0
        /// The link's limit; the real table decides what fits.
        var bound = 512
        /// What every send says, when set; otherwise the table decides.
        var forced: SendResult?
        var huge = String(repeating: "x", count: 2000)
        let tools = ToolsSettings()
        let moveMonitor = MovePipelineMonitor()

        struct Huge: LocalizedError {
            var errorDescription: String?
        }

        init() {
            tools.setLogEnabled = { _ in }
            tools.sendRotationPolicy = { _ in }
        }

        var performer: ToolsTaskPerformer {
            ToolsTaskPerformer(
                waitForMoves: {},
                resetSettings: { .done },
                rebuildSavedLayout: { [self] in throw Huge(errorDescription: huge) },
                forgetStrandedRepairs: {},
                restartMenuBar: {},
                resetPermissions: { [self] in huge },
                chooseReducedMode: {},
                openRecovery: {},
                writeItemList: { URL(fileURLWithPath: "/tmp/unused.json") },
                restoreBackup: { _ in LayoutBackups.Outcome(keysWritten: 0, sectionsChanged: 0, absent: 0, backupName: nil) },
                relaunch: {},
                quit: {}
            )
        }

        lazy var link = ToolsAppLink(tools: tools, moveMonitor: moveMonitor, app: ToolsAppLink.AppSide(
            performer: { [weak self] in self?.performer },
            relaunch: {},
            openLogFile: { nil },
            newestLogFile: { nil },
            sampleDirectory: { FileManager.default.temporaryDirectory },
            isLayoutTableUnreadable: { false },
            revealGate: { nil },
            send: { [weak self] topic, payload in
                guard let self else { return .closed }
                attempts += 1
                let message = SettingsLinkMessage.status(topic: topic, payload: payload)
                if let forced { return forced }
                guard SettingsLinkBudget.fittingLine(of: message, bound: bound) != nil else { return .tooLarge }
                if let answer = SettingsLinkPayload.decode(ToolsTaskAnswer.self, from: payload) { sent.append(answer) }
                return .sent
            }
        ))

        func run(_ task: ToolsTask) throws -> UUID {
            let request = ToolsTaskRequest(id: UUID(), task: task)
            let payload = try #require(SettingsLinkPayload.encode(request))
            link.received(payload, from: SettingsCommandOrigin(isLive: { true }))
            return request.id
        }
    }

    private var frameTooLarge: String {
        SettingsRequestError.frameTooLarge.localizedDescription
    }

    @Test("The fixed failure that stands in for a task's end fits the least limit a link can have")
    func replacementFitsTheFloor() throws {
        let answer = ToolsTaskAnswer(request: UUID(), event: .failed(frameTooLarge))
        let payload = try #require(SettingsLinkPayload.encode(answer))
        let message = SettingsLinkMessage.status(topic: ToolsLink.answer, payload: payload)
        #expect(SettingsLinkMessage.fits(message.line, maximumLineBytes: SettingsLinkMessage.minimumLineBytes))
        #expect(SettingsLinkBudget.fittingLine(of: message, bound: SettingsLinkMessage.minimumLineBytes) != nil)
        #expect(message.line.count < 300, "about 212 bytes, well inside it")
    }

    @Test("A failure too large to send is replaced by the fixed failure under the same request")
    func oversizedFailureIsReplaced() async throws {
        let app = App()
        let id = try app.run(.run(.resetMenuBarLayoutPositions))
        #expect(await settingsLinkWait(timeout: .seconds(10)) { !app.sent.isEmpty })
        #expect(app.sent == [ToolsTaskAnswer(request: id, event: .failed(frameTooLarge))])
        #expect(app.attempts == 2, "the failure, then its replacement")
    }

    @Test("A progress message too large to send is dropped, and the task's end still arrives")
    func oversizedMessageIsDropped() async throws {
        let app = App()
        let id = try app.run(.run(.resetPermissions))
        #expect(await settingsLinkWait(timeout: .seconds(10)) { !app.sent.isEmpty })
        #expect(app.sent == [ToolsTaskAnswer(request: id, event: .finished)])
        #expect(app.attempts == 2, "the message was tried once and not replaced")
    }

    @Test("A task's end that can't be sent as a finish is replaced too, once")
    func finishedIsReplaced() async throws {
        let app = App()
        app.forced = .tooLarge
        _ = try app.run(.run(.resetSettings))
        #expect(await settingsLinkWait(timeout: .seconds(10)) { app.attempts >= 3 })
        try await Task.sleep(for: .milliseconds(100))
        #expect(app.attempts == 3, "the message, the finish, and the one replacement")
    }

    @Test("A link that has closed gets no replacement: only a message that was too large is replaced")
    func closedLinkGetsNoReplacement() async throws {
        let app = App()
        app.forced = .closed
        _ = try app.run(.run(.resetMenuBarLayoutPositions))
        #expect(await settingsLinkWait(timeout: .seconds(10)) { app.attempts >= 1 })
        try await Task.sleep(for: .milliseconds(100))
        #expect(app.attempts == 1)
    }
}
