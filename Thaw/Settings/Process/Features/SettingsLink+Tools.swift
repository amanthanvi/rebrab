//
//  SettingsLink+Tools.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// The names the Troubleshooting page uses on the link.
nonisolated enum ToolsLink {
    /// The app's recent item moves, sent while detailed logging is on.
    static let moves = "tools.moves"
    /// What else the page shows that only the app knows. See ToolsAppStatus.
    static let status = "tools.status"
    /// What a task the page asked for says, and how it ended. See ToolsTaskAnswer.
    static let answer = "tools.answer"
    /// The page came up, so the app looks at its status again.
    static let refresh = "tools.refresh"
    /// A task for the app. See ToolsTaskRequest.
    static let perform = "tools.perform"
    static let relaunch = "tools.relaunch"
}

/// What the Troubleshooting page shows that only the running app knows.
nonisolated struct ToolsAppStatus: Codable, Equatable, Sendable {
    /// Leaf filename of the log file the app is writing, which the settings process appends to. Nil while the log is off.
    var openLogFileName: String?
    /// The name the page shows: that file, or the newest one when none is open.
    var logFileName: String?
    var hasCaptureSamples = false
    /// Whether the app may read macOS's saved menu bar layout. Only the app holds that grant.
    var isLayoutTableUnreadable = false
    /// The apps switched off in System Settings › Menu Bar, not by Rebrab, sorted; nil while the app can't tell.
    /// Only the app reads Control Center's list: the settings process answers from this (MenuBarAllowState.mirror).
    var switchedOffInSystemSettings: [String]?
}

/// A task with the number its answers come back under.
nonisolated struct ToolsTaskRequest: Codable, Equatable, Sendable {
    var id: UUID
    var task: ToolsTask
}

nonisolated struct ToolsTaskAnswer: Codable, Equatable, Sendable {
    var request: UUID
    var event: ToolsTaskEvent
}

/// A task that failed in the app, with the app's words for why.
nonisolated struct ToolsTaskFailure: LocalizedError, Equatable {
    var message: String

    var errorDescription: String? {
        message
    }
}

// MARK: - In the app

/// The Troubleshooting page's share of the link in the app: it sends what only the app knows and
/// does the tasks its settings process asks for.
@MainActor
@Observable
final class ToolsAppLink {
    /// What the link reads from the app and does in it.
    struct AppSide {
        /// Nil once the app's state has gone, when there is nothing left to act on.
        var performer: () -> ToolsTaskPerformer?
        var relaunch: () -> Void
        var openLogFile: () -> URL?
        var newestLogFile: () -> URL?
        var sampleDirectory: () -> URL
        /// Posted when a capture sample is written.
        var sampleWritten = CaptureDiagnostics.didWriteSample
        var isLayoutTableUnreadable: () -> Bool
        /// The apps switched off in System Settings, now and as they change, while the settings process runs.
        var switchedOff: () -> AsyncStream<Set<String>?> = { AsyncStream { $0.finish() } }
        /// The gate the moves are screened by (MB-SEC-056, 03#4). Nil once the app's state has gone.
        var revealGate: () -> RevealGate?
        var send: (_ topic: String, _ payload: Data) -> SendResult
    }

    private static let diagLog = DiagLog(category: "ToolsAppLink")

    private let tools: ToolsSettings
    private let moveMonitor: MovePipelineMonitor
    private let app: AppSide
    /// Counts what can change the status without anything observable changing, so it is looked at again.
    private var statusRevision = 0
    @ObservationIgnored
    private var sampleWatch: Task<Void, Never>?
    @ObservationIgnored
    private var running: Task<Void, Never>?
    /// The last answer of app.switchedOff, sent in the status.
    private var switchedOff: Set<String>?
    @ObservationIgnored
    private var switchWatch: Task<Void, Never>?
    /// Whether moves were sent since this settings process started, so turning logging off wipes them there.
    @ObservationIgnored
    private var hasSentMoves = false

    init(tools: ToolsSettings, moveMonitor: MovePipelineMonitor, app: AppSide) {
        self.tools = tools
        self.moveMonitor = moveMonitor
        self.app = app
    }

    var feature: SettingsAppFeature {
        SettingsAppFeature(
            statuses: [
                // At most the 25 newest moves, and only while the page lists them.
                ToolsLink.moves: { [self] in movesPayload() },
                ToolsLink.status: { [self] in SettingsLinkPayload.encode(status()) },
            ],
            commands: [
                ToolsLink.refresh: { [self] _ in refresh() },
                ToolsLink.relaunch: { [self] _ in app.relaunch() },
            ],
            originCommands: [
                ToolsLink.perform: { [self] in received($0, from: $1) },
            ],
            processEnded: { [self] in
                sampleWatch?.cancel()
                sampleWatch = nil
                switchWatch?.cancel()
                switchWatch = nil
                switchedOff = nil
                hasSentMoves = false
            }
        )
    }

