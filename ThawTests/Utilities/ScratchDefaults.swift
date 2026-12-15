//
//  ScratchDefaults.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Combine
import Foundation
import os
import Testing
@testable import Thaw

/// Throwaway settings suites, named by paths in the temporary folder so nothing lands in ~/Library/Preferences.
/// Removing is main actor only, since it posts a defaults change the app observes on the main thread.
@MainActor
enum ScratchDefaults {
    /// A new suite name for one test: a path in the temporary folder.
    static nonisolated func name(_ prefix: String) -> String {
        folder.appending(path: "\(prefix).\(UUID().uuidString)").path
    }

    private static nonisolated let folder: URL = {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ThawTestDefaults", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    static func remove(_ name: String) {
        UserDefaults.standard.removePersistentDomain(forName: name)
        CFPreferencesAppSynchronize(name as CFString)
        try? FileManager.default.removeItem(atPath: name + ".plist")
    }

    /// The stores installStore(named:) replaced, most recent last.
    private static var replacedStores: [UserDefaults] = []

    /// The spacing stores installStore(named:) replaced, with their values, most recent last.
    private static var replacedSpacing: [(store: SystemSpacingStore, values: ScratchSpacingValues?)] = []

    /// The menu bar spacing of the innermost scratch store, or nil outside one. Starts unset,
    /// as on a Mac whose spacing was never changed.
    private(set) static var spacingValues: ScratchSpacingValues?

    /// Whether a scratch store is installed: Defaults reads and writes a throwaway suite.
    static var isInstalled: Bool {
        !replacedStores.isEmpty
    }

    /// How many scratch stores are installed, one inside another.
    static var installedCount: Int {
        replacedStores.count
    }

    /// Points Defaults at the suite name, and the menu bar spacing at new scratch values, so a
    /// test never changes the user's spacing. On the main actor, since pointing Defaults
    /// somewhere new registers defaults, which the app observes there. The store notes what
    /// any other test writes to it while it is installed (ScratchStore), and returns what it was written with.
    @discardableResult
    static func installStore(named name: String) throws -> StoreWrites {
        guard let store = ScratchStore(suiteName: name) else {
            throw CocoaError(.featureUnsupported)
        }
        let owner = Test.current?.id
        store.writer = {
            guard let current = Test.current else { return .none }
            return current.id == owner ? .own : .other(current.name)
        }
        replacedStores.append(Defaults.store)
        Defaults.store = store
        let values = ScratchSpacingValues()
        replacedSpacing.append((SystemSpacingStore.current, spacingValues))
        spacingValues = values
        SystemSpacingStore.current = values.store
        return store.writes
    }

    /// Puts back the stores installStore(named:) replaced and deletes the suite.
    static func restoreStore(removing name: String) {
        if let previous = replacedStores.popLast() {
            Defaults.store = previous
        }
        if let previous = replacedSpacing.popLast() {
            SystemSpacingStore.current = previous.store
            spacingValues = previous.values
        }
        remove(name)
    }

    /// Runs body with Defaults reading and writing a throwaway suite, then
    /// puts the real store back and deletes the suite.
    static func withStore(named prefix: String, _ body: (UserDefaults) throws -> Void) throws {
        let name = name(prefix)
        try installStore(named: name)
        defer { restoreStore(removing: name) }
        try body(Defaults.store)
    }
}

/// Menu bar spacing for one test, in memory: what SystemSpacingStore.current reads and writes
/// while a scratch store is installed, and what each spacing manager made then keeps.
final nonisolated class ScratchSpacingValues: Sendable {
    private let values = OSAllocatedUnfairLock<[String: Int]>(initialState: [:])

    subscript(key: String) -> Int? {
        get { values.withLock { $0[key] } }
        set { values.withLock { $0[key] = newValue } }
    }

    var store: SystemSpacingStore {
        SystemSpacingStore(read: { self[$0] }, write: { key, value in self[key] = value })
    }
}

