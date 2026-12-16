//
//  UpdateCenter.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Observation

/// Both the menu bar app and Settings can host a manual check. Only the menu bar app
/// calls start(), and only it schedules background checks. No background downloads.
@MainActor
@Observable
final class UpdateCenter: NSObject {
    static let shared = UpdateCenter(store: Defaults.store, installed: Constants.versionString)
    static let automaticKey = "RebrabUpdateChecks"
    static let batteryKey = "RebrabReduceUpdateChecksOnBattery"
    static let channelKey = "RebrabUpdateChannel"
    static let lastCheckKey = "RebrabLastUpdateCheck"
    static let availableKey = "RebrabAvailableUpdate"
    private static let confirmedKey = "RebrabConfirmedCurrent"

    enum State: Equatable {
        case idle
        case checking
        case current
        case available(UpdateRelease)
        case downloading
        case cancelling
        case saved(URL)
        case failed(UpdateFailure)
    }

    let store: UserDefaults
    let installed: String
    private(set) var state = State.idle
    private(set) var channel: UpdateChannel
    private(set) var lastCheck: Date?
    var offersIssueLink = false
    @ObservationIgnored var window: NSWindow?

    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var running = false
    @ObservationIgnored private(set) var stopped = false
    @ObservationIgnored private var automaticCheck = false
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private(set) var operation: Task<Void, Never>?
    /// A superseded metadata request can still be unwinding while its replacement runs.
    @ObservationIgnored private var pending: [UUID: Task<Void, Never>] = [:]
    private let power: any UpdatePowerSource
    private let discover: @Sendable (String, UpdateChannel) async throws -> UpdateRelease?
    private let prepare: @Sendable (UpdateRelease, URL) async throws -> UpdateArtifact

    init(
        store: UserDefaults,
        installed: String,
        power: any UpdatePowerSource = UpdatePowerMonitor(),
        discover: @escaping @Sendable (String, UpdateChannel) async throws -> UpdateRelease? = UpdateNetwork.live.latest,
        prepare: @escaping @Sendable (UpdateRelease, URL) async throws -> UpdateArtifact = { try await UpdateArtifact.prepare($0, destination: $1) }
    ) {
        self.store = store
        self.installed = installed
        self.power = power
        self.discover = discover
        self.prepare = prepare
        channel = Self.channel(in: store)
        lastCheck = store.object(forKey: Self.lastCheckKey) as? Date
    }

    var availableVersion: String? {
        Self.available(in: store, installed: installed)
    }

    static func available(in store: UserDefaults, installed: String) -> String? {
        guard let saved = store.string(forKey: availableKey), let candidate = UpdateVersion(saved),
              let current = UpdateVersion(installed), candidate > current,
              !candidate.isPreview || channel(in: store) == .includingPreviews
        else { return nil }
        return saved
    }

    static func reset(in store: UserDefaults) {
        for key in [automaticKey, batteryKey, channelKey, availableKey, lastCheckKey, confirmedKey] {
            store.removeObject(forKey: key)
        }
    }

    private static func channel(in store: UserDefaults) -> UpdateChannel {
        store.string(forKey: channelKey).flatMap(UpdateChannel.init(rawValue:)) ?? .stableOnly
    }

    func select(_ choice: UpdateChannel) {
        guard choice != channel else { return }
        store.removeObject(forKey: Self.availableKey)
        store.removeObject(forKey: Self.lastCheckKey)
        store.removeObject(forKey: Self.confirmedKey)
        store.set(choice.rawValue, forKey: Self.channelKey)
        refresh()
    }

    func start() {
        stopped = false
        running = true
        watch()
    }

    /// Prevent new work, including late save-sheet callbacks. A host must await the
    /// returned task before it exits, even when the user already cancelled or closed the window.
    @discardableResult
    func stop() -> Task<Void, Never>? {
        stopped = true
        running = false
        power.stop()
        observations.removeAll()
        timer?.cancel()
        timer = nil
        cancel()
        window?.close()
        guard !pending.isEmpty else { return nil }
        return Task { [pending] in
            for task in pending.values { await task.value }
        }
    }

    /// AppKit's synchronous termination question must leave the main actor free for cleanup.
    func terminationReply(whenReady: @escaping @MainActor () -> Void) -> NSApplication.TerminateReply {
        guard let cleanup = stop() else { return .terminateNow }
        Task {
            await cleanup.value
            whenReady()
        }
        return .terminateLater
    }

    /// Defaults KVO also delivers changes written by the other process.
    func watch() {
        if observations.isEmpty {
            observations = [
                store.observe(\.rebrabUpdateChecks) { [weak self] _, _ in Task { @MainActor in self?.refresh() } },
                store.observe(\.rebrabReduceUpdateChecksOnBattery) { [weak self] _, _ in Task { @MainActor in self?.refresh() } },
                store.observe(\.rebrabUpdateChannel) { [weak self] _, _ in Task { @MainActor in self?.refresh() } },
            ]
        }
        refresh()
    }

    private func refresh() {
        guard !stopped else { return }
        let selected = Self.channel(in: store)
        lastCheck = store.object(forKey: Self.lastCheckKey) as? Date
        if channel != selected || (automaticCheck && !store.bool(forKey: Self.automaticKey)) {
            channel = selected
            if operation == nil { state = .idle } else { cancel() }
        }
        schedule()
    }