    /// The moves the page lists, without any the reveal lock hides now (03#4). While logging is on it is always a
    /// snapshot, empty or not; once logging goes off, or with no gate to screen by, an empty one wipes what the settings
    /// process shows. Nil before anything was sent.
    private func movesPayload() -> Data? {
        let gate = app.revealGate()
        _ = gate?.screeningRevision
        guard tools.enableDiagnosticLogging, let gate else {
            return hasSentMoves ? SettingsLinkPayload.encode(MovePipelineMonitor.Snapshot()) : nil
        }
        hasSentMoves = true
        return SettingsLinkPayload.encode(moveMonitor.screenedSnapshot(isScreened: { gate.isScreened($0) }, isAnyLockOn: gate.isAnyLockOn))
    }

    private func status() -> ToolsAppStatus {
        // Any of the log settings can open, close or replace the log file.
        _ = (statusRevision, tools.enableDiagnosticLogging, tools.diagnosticLogMaxSizeMB)
        _ = (tools.diagnosticLogRetentionDays, tools.diagnosticLogRotationInterval)
        let logFile = app.openLogFile()
        let samples = app.sampleDirectory()
        watchSwitches()
        return ToolsAppStatus(
            openLogFileName: logFile?.lastPathComponent,
            logFileName: (logFile ?? app.newestLogFile())?.lastPathComponent,
            hasCaptureSamples: MaintenanceTools.hasCaptureSamples(in: samples),
            isLayoutTableUnreadable: app.isLayoutTableUnreadable(),
            switchedOffInSystemSettings: switchedOff?.sorted()
        )
    }

    /// Follows the switches in System Settings from the first status a settings process is sent until it
    /// ends, so Layout and Troubleshooting there see a change without reading Control Center's list.
    private func watchSwitches() {
        guard switchWatch == nil else { return }
        let changes = app.switchedOff()
        switchWatch = Task { @MainActor [weak self] in
            for await off in changes {
                guard let self else { return }
                if off != switchedOff { switchedOff = off }
            }
        }
    }

    /// Looks at the status again, and from now on whenever a capture sample is written.
    private func refresh() {
        statusRevision += 1
        guard sampleWatch == nil else { return }
        let written = NotificationCenter.default.notifications(named: app.sampleWritten)
        sampleWatch = Task { @MainActor [weak self] in
            for await _ in written {
                self?.statusRevision += 1
            }
        }
    }

    func received(_ payload: Data, from origin: SettingsCommandOrigin) {
        guard let request = SettingsLinkPayload.decode(ToolsTaskRequest.self, from: payload) else { return }
        let earlier = running
        // One task at a time, in the order asked. A task runs to its end even when the settings
        // process has gone: half a restore is worse than a whole one.
        running = Task { @MainActor [self] in
            await earlier?.value
            await run(request, from: origin)
        }
    }

    private func run(_ request: ToolsTaskRequest, from origin: SettingsCommandOrigin) async {
        // Reset revokes Menu Bar Access: one asked by a settings process that has since gone never starts (#415),
        // and only that process hears how it ended. A replacement reads the result from Privacy.
        let isReset = request.task == .run(.resetSettings)
        if isReset, !origin.isLive() {
            Self.diagLog.info("Reset all settings: not run, its settings process is gone")
            return
        }
        guard let performer = app.performer() else { return }
        let reply: (ToolsTaskEvent) -> Void = { [self] event in
            if !isReset || origin.isLive() { answer(request.id, event) }
        }
        do {
            try await performer.perform(request.task) { reply($0) }
            reply(.finished)
        } catch {
            reply(.failed(error.localizedDescription))
        }
        statusRevision += 1
    }

    /// Sends an answer. One that is over the limit is replaced, when it ends a task, by a fixed short failure under the same
    /// request, so the page isn't left waiting; one that only reports progress is dropped. The replacement is tried once.
    private func answer(_ request: UUID, _ event: ToolsTaskEvent) {
        guard let payload = SettingsLinkPayload.encode(ToolsTaskAnswer(request: request, event: event)) else { return }
        guard app.send(ToolsLink.answer, payload) == .tooLarge else { return }
        switch event {
        case .finished, .failed:
            let words = SettingsRequestError.frameTooLarge.localizedDescription
            guard let fixed = SettingsLinkPayload.encode(ToolsTaskAnswer(request: request, event: .failed(words))) else { return }
            _ = app.send(ToolsLink.answer, fixed)
        case .message, .restored, .itemListFileName:
            Self.diagLog.warning("A task's progress was too large to send and was dropped")
        }
    }
}

extension SettingsAppFeature {
    static func tools(_ appState: AppState) -> SettingsAppFeature {
        ToolsAppLink(
            tools: appState.settings.tools,
            moveMonitor: appState.itemManager.moveMonitor,
            app: ToolsAppLink.AppSide(
                performer: { [weak appState] in appState.map(ToolsTaskPerformer.live) },
                relaunch: { [weak appState] in appState?.restartSelf() },
                openLogFile: { DiagnosticLogger.shared.currentLogFile },
                newestLogFile: { DiagnosticLogger.shared.latestLogFile },
                sampleDirectory: { CaptureDiagnostics.sampleDirectory },
                isLayoutTableUnreadable: { !MenuBarMechanism.shared.grantState(.table).isUsableForWrites },
                switchedOff: { SystemSwitchWatch.switchedOff() },
                revealGate: { [weak appState] in appState?.menuBarManager.revealGate },
                send: { [weak appState] in appState?.settingsProcessHost.send(status: $0, payload: $1) ?? .closed }
            )
        ).feature
    }
}