/// A throwaway suite that keeps who writes it, through set(_:forKey:) and removeObject(forKey:).
/// Defaults.store is one global: a suite without .scratchDefaults that writes it while a scratch test holds
/// it writes that test's store. On #152, OrderPassGuardTests' placements noted a move in
/// SwapLayoutApplyTests' swap memory across an await, so restoreRefusesSwaps read another memory back.
/// The trait fails the test that held the store when another test wrote a key it wrote too, and warns of
/// the other keys others wrote. A write from no test (an observer's) isn't noted.
final nonisolated class ScratchStore: UserDefaults {
    /// Who is writing now: the test the store was made for, another test (by name), or no test.
    var writer: @Sendable () -> StoreWriter = { .none }
    let writes = StoreWrites()

    override func set(_ value: Any?, forKey defaultName: String) {
        writes.note(defaultName, by: writer())
        super.set(value, forKey: defaultName)
    }

    override func removeObject(forKey defaultName: String) {
        writes.note(defaultName, by: writer())
        super.removeObject(forKey: defaultName)
    }
}

/// Who writes a scratch store.
nonisolated enum StoreWriter: Equatable, Sendable {
    /// The test the store was made for.
    case own
    /// Another test, by name.
    case other(String)
    /// No test: an observer, a timer, a detached task.
    case none
}

/// What a scratch store was written with, by whom: its own test's keys, and each key another test wrote, once per writer.
final nonisolated class StoreWrites: Sendable {
    private let state = OSAllocatedUnfairLock<(own: Set<String>, foreign: [String])>(initialState: ([], []))

    /// Each key another test wrote, and that test's name.
    var foreign: [String] {
        state.withLock { $0.foreign }
    }

    /// The keys another test wrote that the store's own test wrote too: a clash the test may read back.
    var clashes: [String] {
        state.withLock { state in state.foreign.filter { entry in state.own.contains { entry.hasPrefix("\($0), by ") } } }
    }

    func note(_ key: String, by writer: StoreWriter) {
        state.withLock { state in
            switch writer {
            case .own:
                state.own.insert(key)
            case let .other(test):
                let entry = "\(key), by “\(test)”"
                if !state.foreign.contains(entry) { state.foreign.append(entry) }
            case .none:
                break
            }
        }
    }
}