    static func delay(since check: Date?, now: Date, battery: Bool) -> TimeInterval {
        guard let check, check <= now else { return 0 }
        return max(0, (battery ? 48 : 24) * 3600 - now.timeIntervalSince(check))
    }

    private func schedule() {
        timer?.cancel()
        timer = nil
        let enabled = running && store.bool(forKey: Self.automaticKey)
        let reduceOnBattery = enabled && store.rebrabReduceUpdateChecksOnBattery
        if reduceOnBattery {
            power.start { [weak self] in self?.refresh() }
        } else {
            power.stop()
        }
        guard enabled, operation == nil else { return }
        let delay = Self.delay(since: lastCheck, now: .now, battery: reduceOnBattery && power.onBattery)
        guard delay > 0 else {
            check(automatic: true)
            return
        }
        timer = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(delay), tolerance: .seconds(300))
            } catch { return }
            self?.refresh()
        }
    }

    private func begin(_ work: @escaping @MainActor () async -> Void) {
        let id = UUID()
        let task = Task { [weak self] in
            defer { self?.pending[id] = nil }
            await work()
        }
        pending[id] = task
        operation = task
    }

    @discardableResult
    func check(automatic: Bool = false) -> Task<Void, Never>? {
        guard !stopped, operation == nil, !automatic || (running && store.bool(forKey: Self.automaticKey)) else { return nil }
        timer?.cancel()
        automaticCheck = automatic
        state = .checking
        lastCheck = .now
        store.set(lastCheck, forKey: Self.lastCheckKey)
        begin { [weak self, discover, installed, channel] in
            guard !Task.isCancelled else { return }
            if automatic, self?.store.bool(forKey: Self.automaticKey) != true {
                self?.refresh()
                return
            }
            let next: State
            do {
                try Task.checkCancellation()
                next = try await discover(installed, channel).map(State.available) ?? .current
            } catch {
                next = .failed(.metadata)
            }
            guard let self, !Task.isCancelled else { return }
            guard Self.channel(in: store) == channel, !automatic || store.bool(forKey: Self.automaticKey) else {
                refresh()
                return
            }
            switch next {
            case let .available(release):
                store.removeObject(forKey: Self.confirmedKey)
                store.set(release.version, forKey: Self.availableKey)
            case .current:
                store.removeObject(forKey: Self.availableKey)
                store.set(["version": installed, "channel": channel.rawValue, "date": Date.now], forKey: Self.confirmedKey)
            default: break
            }
            finish(next)
        }
        return operation
    }

    @discardableResult
    func download(_ release: UpdateRelease, to destination: URL) -> Task<Void, Never>? {
        guard !stopped, state == .available(release), operation == nil, channel == Self.channel(in: store) else { return nil }
        state = .downloading
        begin { [weak self, prepare, channel] in
            var result = State.idle
            defer { self?.finish(result) }
            do {
                try Task.checkCancellation()
                let artifact = try await prepare(release, destination)
                guard let self, !Task.isCancelled else {
                    artifact.discard()
                    return
                }
                guard Self.channel(in: store) == channel else {
                    artifact.discard()
                    refresh()
                    return
                }
                try artifact.publish()
                result = .saved(destination)
            } catch {
                let failure = error as? UpdateFailure ?? .download
                if !Task.isCancelled || failure == .detach { result = .failed(failure) }
            }
        }
        return operation
    }

    func cancel() {
        guard let operation else { return }
        operation.cancel()
        // A download keeps its slot until its staged file and any private mount are released.
        if state == .downloading || state == .cancelling {
            state = .cancelling
            return
        }
        finish(.idle)
    }

    private func finish(_ result: State) {
        operation = nil
        automaticCheck = false
        state = result
        schedule()
    }
}

extension UpdateCenter {
    enum ReportPrompt: Equatable {
        case available(String)
        case offerCheck
    }

    /// An attempted, failed or cancelled request is not proof of being current. The
    /// other process can have checked, so read its last successful result as well.
    static func reportPrompt(in store: UserDefaults, installed: String, now: Date = .now) -> ReportPrompt? {
        if let version = available(in: store, installed: installed) { return .available(version) }
        guard let result = store.dictionary(forKey: confirmedKey),
              result["version"] as? String == installed,
              result["channel"] as? String == channel(in: store).rawValue,
              let checked = result["date"] as? Date, checked <= now, now.timeIntervalSince(checked) < 6 * 3600
        else { return .offerCheck }
        return nil
    }
}

extension UserDefaults {
    @objc(RebrabUpdateChecks) dynamic var rebrabUpdateChecks: Bool { bool(forKey: "RebrabUpdateChecks") }
    @objc(RebrabReduceUpdateChecksOnBattery) dynamic var rebrabReduceUpdateChecksOnBattery: Bool {
        object(forKey: "RebrabReduceUpdateChecksOnBattery") as? Bool ?? true
    }

    @objc(RebrabUpdateChannel) dynamic var rebrabUpdateChannel: String? { string(forKey: "RebrabUpdateChannel") }
}