// MARK: - In the settings process

/// In the settings process, what the running app says for the Troubleshooting page: the state
/// only it knows, and the answers to the tasks the page asked for.
@MainActor
@Observable
final class ToolsAppReport {
    private(set) var status = ToolsAppStatus()
    @ObservationIgnored
    var hostPID: () -> pid_t? = { SettingsProcessParentAuth.authenticatedHostPID }
    @ObservationIgnored
    private var waiting = [UUID: AsyncStream<ToolsTaskEvent>.Continuation]()

    /// Capture samples folder derived locally from the authenticated host PID (never taken from wire JSON).
    var sampleDirectory: URL {
        if let pid = hostPID() {
            return CaptureDiagnostics.sampleDirectory(forProcessIdentifier: pid)
        }
        return CaptureDiagnostics.sampleDirectory
    }

    func show(_ status: ToolsAppStatus) {
        self.status = status
    }

    func received(_ answer: ToolsTaskAnswer) {
        waiting[answer.request]?.yield(answer.event)
    }

    /// How many tasks are waiting for the app's word.
    var waitingCount: Int {
        waiting.count
    }

    /// The link has closed, so every task waiting for the app's word fails now, each once, with the lost link's words.
    func disconnect() {
        failAll(SettingsRequestError.disconnected.localizedDescription)
    }

    /// Ends every task waiting with these words, each once, when an answer arrived that can't be matched to its task.
    func failAll(_ words: String) {
        let pending = waiting
        waiting = [:]
        for continuation in pending.values {
            continuation.yield(.failed(words))
            continuation.finish()
        }
    }

    /// What a command that wasn't sent says to the page, or nil when it was.
    static func error(for result: SendResult) -> SettingsRequestError? {
        switch result {
        case .sent: nil
        case .tooLarge: .frameTooLarge
        case .closed: .disconnected
        case .unencodable: .unreadable
        }
    }

    /// Has the app run task, reports what it says and returns when it finished. Throws a
    /// ToolsTaskFailure with the app's words when it failed. A task cancelled before it enters sends nothing, and one
    /// cancelled while it waits acts on nothing it is then handed: Reset Settings must not run for a page that has gone.
    func perform(_ task: ToolsTask, via remote: SettingsRemote, report: (ToolsTaskEvent) -> Void) async throws {
        try Task.checkCancellation()
        let request = UUID()
        let (events, continuation) = AsyncStream<ToolsTaskEvent>.makeStream()
        waiting[request] = continuation
        defer { waiting[request] = nil }
        let sent = remote.perform(ToolsLink.perform, ToolsTaskRequest(id: request, task: task))
        try Task.checkCancellation()
        if let error = Self.error(for: sent) {
            throw error
        }
        for await event in events {
            try Task.checkCancellation()
            switch event {
            case .message, .restored, .itemListFileName: report(event)
            case .finished: return
            case let .failed(message): throw ToolsTaskFailure(message: message)
            }
        }
        // The stream ends when this task is cancelled or the link closes; only the second is a lost link.
        try Task.checkCancellation()
        throw SettingsRequestError.disconnected
    }

    /// Appends this process's log lines to the named file inside the app's log directory, and stops
    /// when the app's log is off. The settings process never opens a file of its own, rotates or prunes.
    static func appendToLog(_ fileName: String?, logger: DiagnosticLogger = .shared) {
        guard let fileName else {
            logger.isEnabled = false
            return
        }
        if logger.currentLogFile?.lastPathComponent != fileName {
            _ = logger.attachToLogFile(named: fileName)
        }
    }
}

extension SettingsChildFeature {
    static func tools(
        _ appState: AppState,
        followLog: @escaping @MainActor (String?) -> Void = { ToolsAppReport.appendToLog($0) },
        mirrorSwitches: @escaping @MainActor (Set<String>?) -> Void = MenuBarAllowState.mirror
    ) -> SettingsChildFeature {
        let report = appState.settings.tools.appReport
        let moveMonitor = appState.itemManager.moveMonitor
        return SettingsChildFeature(statuses: [
            ToolsLink.moves: { payload in
                if let moves = SettingsLinkPayload.decode(MovePipelineMonitor.Snapshot.self, from: payload) {
                    moveMonitor.show(moves)
                }
            },
            ToolsLink.status: { payload in
                guard let status = SettingsLinkPayload.decode(ToolsAppStatus.self, from: payload) else { return }
                report.show(status)
                followLog(status.openLogFileName)
                mirrorSwitches(status.switchedOffInSystemSettings.map(Set.init))
            },
            ToolsLink.answer: { payload in
                if let answer = SettingsLinkPayload.decode(ToolsTaskAnswer.self, from: payload) {
                    report.received(answer)
                } else {
                    report.failAll(SettingsRequestError.unreadable.localizedDescription)
                }
            },
        ], linkClosed: { report.disconnect() })
    }
}