/// Lets one scratch-store test at a time hold Defaults.store, from install to
/// restore. The trait awaits between those steps, so without it a test in
/// another suite could install its own store in between.
private actor ScratchDefaultsGate {
    static let shared = ScratchDefaultsGate()

    private var isHeld = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        guard isHeld else {
            isHeld = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty {
            isHeld = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}

/// Points Defaults at a throwaway suite for each test it covers, then puts the
/// previous store back and deletes the suite. Defaults.store is one global, so
/// tests using this trait run one at a time, across suites too. Profile managers
/// made during the test, including an AppState's, keep profiles in a throwaway folder,
/// and spacing managers made then read and write scratch values (ScratchDefaults.spacingValues).
///
/// It also carries WindowsOffDesktopTrait: after each test it scans the window server's list for a window of the host that
/// can be seen, and for the host taking the keys (#468). Swift Testing has no hook that runs after every test, so this is
/// where most suites get the scan; don't take it out without putting it somewhere that covers them.
nonisolated struct ScratchDefaultsTrait: TestTrait, SuiteTrait, TestScoping {
    /// Whether this task already runs inside the trait's scope. A test with the trait, in a suite with it, gets it
    /// twice, and the gate isn't reentrant: without this the second would wait for the first, and every test behind it.
    @TaskLocal private static var isHeld = false

    var isRecursive: Bool {
        true
    }

    func provideScope(
        for test: Test,
        testCase _: Test.Case?,
        performing function: @concurrent @Sendable () async throws -> Void
    ) async throws {
        guard !Self.isHeld else {
            try await function()
            return
        }
        let name = ScratchDefaults.name(String(test.name.filter { $0.isLetter || $0.isNumber }))
        let gate = ScratchDefaultsGate.shared
        await gate.acquire()
        let writes: StoreWrites
        do {
            writes = try await ScratchDefaults.installStore(named: name)
        } catch {
            await gate.release()
            throw error
        }
        let profiles = FileManager.default.temporaryDirectory
            .appending(path: "ThawTestProfiles/\(UUID().uuidString)", directoryHint: .isDirectory)
        // Set-aside copies (#460) go to a folder of the test's own, never the app's.
        let setAside = FileManager.default.temporaryDirectory
            .appending(path: "ThawTestSetAside/\(UUID().uuidString)", directoryHint: .isDirectory)
        defer {
            try? FileManager.default.removeItem(at: profiles)
            try? FileManager.default.removeItem(at: setAside)
        }
        var thrown: (any Error)?
        do {
            try await Self.$isHeld.withValue(true) {
                try await ProfileManager.$directoryOverride.withValue(profiles) {
                    try await SetAsideCopy.$directoryOverride.withValue(setAside) {
                        // Most suites that put a window up hold this trait, so it carries the check that none can be seen.
                        try await WindowsOffDesktopTrait().provideScope(for: test, testCase: nil, performing: function)
                    }
                }
            }
        } catch {
            thrown = error
        }
        let clashes = writes.clashes, foreign = writes.foreign
        await ScratchDefaults.restoreStore(removing: name)
        await gate.release()
        // Another test wrote this test's store: the suite it belongs to writes Defaults without the trait or a store of its
        // own. Either fails the holder: a key this test wrote too, or any other (#217; a full run on main showed none).
        if !clashes.isEmpty {
            Issue.record("Another test wrote a key this test wrote, while this test held Defaults.store: \(clashes.joined(separator: "; "))")
        } else if !foreign.isEmpty {
            Issue.record("Other tests wrote Defaults.store while this test held it: \(foreign.joined(separator: "; "))")
        }
        if let thrown { throw thrown }
    }
}

extension Trait where Self == ScratchDefaultsTrait {
    /// Runs each test against a throwaway Defaults.store.
    static var scratchDefaults: Self {
        Self()
    }
}

/// Runs body with SettingsURIHandler announcing changes on a private center,
/// so the live settings models never hear a test's writes.
@MainActor
func withPrivateSettingsChangeCenter(_ body: () throws -> Void) rethrows {
    let previousCenter = SettingsURIHandler.settingsChangeNotificationCenter
    SettingsURIHandler.settingsChangeNotificationCenter = NotificationCenter()
    defer { SettingsURIHandler.settingsChangeNotificationCenter = previousCenter }
    try body()
}

/// The private center delivers these notifications synchronously on the settings writer's main actor.
@MainActor
func settingsAnnouncements(_ name: Notification.Name, during body: () -> Void) -> [Notification] {
    var received: [Notification] = []
    withPrivateSettingsChangeCenter {
        let observer = SettingsURIHandler.settingsChangeNotificationCenter
            .publisher(for: name)
            .sink { received.append($0) }
        defer { observer.cancel() }
        body()
    }
    return received
}

/// Throwaway suites made for one test, removed when the test lets go of them.
@MainActor
final class ScratchSuites {
    private let prefix: String
    private var names = [String]()

    init(prefix: String) {
        self.prefix = prefix
    }

    isolated deinit {
        names.forEach(ScratchDefaults.remove)
    }

    func make() -> UserDefaults? {
        let name = ScratchDefaults.name(prefix)
        names.append(name)
        return UserDefaults(suiteName: name)
    }

    /// make()'s store, for a test that can't throw. A suite named by a path in the temporary folder isn't refused.
    func store() -> UserDefaults {
        guard let store = make() else { preconditionFailure("UserDefaults refused a suite in the temporary folder") }
        return store
    }
}
