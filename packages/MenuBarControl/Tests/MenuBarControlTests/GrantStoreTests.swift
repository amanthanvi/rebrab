import Darwin
import Foundation
import MenuBarControl
import MenuBarControlCore
import Testing

@Suite("GrantStore revocation and cross-process locking")
struct GrantStoreTests {
    private static func makeFixture() throws -> (root: URL, stateDir: URL, home: String, tableFile: URL, trackedFile: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("grant-store-test-\(UUID().uuidString)")
        let stateDir = root.appendingPathComponent("state", isDirectory: true)
        let homeDir = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        let home = homeDir.path
        let tableFile = URL(fileURLWithPath: GrantTarget.table.container(home: home).plistPath)
        let trackedFile = URL(fileURLWithPath: GrantTarget.tracked.container(home: home).plistPath)
        for file in [tableFile, trackedFile] {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("plist".utf8).write(to: file)
        }
        return (root, stateDir, home, tableFile, trackedFile)
    }

    private static func makeStore(
        directory: URL,
        home: String,
        hasFullDiskAccess: @escaping @Sendable () -> Bool = { false }
    ) -> GrantStore {
        GrantStore(directory: directory, home: home, hasFullDiskAccess: hasFullDiskAccess)
    }

    private static func storedBookmarkBytes(for target: GrantTarget, in store: GrantStore) throws -> Data? {
        guard FileManager.default.fileExists(atPath: store.fileURL.path) else { return nil }
        let raw = try Data(contentsOf: store.fileURL)
        let dict = try #require(PropertyListSerialization.propertyList(from: raw, options: [], format: nil) as? [String: Any])
        return dict[target.rawValue] as? Data
    }

    @Test("revokeAll clears both targets, stops active scopes, and unlinks grants.plist")
    func revokeAllClearsBothTargetsAndDeletesGrantsPlist() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let store = Self.makeStore(directory: fixture.stateDir, home: fixture.home)

        try store.store(pickedURL: fixture.tableFile, for: .table)
        try store.store(pickedURL: fixture.trackedFile, for: .tracked)
        #expect(store.hasBookmark(.table))
        #expect(store.hasBookmark(.tracked))
        #expect(store.activate(.table) == .bookmark(refreshed: false))
        #expect(store.activate(.tracked) == .bookmark(refreshed: false))
        #expect(store.hasActiveScopeForTesting(.table))
        #expect(store.hasActiveScopeForTesting(.tracked))

