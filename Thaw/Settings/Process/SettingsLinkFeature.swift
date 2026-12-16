//
//  SettingsLinkFeature.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

/// One page's share of the link on the app's side: the live state it sends, the commands it runs
/// and what it reads again. A page that runs in the settings process adds one to SettingsLinkFeatures.
@MainActor
struct SettingsAppFeature {
    /// Each topic's current payload. It is read inside an observation, so a change to anything
    /// observable it reads is sent too. Nil sends nothing.
    var statuses: [String: () -> Data?] = [:]
    /// What the app does with each command's payload.
    var commands: [String: (Data) -> Void] = [:]
    /// Commands that also need to know whether the settings process that sent them is still the live one.
    var originCommands: [String: (Data, SettingsCommandOrigin) -> Void] = [:]
    /// What the app answers each request with. Throwing sends the error's words back instead.
    var requests: [String: (Data) async throws -> Data] = [:]
    /// Short requests that must complete in the current message turn.
    var immediateRequests: [String: (Data) throws -> Data] = [:]
    /// Runs after the settings process wrote the defaults, once AppSettings has been read again.
    var reload: () -> Void = {
        // Most pages keep everything in AppSettings.
    }

    /// Reads a store kept outside the defaults again, by its name.
    var stores: [String: () -> Void] = [:]
    /// Runs when the settings process has ended, however it ended, to undo what only lasts while it runs.
    var processEnded: () -> Void = {
        // Most pages leave nothing behind.
    }
}

/// The settings process a command came from: whether it is still the live link that may be answered (W-APP).
@MainActor
struct SettingsCommandOrigin {
    var isLive: @MainActor () -> Bool
}

/// The same page's share in the settings process: what it does with the app's state, and what it reads again.
@MainActor
struct SettingsChildFeature {
    /// What the page does with each topic's payload from the app.
    var statuses: [String: (Data) -> Void] = [:]
    /// Runs after the app wrote the defaults, once AppSettings has been read again.
    var reload: () -> Void = {
        // Most pages keep everything in AppSettings.
    }

    /// Reads a store kept outside the defaults again, by its name.
    var stores: [String: () -> Void] = [:]
    /// Runs once the link to the app has closed, before this process goes, to end what only the app's word kept open.
    var linkClosed: () -> Void = {
        // Most pages hold nothing the app vouched for.
    }
}

/// The JSON a status or a command carries.
nonisolated enum SettingsLinkPayload {
    /// Keys are sorted, so the same value always encodes to the same bytes and the host can
    /// tell a status it has already sent.
    static func encode(_ value: some Encodable) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(value)
    }

    static func decode<Value: Decodable>(_: Value.Type = Value.self, from data: Data) -> Value? {
        try? JSONDecoder().decode(Value.self, from: data)
    }
}

/// In the settings process, how a page reaches the running app, which has the menu bar engine.
/// Nil in the app itself, where a page acts on the engine directly.
@MainActor
final class SettingsRemote {
    /// Set once by the settings process as it starts.
    static var current: SettingsRemote?

    private let maximumLineBytes: Int
    private let sendChecked: (SettingsLinkMessage, Data) -> Bool
    /// The requests the app has not answered yet.
    private var waiting = [UUID: CheckedContinuation<Data, any Error>]()

    init(send: @escaping (SettingsLinkMessage) -> Void) {
        maximumLineBytes = SettingsLinkMessage.maximumLineBytes
        sendChecked = { message, _ in
            send(message)
            return true
        }
    }

    init(maximumLineBytes: Int = SettingsLinkMessage.maximumLineBytes, writeLine: @escaping (Data) -> Bool) {
        precondition(maximumLineBytes >= SettingsLinkMessage.minimumLineBytes, "a line limit must fit the fixed failure replies")
        self.maximumLineBytes = maximumLineBytes
        sendChecked = { _, line in writeLine(line) }
    }

    /// Sends a message if it fits the limit for its name and says what became of it (`SettingsLinkBudget`).
    private func send(_ message: SettingsLinkMessage) -> SendResult {
        let key = SettingsLinkBudget.key(of: message)
        guard let line = SettingsLinkBudget.fittingLine(of: message, bound: maximumLineBytes) else { return .tooLarge }
        guard sendChecked(message, line) else {
            SettingsLinkBudget.log(.closed, key: key, byteCount: line.count - 1)
            return .closed
        }
        return .sent
    }

    /// Has the app run a command that a SettingsAppFeature registered under this name.
    @discardableResult
    func perform(_ name: String, _ payload: some Encodable) -> SendResult {
        guard let data = SettingsLinkPayload.encode(payload) else {
            SettingsLinkBudget.log(.unencodable, key: SettingsLinkBudget.Key(kind: .command, name: name), byteCount: 0)
            return .unencodable
        }
        return send(.command(name: name, payload: data))
    }

    /// A command that needs nothing but its name.
    @discardableResult
    func perform(_ name: String) -> SendResult {
        send(.command(name: name, payload: Data()))
    }

    /// Tells the app this process saved a store kept outside the defaults.
    func saved(store: String) {
        _ = send(.storeChanged(store: store))
    }