        try store.revokeAll()

        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        #expect(!store.hasBookmark(.table))
        #expect(!store.hasBookmark(.tracked))
        #expect(!store.hasActiveScopeForTesting(.table))
        #expect(!store.hasActiveScopeForTesting(.tracked))
    }

    @Test("revokeAll throws when grants.plist cannot be removed and leaves the file intact")
    func revokeAllThrowsWhenGrantsPlistCannotBeRemoved() throws {
        let fixture = try Self.makeFixture()
        defer {
            chmod(fixture.stateDir.path, 0o700)
            try? FileManager.default.removeItem(at: fixture.root)
        }
        let store = Self.makeStore(directory: fixture.stateDir, home: fixture.home)
        try store.store(pickedURL: fixture.tableFile, for: .table)
        // Lock directory write permission after grants.plist and grants.lock exist so unlink fails with EACCES.
        #expect(chmod(fixture.stateDir.path, 0o500) == 0)

        #expect(throws: GrantStoreError.self) {
            try store.revokeAll()
        }
        #expect(FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    @Test("revokeAll is idempotent when no grants.plist exists")
    func revokeAllIsIdempotentWhenNoGrantsFileExists() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let store = Self.makeStore(directory: fixture.stateDir, home: fixture.home)

        try store.revokeAll()
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    @Test("revokeAll preserves unknown future keys in grants.plist")
    func revokePreservesUnknownFutureKeys() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let store = Self.makeStore(directory: fixture.stateDir, home: fixture.home)

        try store.store(pickedURL: fixture.tableFile, for: .table)
        try store.store(pickedURL: fixture.trackedFile, for: .tracked)

        let raw = try Data(contentsOf: store.fileURL)
        var dict = try #require(PropertyListSerialization.propertyList(from: raw, options: [], format: nil) as? [String: Any])
        dict["futureGrant"] = "keep-me"
        let rewritten = try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
        try rewritten.write(to: store.fileURL)

        try store.revokeAll()

        #expect(FileManager.default.fileExists(atPath: store.fileURL.path))
        #expect(!store.hasBookmark(.table))
        #expect(!store.hasBookmark(.tracked))
        let afterData = try Data(contentsOf: store.fileURL)
        let afterDict = try #require(PropertyListSerialization.propertyList(from: afterData, options: [], format: nil) as? [String: Any])
        #expect(afterDict["futureGrant"] as? String == "keep-me")
        #expect(afterDict.count == 1)
    }

    @Test("revoke refuses malformed grants.plist without deleting it")
    func revokeRefusesMalformedStoreWithoutDeletingFile() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let store = Self.makeStore(directory: fixture.stateDir, home: fixture.home)
        let corrupt = Data("not-a-plist".utf8)
        try corrupt.write(to: store.fileURL)

        #expect(throws: GrantStoreError.self) {
            try store.revokeAll()
        }
        #expect(try Data(contentsOf: store.fileURL) == corrupt)
    }

    @Test("revoke refuses a directory in place of grants.plist without removing it")
    func revokeRefusesDirectoryInPlaceOfGrantsPlistWithoutRemovingIt() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let store = Self.makeStore(directory: fixture.stateDir, home: fixture.home)
        try FileManager.default.createDirectory(at: store.fileURL, withIntermediateDirectories: true)
        let sentinel = store.fileURL.appendingPathComponent("sentinel.txt")
        try Data("do-not-delete".utf8).write(to: sentinel)

        #expect(throws: GrantStoreError.unexpectedFileType("directory")) {
            try store.revokeAll()
        }
        #expect(FileManager.default.fileExists(atPath: sentinel.path))
    }

    @Test("revoke refuses a FIFO in place of grants.plist without blocking (O_NONBLOCK + fstat)")
    func revokeRefusesFIFOWithoutBlocking() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let store = Self.makeStore(directory: fixture.stateDir, home: fixture.home)
        #expect(mkfifo(store.fileURL.path, 0o600) == 0)

        #expect(throws: GrantStoreError.unexpectedFileType("non-regular file")) {
            try store.revokeAll()
        }
    }

    @Test("reactivate completes cleanly under grants.lock without deadlocking")
    func reactivateDoesNotDeadlockUnderGrantsLock() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let store = Self.makeStore(directory: fixture.stateDir, home: fixture.home)
        try store.store(pickedURL: fixture.tableFile, for: .table)
        #expect(store.activate(.table) == .bookmark(refreshed: false))

        let state = store.reactivate(.table)
        #expect(state == .bookmark(refreshed: false))
        #expect(store.hasActiveScopeForTesting(.table))
    }

    @Test("stale refresh racing revokeAll serializes under grants.lock and cannot resurrect grants.plist")
    func staleRefreshRacingRevokeAllCannotResurrectGrantsPlist() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let store = Self.makeStore(directory: fixture.stateDir, home: fixture.home)
        try store.store(pickedURL: fixture.tableFile, for: .table)

        let enteredRefresh = DispatchSemaphore(value: 0)
        let allowSave = DispatchSemaphore(value: 0)
        let refreshDone = DispatchSemaphore(value: 0)
        let revokeDone = DispatchSemaphore(value: 0)

        var refreshingStore = store
        refreshingStore.forceStaleForTesting = true
        refreshingStore.onBeforeStaleSaveForTesting = {
            enteredRefresh.signal()
            _ = allowSave.wait(timeout: .now() + 2)
        }

        let frozenRefreshingStore = refreshingStore
        let revokeFinishedBeforeSave = FlagBox()
        let revokeErrorBox = ErrorBox()

        DispatchQueue.global(qos: .userInitiated).async {
            _ = frozenRefreshingStore.activate(.table)
            refreshDone.signal()
        }
        #expect(enteredRefresh.wait(timeout: .now() + 2) == .success)

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try store.revokeAll()
            } catch {
                revokeErrorBox.set(error)
            }
            revokeDone.signal()
        }

        // Wait briefly: while grants.lock is held by refresh, revokeAll must stay blocked.
        if revokeDone.wait(timeout: .now() + 0.1) == .success {
            revokeFinishedBeforeSave.set()
        }
        allowSave.signal()

        #expect(refreshDone.wait(timeout: .now() + 2) == .success)
        if !revokeFinishedBeforeSave.get() {
            #expect(revokeDone.wait(timeout: .now() + 2) == .success)
        }

        #expect(revokeErrorBox.get() == nil)
        #expect(!revokeFinishedBeforeSave.get(), "revokeAll must wait on grants.lock instead of interleaving with stale refresh")
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path), "stale refresh must never resurrect grants.plist")
        #expect(!store.hasBookmark(.table))
    }

    @Test("activate fast path serves already-active grants without taking grants.lock")
    func activateFastPathSkipsGrantsLockWhenAlreadyActive() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let store = Self.makeStore(directory: fixture.stateDir, home: fixture.home)
        try store.store(pickedURL: fixture.tableFile, for: .table)
        #expect(store.activate(.table) == .bookmark(refreshed: false))

        let lockHeld = DispatchSemaphore(value: 0)
        let releaseLock = DispatchSemaphore(value: 0)
        let lockThreadDone = DispatchSemaphore(value: 0)
        let lock = MechanismLock.at(store.lockURL)
        DispatchQueue.global(qos: .userInitiated).async {
            _ = try? lock.withLock {
                lockHeld.signal()
                _ = releaseLock.wait(timeout: .now() + 2)
            }
            lockThreadDone.signal()
        }
        #expect(lockHeld.wait(timeout: .now() + 2) == .success)
        defer {
            releaseLock.signal()
            _ = lockThreadDone.wait(timeout: .now() + 2)
        }

        // While another thread holds grants.lock and grants.plist is unreadable, hot-path activate must
        // return immediately from the in-memory active fast path without touching grants.lock or disk.
        #expect(chmod(store.fileURL.path, 0o000) == 0)
        defer { chmod(store.fileURL.path, 0o600) }
        let start = Date()
        #expect(store.activate(.table) == .bookmark(refreshed: false))
        #expect(Date().timeIntervalSince(start) < 0.5)
    }

    @Test("scratch store active scopes are isolated by standardized store path")
    func scratchStoreActiveScopesAreIsolatedByPath() throws {
        let first = try Self.makeFixture()
        let second = try Self.makeFixture()
        defer {
            try? FileManager.default.removeItem(at: first.root)
            try? FileManager.default.removeItem(at: second.root)
        }
        let storeA = Self.makeStore(directory: first.stateDir, home: first.home)
        let storeB = Self.makeStore(directory: second.stateDir, home: second.home)
        try storeA.store(pickedURL: first.tableFile, for: .table)

        #expect(storeA.activate(.table) == .bookmark(refreshed: false))
        #expect(storeA.hasActiveScopeForTesting(.table))
        #expect(!storeB.hasActiveScopeForTesting(.table))
        #expect(storeB.activate(.table) != .bookmark(refreshed: false))

        storeA.stopAllActiveScopes()
        #expect(!storeA.hasActiveScopeForTesting(.table))
    }

    @Test("activate fast path skips grants.lock for missing and FDA-only states and invalidates on disk or FDA change")
    func activateFastPathSkipsGrantsLockForMissingAndFDA() throws {
        let f = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }

        let fdaFlag = FlagBox()
        let store = Self.makeStore(directory: f.stateDir, home: f.home, hasFullDiskAccess: { fdaFlag.get() })

        // Populate cache in missing/readable-without-grant state.
        let initial = store.activate(.table)
        #expect(!initial.isUsableForWrites)

        // Hold an independent kernel flock(LOCK_EX) on grants.lock via a separate open file description.
        let lockFD = Darwin.open(store.lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        #expect(lockFD >= 0)
        #expect(flock(lockFD, LOCK_EX | LOCK_NB) == 0)
        defer {
            flock(lockFD, LOCK_UN)
            Darwin.close(lockFD)
        }

        // Cached negative state must return immediately without touching grants.lock.
        let startMissing = Date()
        #expect(store.activate(.table) == initial)
        #expect(Date().timeIntervalSince(startMissing) < 0.5)

        // Release flock, switch FDA on, warm the FDA cache, re-acquire independent flock, and verify fast path skips flock.
        #expect(flock(lockFD, LOCK_UN) == 0)
        fdaFlag.set(true)
        #expect(store.activate(.table) == .fullDiskAccess)
        #expect(flock(lockFD, LOCK_EX | LOCK_NB) == 0)

        let startFDA = Date()
        #expect(store.activate(.table) == .fullDiskAccess)
        #expect(Date().timeIntervalSince(startFDA) < 0.5)

        // Switching FDA off invalidates the cached FDA state; writing a real bookmark also invalidates via lstat/store.
        #expect(flock(lockFD, LOCK_UN) == 0)
        fdaFlag.set(false)
        #expect(store.activate(.table) == initial)
        try store.store(pickedURL: f.tableFile, for: .table)
        #expect(store.activate(.table) == .bookmark(refreshed: false))
    }

    @Test("revokeAll blocks on an independent kernel flock on grants.lock until released")
    func revokeAllBlocksOnIndependentKernelFlock() throws {
        let f = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = Self.makeStore(directory: f.stateDir, home: f.home)
        try store.store(pickedURL: f.tableFile, for: .table)

        // Acquire a separate open file description flock (independent of MechanismLock's in-process NSRecursiveLock).
        let lockFD = Darwin.open(store.lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        #expect(lockFD >= 0)
        #expect(flock(lockFD, LOCK_EX | LOCK_NB) == 0)

        let revokeDone = DispatchSemaphore(value: 0)
        let revokeError = ErrorBox()
        let frozenStore = store
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try frozenStore.revokeAll()
            } catch {
                revokeError.set(error)
            }
            revokeDone.signal()
        }

        // While the independent kernel flock is held, revokeAll must stay blocked.
        #expect(revokeDone.wait(timeout: .now() + .milliseconds(150)) == .timedOut)
        #expect(FileManager.default.fileExists(atPath: store.fileURL.path))

        // Releasing the kernel flock lets revokeAll finish cleanly.
        flock(lockFD, LOCK_UN)
        Darwin.close(lockFD)
        #expect(revokeDone.wait(timeout: .now() + 2) == .success)
        #expect(revokeError.get() == nil)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    @Test("GrantPanel.storePicked refuses to write or activate when shouldStore returns false")
    @MainActor
    func grantPanelStorePickedSkipsStoreWhenShouldStoreIsFalse() throws {
        let f = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = Self.makeStore(directory: f.stateDir, home: f.home)

        #expect(throws: GrantError.cancelled) {
            try GrantPanel.storePicked(url: f.tableFile, for: .table, store: store) { false }
        }
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        #expect(!store.hasBookmark(.table))
        #expect(!store.hasActiveScopeForTesting(.table))

        // When allowed, production storePicked writes the bookmark cleanly.
        let storedURL = try GrantPanel.storePicked(url: f.tableFile, for: .table, store: store) { true }
        #expect(storedURL == f.tableFile)
        #expect(store.hasBookmark(.table))
    }

    @Test("Cold activate and empty-scope stopAllActiveScopes never block on grants.lock")
    func coldActivateAndEmptyStopAllActiveScopesSkipGrantsLock() throws {
        let f = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }

        // Seed a non-stale bookmark in a separate store directory before acquiring an independent flock.
        let seededRoot = f.root.appendingPathComponent("seeded", isDirectory: true)
        try FileManager.default.createDirectory(at: seededRoot, withIntermediateDirectories: true)
        let seededStore = Self.makeStore(directory: seededRoot, home: f.home)
        try seededStore.store(pickedURL: f.tableFile, for: .table)

        let lockFD1 = Darwin.open(Self.makeStore(directory: f.stateDir, home: f.home).lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        let lockFD2 = Darwin.open(seededStore.lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        #expect(lockFD1 >= 0 && lockFD2 >= 0)
        #expect(flock(lockFD1, LOCK_EX | LOCK_NB) == 0)
        #expect(flock(lockFD2, LOCK_EX | LOCK_NB) == 0)
        defer {
            flock(lockFD1, LOCK_UN)
            Darwin.close(lockFD1)
            flock(lockFD2, LOCK_UN)
            Darwin.close(lockFD2)
            seededStore.stopAllActiveScopes()
        }

        // 1. Cold missing lookup (never warmed!) must not block on grants.lock.
        let coldMissingStore = Self.makeStore(directory: f.stateDir, home: f.home, hasFullDiskAccess: { false })
        let startMissing = Date()
        #expect(!coldMissingStore.activate(.table).isUsableForWrites)
        #expect(Date().timeIntervalSince(startMissing) < 0.5)

        // 2. Cold FDA-only lookup on a fresh directory must not block on grants.lock.
        let coldFDAStore = Self.makeStore(directory: f.stateDir, home: f.home, hasFullDiskAccess: { true })
        let startFDA = Date()
        #expect(coldFDAStore.activate(.tracked) == .fullDiskAccess)
        #expect(Date().timeIntervalSince(startFDA) < 0.5)

        // 3. Cold lookup of an existing non-stale bookmark must not block on grants.lock.
        let startSeeded = Date()
        #expect(seededStore.activate(.table) == .bookmark(refreshed: false))
        #expect(Date().timeIntervalSince(startSeeded) < 0.5)

        // 4. stopAllActiveScopes with zero active scopes for a store must not block on grants.lock.
        let startStop = Date()
        coldMissingStore.stopAllActiveScopes()
        #expect(Date().timeIntervalSince(startStop) < 0.5)
    }

    @Test("Transient bookmark resolution failures are not cached indefinitely and recover when the target returns")
    func transientBookmarkResolveFailureIsNotCachedIndefinitely() throws {
        let f = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = Self.makeStore(directory: f.stateDir, home: f.home, hasFullDiskAccess: { false })
        try store.store(pickedURL: f.tableFile, for: .table)

        // Remove the target file while keeping grants.plist and FDA completely unchanged so bookmark resolution fails.
        try FileManager.default.removeItem(at: f.tableFile)
        let failed = store.activate(.table)
        guard case let .needsRegrant(reason) = failed, reason.contains("resolve failed") else {
            Issue.record("expected transient resolve failure while target file is missing, got \(failed)")
            return
        }

        // Recreate the target file at the same path (grants.plist stamp and FDA are identical): next activate must recover.
        try Data("plist".utf8).write(to: f.tableFile)
        let recovered = store.activate(.table)
        #expect(recovered == .bookmark(refreshed: true) || recovered == .bookmark(refreshed: false))
        store.stopAllActiveScopes()
    }

    @Test("Two concurrent cold activations elect one winning scope and balance start/stop counts across revoke")
    func twoConcurrentColdActivationsBalanceSecurityScopesOnRevoke() throws {
        let f = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let baseStore = Self.makeStore(directory: f.stateDir, home: f.home)
        try baseStore.store(pickedURL: f.tableFile, for: .table)

        let starts = CounterBox()
        let stops = CounterBox()
        let bothReady = DispatchSemaphore(value: 0)
        let releaseInstall = DispatchSemaphore(value: 0)

        var instrumented = baseStore
        instrumented.startAccessingScopeForTesting = { url in
            let ok = url.startAccessingSecurityScopedResource()
            if ok { starts.increment() }
            return ok
        }
        instrumented.stopAccessingScopeForTesting = { url in
            url.stopAccessingSecurityScopedResource()
            stops.increment()
        }
        instrumented.onBeforeActiveInstallForTesting = {
            bothReady.signal()
            _ = releaseInstall.wait(timeout: .now() + 2)
        }

        let frozen = instrumented
        let done = DispatchSemaphore(value: 0)
        let results = ResultsBox()
        for _ in 0..<2 {
            DispatchQueue.global(qos: .userInitiated).async {
                let state = frozen.activate(.table)
                results.append(state)
                done.signal()
            }
        }

        // Wait until both threads have resolved and started their security-scoped resources before either installs.
        #expect(bothReady.wait(timeout: .now() + 2) == .success)
        #expect(bothReady.wait(timeout: .now() + 2) == .success)
        releaseInstall.signal()
        releaseInstall.signal()
        #expect(done.wait(timeout: .now() + 2) == .success)
        #expect(done.wait(timeout: .now() + 2) == .success)

        #expect(results.values() == [.bookmark(refreshed: false), .bookmark(refreshed: false)])
        #expect(starts.get() == 2)
        #expect(stops.get() == 1, "losing concurrent activation must immediately stop its scope outside the mutex")
        #expect(baseStore.hasActiveScopeForTesting(.table))

        try baseStore.revokeAll()
        #expect(!baseStore.hasActiveScopeForTesting(.table))
        #expect(stops.get() == starts.get(), "every started security-scoped resource must be stopped after revoke")
    }

    @Test("Cold activation racing revokeAll or lock-free stopAllActiveScopes rejects install via revokeGeneration")
    func coldActivationRacingRevokeOrStopAllRejectsInstallViaRevokeGeneration() throws {
        let f = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let baseStore = Self.makeStore(directory: f.stateDir, home: f.home)
        try baseStore.store(pickedURL: f.tableFile, for: .table)

        let starts = CounterBox()
        let stops = CounterBox()

        // 1. revokeAll runs after bookmark resolution and before cache install.
        var revokeRacer = baseStore
        revokeRacer.startAccessingScopeForTesting = { url in
            let ok = url.startAccessingSecurityScopedResource()
            if ok { starts.increment() }
            return ok
        }
        revokeRacer.stopAccessingScopeForTesting = { url in
            url.stopAccessingSecurityScopedResource()
            stops.increment()
        }
        revokeRacer.onBeforeActiveInstallForTesting = {
            try? baseStore.revokeAll()
        }

        let stateAfterRevoke = revokeRacer.activate(.table)
        #expect(!stateAfterRevoke.isUsableForWrites)
        #expect(!baseStore.hasActiveScopeForTesting(.table))
        #expect(starts.get() == 1)
        #expect(stops.get() == 1)
        #expect(!baseStore.activate(.table).isUsableForWrites)

        // 2. Lock-free stopAllActiveScopes (zero active scopes) also bumps revokeGeneration and rejects install.
        try baseStore.store(pickedURL: f.tableFile, for: .table)
        var stopRacer = baseStore
        stopRacer.startAccessingScopeForTesting = revokeRacer.startAccessingScopeForTesting
        stopRacer.stopAccessingScopeForTesting = revokeRacer.stopAccessingScopeForTesting
        stopRacer.onBeforeActiveInstallForTesting = {
            baseStore.stopAllActiveScopes()
        }

        let stateAfterStop = stopRacer.activate(.table)
        #expect(!stateAfterStop.isUsableForWrites)
        #expect(!baseStore.hasActiveScopeForTesting(.table))
        #expect(stops.get() == starts.get())
    }

    @Test("Stale refresh compares resolved bookmark bytes and never overwrites a concurrent re-pick to the same path")
    func staleRefreshDoesNotOverwriteRepickedBookmarkToSamePath() throws {
        let f = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let baseStore = Self.makeStore(directory: f.stateDir, home: f.home)
        try baseStore.store(pickedURL: f.tableFile, for: .table)
        let originalBytes = try #require(try Self.storedBookmarkBytes(for: .table, in: baseStore))

        let repickedBytesBox = DataBox()
        let repickError = ErrorBox()
        var refreshing = baseStore
        refreshing.forceStaleForTesting = true
        refreshing.onBeforeStaleSaveForTesting = {
            do {
                // Replace the target file at the same path (new inode, like cfprefsd) and store a fresh pick.
                try FileManager.default.removeItem(at: f.tableFile)
                try Data("plist-repicked-version-2".utf8).write(to: f.tableFile)
                try baseStore.store(pickedURL: f.tableFile, for: .table)
                if let latest = try Self.storedBookmarkBytes(for: .table, in: baseStore) {
                    repickedBytesBox.set(latest)
                }
            } catch {
                repickError.set(error)
            }
        }

        let frozen = refreshing
        let done = DispatchSemaphore(value: 0)
        let stateBox = ResultsBox()
        DispatchQueue.global(qos: .userInitiated).async {
            stateBox.append(frozen.activate(.table))
            done.signal()
        }
        #expect(done.wait(timeout: .now() + 2) == .success)
        defer { baseStore.stopAllActiveScopes() }

        #expect(repickError.get() == nil)
        let repickedBytes = try #require(repickedBytesBox.get())
        #expect(repickedBytes != originalBytes, "re-picked bookmark must have distinct bytes from original")
        #expect(stateBox.values() == [.bookmark(refreshed: false)])
        let finalBytes = try #require(try Self.storedBookmarkBytes(for: .table, in: baseStore))
        #expect(finalBytes == repickedBytes, "delayed stale refresh must not overwrite a newer re-picked bookmark")
    }

    @Test("Cold stale activate never blocks on a held grants.lock (off-main and on MainActor) and retries asynchronously")
    func coldStaleActivateDoesNotBlockOnContendedGrantsLock() async throws {
        let f = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }

        // 1. Background-thread cold stale read under an independent kernel flock(LOCK_EX).
        let bgDir = f.root.appendingPathComponent("bg-stale", isDirectory: true)
        try FileManager.default.createDirectory(at: bgDir, withIntermediateDirectories: true)
        let bgAsyncDone = FlagBox()
        var bgStore = Self.makeStore(directory: bgDir, home: f.home)
        try bgStore.store(pickedURL: f.tableFile, for: .table)
        bgStore.forceStaleForTesting = true
        bgStore.onAfterAsyncStaleRefreshForTesting = { bgAsyncDone.set() }

        let bgLockFD = Darwin.open(bgStore.lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        #expect(bgLockFD >= 0)
        #expect(flock(bgLockFD, LOCK_EX | LOCK_NB) == 0)
        var bgLockOpen = true
        defer {
            if bgLockOpen {
                flock(bgLockFD, LOCK_UN)
                Darwin.close(bgLockFD)
            }
            bgStore.stopAllActiveScopes()
        }

        let bgStart = Date()
        let bgState = bgStore.activate(.table)
        #expect(bgState == .bookmark(refreshed: false))
        #expect(Date().timeIntervalSince(bgStart) < 0.5)
        try await Task.sleep(for: .milliseconds(80))
        #expect(!bgAsyncDone.get(), "async stale refresh must remain blocked while independent flock is held")

        flock(bgLockFD, LOCK_UN)
        Darwin.close(bgLockFD)
        bgLockOpen = false
        #expect(await Self.waitUntil(timeout: .seconds(2)) { bgAsyncDone.get() })
        #expect(bgStore.hasBookmark(.table))

        // 2. MainActor cold stale read under an independent kernel flock(LOCK_EX).
        let mainDir = f.root.appendingPathComponent("main-stale", isDirectory: true)
        try FileManager.default.createDirectory(at: mainDir, withIntermediateDirectories: true)
        let mainAsyncDone = FlagBox()
        var mainStore = Self.makeStore(directory: mainDir, home: f.home)
        try mainStore.store(pickedURL: f.tableFile, for: .table)
        mainStore.forceStaleForTesting = true
        mainStore.onAfterAsyncStaleRefreshForTesting = { mainAsyncDone.set() }

        let mainLockFD = Darwin.open(mainStore.lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        #expect(mainLockFD >= 0)
        #expect(flock(mainLockFD, LOCK_EX | LOCK_NB) == 0)
        var mainLockOpen = true
        defer {
            if mainLockOpen {
                flock(mainLockFD, LOCK_UN)
                Darwin.close(mainLockFD)
            }
            mainStore.stopAllActiveScopes()
        }

        let frozenMainStore = mainStore
        let (mainState, elapsed): (GrantState, TimeInterval) = await MainActor.run {
            let start = Date()
            let state = frozenMainStore.activate(.table)
            return (state, Date().timeIntervalSince(start))
        }
        #expect(mainState == .bookmark(refreshed: false))
        #expect(elapsed < 0.5)

        flock(mainLockFD, LOCK_UN)
        Darwin.close(mainLockFD)
        mainLockOpen = false
        #expect(await Self.waitUntil(timeout: .seconds(2)) { mainAsyncDone.get() })
        #expect(mainStore.hasBookmark(.table))
    }

    @Test("Re-pick and reactivate reject a paused older cold activation so the fresh scope always wins with balanced counts")
    func repickAndReactivateRejectPausedOlderColdActivation() throws {
        let f = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let baseStore = Self.makeStore(directory: f.stateDir, home: f.home)
        try baseStore.store(pickedURL: f.tableFile, for: .table)

        let oldStarts = CounterBox()
        let oldStops = CounterBox()
        let freshStarts = CounterBox()
        let freshStops = CounterBox()

        let oldPaused = DispatchSemaphore(value: 0)
        let allowOldInstall = DispatchSemaphore(value: 0)
        let oldDone = DispatchSemaphore(value: 0)
        let oldPausedOnce = FlagBox()

        var oldStore = baseStore
        oldStore.startAccessingScopeForTesting = { url in
            let ok = url.startAccessingSecurityScopedResource()
            if ok { oldStarts.increment() }
            return ok
        }
        oldStore.stopAccessingScopeForTesting = { url in
            url.stopAccessingSecurityScopedResource()
            oldStops.increment()
        }
        oldStore.onBeforeActiveInstallForTesting = {
            if !oldPausedOnce.get() {
                oldPausedOnce.set(true)
                oldPaused.signal()
                _ = allowOldInstall.wait(timeout: .now() + 2)
            }
        }

        // 1. Start a cold activation of the old bookmark and pause right before cache install.
        let frozenOld = oldStore
        DispatchQueue.global(qos: .userInitiated).async {
            _ = frozenOld.activate(.table)
            oldDone.signal()
        }
        #expect(oldPaused.wait(timeout: .now() + 2) == .success)
        #expect(oldStarts.get() == 1)
        #expect(oldStops.get() == 0)

        // 2. Replace the target file (new inode), re-pick, and reactivate; let the paused old activation
        // finish its cache install attempt BEFORE the fresh activation takes the cache mutex.
        try FileManager.default.removeItem(at: f.tableFile)
        try Data("plist-repicked-v2".utf8).write(to: f.tableFile)
        try baseStore.store(pickedURL: f.tableFile, for: .table)

        var freshStore = baseStore
        freshStore.startAccessingScopeForTesting = { url in
            let ok = url.startAccessingSecurityScopedResource()
            if ok { freshStarts.increment() }
            return ok
        }
        freshStore.stopAccessingScopeForTesting = { url in
            url.stopAccessingSecurityScopedResource()
            freshStops.increment()
        }
        let oldWaitedInHook = FlagBox()
        freshStore.onBeforeActiveInstallForTesting = {
            allowOldInstall.signal()
            if oldDone.wait(timeout: .now() + 2) == .success {
                oldWaitedInHook.set(true)
            }
        }

        let reactivated = freshStore.reactivate(.table)
        #expect(reactivated == .bookmark(refreshed: false))
        #expect(oldWaitedInHook.get(), "paused old activation must have run its install check before freshStore installed")

        // Old activation's pre-repick scope must have been rejected by targetRevision and stopped immediately,
        // while the active cache slot belongs to the post-repick revision (and total starts == stops after revoke).
        #expect(baseStore.activeScopeRevisionForTesting(.table) == baseStore.currentTargetRevisionForTesting(.table))
        #expect(baseStore.hasActiveScopeForTesting(.table))
        #expect(oldStops.get() >= 1, "superseded pre-repick scope must be stopped immediately")
        #expect(freshStarts.get() == 1)
        #expect(oldStops.get() + freshStops.get() == oldStarts.get() + freshStarts.get() - 1)

        try baseStore.revokeAll()
        #expect(!baseStore.hasActiveScopeForTesting(.table))
        #expect(oldStops.get() + freshStops.get() == oldStarts.get() + freshStarts.get())
    }

    @Test("A superseded retry carries the original revoke generation and cannot cross stopAllActiveScopes, and double supersession returns transient needsRegrant")
    func supersededRetryCannotCrossStopAllActiveScopesAndDoubleSupersessionReturnsTransientFailure() throws {
        // 1. Re-pick supersedes install; stopAllActiveScopes runs before the superseded retry snapshots.
        //    Retry must see the bumped revoke generation, return missing state without starting a second scope,
        //    and keep starts == stops with no active scope installed.
        do {
            let f = try Self.makeFixture()
            defer { try? FileManager.default.removeItem(at: f.root) }
            let baseStore = Self.makeStore(directory: f.stateDir, home: f.home)
            try baseStore.store(pickedURL: f.tableFile, for: .table)

            let starts = CounterBox()
            let stops = CounterBox()
            let repickedOnce = FlagBox()
            let stoppedOnce = FlagBox()

            var racer = baseStore
            racer.startAccessingScopeForTesting = { url in
                let ok = url.startAccessingSecurityScopedResource()
                if ok { starts.increment() }
                return ok
            }
            racer.stopAccessingScopeForTesting = { url in
                url.stopAccessingSecurityScopedResource()
                stops.increment()
                // Runs right after `.superseded` is chosen and before the retry calls `activateFromDisk`.
                if !stoppedOnce.get() {
                    stoppedOnce.set(true)
                    baseStore.stopAllActiveScopes()
                }
            }
            racer.onBeforeActiveInstallForTesting = {
                if !repickedOnce.get() {
                    repickedOnce.set(true)
                    try? baseStore.store(pickedURL: f.tableFile, for: .table)
                }
            }

            let state = racer.activate(.table)
            #expect(!state.isUsableForWrites)
            #expect(!baseStore.hasActiveScopeForTesting(.table), "superseded retry must not install a scope across stopAllActiveScopes")
            #expect(starts.get() == 1, "superseded retry must abort on carried revoke generation before starting a second scope")
            #expect(stops.get() == 1, "starts and stops must balance")
        }

        // 2. When the superseded retry is itself superseded with no scope active, return transient `.needsRegrant`
        //    (not `missingState`) without caching it as a permanent/missing result.
        do {
            let f = try Self.makeFixture()
            defer { try? FileManager.default.removeItem(at: f.root) }
            let baseStore = Self.makeStore(directory: f.stateDir, home: f.home)
            try baseStore.store(pickedURL: f.tableFile, for: .table)

            let starts = CounterBox()
            let stops = CounterBox()
            let preInstallCalls = CounterBox()

            var racer = baseStore
            racer.startAccessingScopeForTesting = { url in
                let ok = url.startAccessingSecurityScopedResource()
                if ok { starts.increment() }
                return ok
            }
            racer.stopAccessingScopeForTesting = { url in
                url.stopAccessingSecurityScopedResource()
                stops.increment()
            }
            racer.onBeforeActiveInstallForTesting = {
                preInstallCalls.increment()
                // Supersede both the initial attempt and its single retry via re-pick without revoking.
                if preInstallCalls.get() <= 2 {
                    try? baseStore.store(pickedURL: f.tableFile, for: .table)
                }
            }

            let state = racer.activate(.table)
            if case .needsRegrant = state {
                // Expected transient form when a valid bookmark exists but both attempts were superseded.
            } else {
                Issue.record("expected transient .needsRegrant after double supersession, got \(state)")
            }
            #expect(!baseStore.hasActiveScopeForTesting(.table))
            #expect(starts.get() == 2)
            #expect(stops.get() == 2)

            // Transient failure is not cached, so a subsequent activate succeeds immediately.
            let nextState = baseStore.activate(.table)
            defer { baseStore.stopAllActiveScopes() }
            #expect(nextState == .bookmark(refreshed: false))
        }
    }

    private static func waitUntil(timeout: Duration, condition: @Sendable () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }
}

private final class ErrorBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: (any Error)?

    func set(_ error: any Error) { lock.withLock { stored = error } }
    func get() -> (any Error)? { lock.withLock { stored } }
}

private final class FlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func set(_ value: Bool = true) { lock.withLock { flag = value } }
    func get() -> Bool { lock.withLock { flag } }
}

private final class CounterBox: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() { lock.withLock { count += 1 } }
    func get() -> Int { lock.withLock { count } }
}

private final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?

    func set(_ value: Data) { lock.withLock { data = value } }
    func get() -> Data? { lock.withLock { data } }
}

private final class ResultsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [GrantState] = []

    func append(_ state: GrantState) { lock.withLock { states.append(state) } }
    func values() -> [GrantState] { lock.withLock { states } }
}