    /// Asks the app and returns its answer. Throws the app's error, or noAnswer once patience runs out.
    func request<Answer: Decodable>(
        _ name: String, _ payload: some Encodable, patience: Duration = SettingsRequestError.patience
    ) async throws -> Answer {
        guard let data = SettingsLinkPayload.encode(payload) else { throw SettingsRequestError.unreadable }
        let id = UUID()
        let message = SettingsLinkMessage.request(id: id, name: name, payload: data)
        guard let line = SettingsLinkBudget.fittingLine(of: message, bound: maximumLineBytes) else {
            throw SettingsRequestError.frameTooLarge
        }
        let giveUp = Task { [weak self] in
            guard (try? await Task.sleep(for: patience)) != nil else { return }
            self?.waiting.removeValue(forKey: id)?.resume(throwing: SettingsRequestError.noAnswer)
        }
        defer { giveUp.cancel() }
        let answer: Data
        do {
            answer = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    waiting[id] = continuation
                    if !sendChecked(message, line) {
                        waiting.removeValue(forKey: id)?.resume(throwing: SettingsRequestError.disconnected)
                    }
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.waiting.removeValue(forKey: id)?.resume(throwing: CancellationError())
                }
            }
        } catch {
            try Task.checkCancellation()
            throw error
        }
        try Task.checkCancellation()
        guard let decoded = SettingsLinkPayload.decode(Answer.self, from: answer) else { throw SettingsRequestError.unreadable }
        return decoded
    }

    /// How many requests are waiting for the app's answer.
    var waitingCount: Int {
        waiting.count
    }

    /// The link has closed: every request still waiting fails now, each once. The map is emptied before anything resumes,
    /// as `answered` does, so a request that registered and then failed its send in one turn is never resumed twice.
    func disconnect() {
        let pending = waiting
        waiting = [:]
        pending.values.forEach { $0.resume(throwing: SettingsRequestError.disconnected) }
    }

    /// Takes the app's reply. One for a request that is no longer waiting is dropped.
    func answered(id: UUID, payload: Data?, failure: String?) {
        guard let continuation = waiting.removeValue(forKey: id) else { return }
        if let payload, failure == nil {
            continuation.resume(returning: payload)
        } else {
            continuation.resume(throwing: SettingsRequestError.failed(failure ?? ""))
        }
    }
}

/// Why a request to the app gave no answer to use.
nonisolated enum SettingsRequestError: LocalizedError, Equatable {
    /// The app ran the request and it failed, with the app's words for why.
    case failed(String)
    /// The app did not answer in time.
    case noAnswer
    case disconnected
    case frameTooLarge
    /// The request or its answer could not be encoded or decoded.
    case unreadable

    /// How long a request waits. The app answers in well under a second unless it is waiting on the menu bar.
    static let patience = Duration.seconds(30)

    var errorDescription: String? {
        switch self {
        case let .failed(words): words
        case .noAnswer: String(localized: "\(Constants.displayName) didn't answer. Try again.")
        case .disconnected: String(localized: "The connection to the app closed. Reopen Settings.")
        case .frameTooLarge: String(localized: "This Settings message is too large to send.")
        case .unreadable: String(localized: "\(Constants.displayName) and its Settings window didn't understand each other.")
        }
    }
}

/// Every page's share of the link. A page that moves to the settings process adds its pane to
/// SettingsProcessRoute.ownProcessPanes and one entry to each list here.
@MainActor
enum SettingsLinkFeatures {
    /// What the app sends, runs and reads again for the pages in the settings process.
    static func app(_ appState: AppState, deputyGrants: SettingsURIDeputyGrants = .shared) -> [SettingsAppFeature] {
        [
            AppearanceSettingsLink.app(appState),
            .modules(host: appState.moduleHost, profiles: appState.profilesFeature),
            DisplaysSettingsLink.app(appState),
            .tools(appState),
            .items(appState),
            ThawBarSettingsLink.app(appState),
            RevealLockSettingsLink.app(appState),
            .hotkeys(appState),
            ProfilesLink.app(appState),
            ProfileSyncLink.app(appState.profileSync),
            SettingsBackupLink.app(appState.settings),
            OnboardingLink.app(appState),
            ApprovalsSettingsLink.app(deputyGrants: deputyGrants),
            PermissionsLink.app(appState.permissions),
        ]
    }

    /// What the settings process does with what the app sends.
    static func child(_ appState: AppState) -> [SettingsChildFeature] {
        [
            AppearanceSettingsLink.child(appState),
            .modules(host: appState.moduleHost, profiles: appState.profilesFeature),
            DisplaysSettingsLink.child(appState),
            .tools(appState),
            .items(appState),
            ThawBarSettingsLink.child(appState),
            RevealLockSettingsLink.child(appState),
            .hotkeys(appState),
            .triggers(appState),
            ProfilesLink.child(profiles: appState.profileManager),
            ProfileSyncLink.child(appState.profileSync),
            PermissionsLink.child(appState.permissions),
            ApprovalsSettingsLink.child(appState.settings.privacy),
        ]
    }
}
