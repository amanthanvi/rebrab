import Darwin
import Foundation
import MenuBarControlCore
import Synchronization

/// Which protected file a grant covers.
public enum GrantTarget: String, Sendable, CaseIterable, Codable {
    /// `com.apple.MenuBar.plist`: the position table (ordering).
    case table
    /// `group.com.apple.controlcenter.plist`: trackedApplications (per-app hiding).
    case tracked

    public func container(home: String = NSHomeDirectory()) -> PreferenceContainer {
        self == .table ? .menuBar(home: home) : .controlCenter(home: home)
    }
}

public enum GrantState: Sendable, Equatable, CustomStringConvertible {
    /// Full Disk Access, verified by opening a file only it opens.
    case fullDiskAccess
    /// No bookmark, but the file opens anyway (a permission this process inherits). That isn't the user's consent:
    /// Rebrab neither reads nor writes the file on it (isUsableForWrites, isReadable's callers check the former).
    case readableWithoutGrant
    /// A stored bookmark resolved and access started. `refreshed` when it was stale and was re-created.
    case bookmark(refreshed: Bool)
    /// No bookmark stored.
    case missing
    /// A bookmark is stored but no longer works; the user has to pick the file again.
    case needsRegrant(String)

    /// Writes need a bookmark or verified Full Disk Access.
    public var isUsableForWrites: Bool {
        switch self {
        case .fullDiskAccess, .bookmark: true
        case .readableWithoutGrant, .missing, .needsRegrant: false
        }
    }

    public var isReadable: Bool { isUsableForWrites || self == .readableWithoutGrant }

    public var description: String {
        switch self {
        case .fullDiskAccess: "full disk access (verified)"
        case .readableWithoutGrant: "no bookmark; file opens without one, which isn't consent"
        case .bookmark(let refreshed): refreshed ? "bookmark (stale, refreshed)" : "bookmark"
        case .missing: "not granted"
        case .needsRegrant(let reason): "needs re-grant (\(reason))"
        }
    }
}

public enum GrantError: Error, Equatable, CustomStringConvertible {
    case wrongFile(expected: String, chosen: String)
    case bookmarkCreation(String)
    case cancelled

    public var description: String {
        switch self {
        case .wrongFile(let expected, let chosen): "chose \(chosen), expected \(expected)"
        case .bookmarkCreation(let reason): "could not create a security-scoped bookmark: \(reason)"
        case .cancelled: "the file picker was cancelled"
        }
    }
}

public enum GrantStoreError: Error, Equatable, CustomStringConvertible {
    case lockFailed(String)
    case unreadable(errno: Int32)
    case malformed(String)
    case unexpectedFileType(String)
    case unlinkFailed(errno: Int32)

    public var description: String {
        switch self {
        case .lockFailed(let reason): "could not lock grants store: \(reason)"
        case .unreadable(let code): "could not read grants store (errno \(code))"
        case .malformed(let reason): "grants store is unreadable: \(reason)"
        case .unexpectedFileType(let kind): "grants store path is a \(kind), not a regular file"
        case .unlinkFailed(let code): "could not remove grants store (errno \(code))"
        }
    }
}

/// App-scoped security-scoped bookmarks for the two protected files, kept in a 0600 plist in Application Support.
///
/// macOS shows no prompt for these containers. Access comes from a user-picked file (NSOpenPanel), kept as a
/// bookmark and re-activated on each launch, or from Full Disk Access.
public struct GrantStore: Sendable {
    private struct ActiveKey: Hashable, Sendable {
        let storePath: String
        let target: GrantTarget
    }

    private struct FileStamp: Equatable, Sendable {
        let exists: Bool
        let dev: dev_t
        let ino: ino_t
        let mode: mode_t
        let size: off_t
        let mtimeSec: Int
        let mtimeNsec: Int
    }

    private struct CachedState: Sendable {
        let state: GrantState
        let fileStamp: FileStamp
        let fda: Bool
    }

    private struct ActiveScope: Sendable {
        let url: URL
        let revision: UInt64
        let stop: @Sendable (URL) -> Void
    }

    private enum SnapshotOutcome {
        case alreadyActive
        case revoked
        case ready(genBefore: UInt64, revBefore: UInt64)
    }

    private enum InstallOutcome {
        case installed
        case alreadyActive
        case superseded
        case revoked
    }

    private enum StaleRefreshOutcome {
        case refreshed
        case superseded
        case revoked
    }

    private struct StateCache: Sendable {
        var active: [ActiveKey: ActiveScope] = [:]
        var nonActive: [ActiveKey: CachedState] = [:]
        var revokeGeneration: [String: UInt64] = [:]
        var targetRevision: [ActiveKey: UInt64] = [:]
    }

    public let fileURL: URL
    public let home: String
    private let fullDiskAccessCheck: (@Sendable () -> Bool)?

    /// Dedicated cross-process lock beside `grants.plist`. Global lock order is
    /// `journal.lock` (optional outer) -> `grants.lock` (middle, reentrant) -> `cache` Mutex (leaf).
    /// `GrantStore` never acquires `journal.lock`.
    public var lockURL: URL {
        fileURL.deletingLastPathComponent().appendingPathComponent("grants.lock")
    }

    /// Test hooks for deterministic stale-refresh, concurrent-install, and FDA fast-path tests.
    package var onBeforeActiveInstallForTesting: (@Sendable () -> Void)?
    package var onBeforeStaleSaveForTesting: (@Sendable () -> Void)?
    package var onAfterAsyncStaleRefreshForTesting: (@Sendable () -> Void)?
    package var forceStaleForTesting = false
    package var hasFullDiskAccessForTesting: (@Sendable () -> Bool)?
    package var startAccessingScopeForTesting: (@Sendable (URL) -> Bool)?
    package var stopAccessingScopeForTesting: (@Sendable (URL) -> Void)?

    package func hasActiveScopeForTesting(_ target: GrantTarget) -> Bool {
        Self.cache.withLock { $0.active[activeKey(target)] != nil }
    }

    package func activeScopeRevisionForTesting(_ target: GrantTarget) -> UInt64? {
        Self.cache.withLock { $0.active[activeKey(target)]?.revision }
    }

    package func currentTargetRevisionForTesting(_ target: GrantTarget) -> UInt64 {
        Self.cache.withLock { $0.targetRevision[activeKey(target)] ?? 0 }
    }

    /// Active security-scoped URLs and non-bookmark state cache, keyed by standardized store path + target.
    private static let cache = Mutex<StateCache>(StateCache())

    private static let maxPlistBytes = 16 * 1024 * 1024

    public init(directory: URL, home: String = NSHomeDirectory(), hasFullDiskAccess: (@Sendable () -> Bool)? = nil) {
        self.fileURL = directory.appendingPathComponent("grants.plist")
        self.home = home
        self.fullDiskAccessCheck = hasFullDiskAccess
    }

    /// Whether this process can read a file only Full Disk Access opens.
    public static var hasFullDiskAccess: Bool {
        let fd = open(NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        if fd >= 0 { close(fd); return true }
        return false
    }

    private func effectiveFullDiskAccess() -> Bool {
        hasFullDiskAccessForTesting?() ?? fullDiskAccessCheck?() ?? Self.hasFullDiskAccess
    }

    private static func fileStamp(at path: String) -> FileStamp? {
        var st = stat()
        if lstat(path, &st) != 0 {
            guard errno == ENOENT else { return nil }
            return FileStamp(exists: false, dev: 0, ino: 0, mode: 0, size: 0, mtimeSec: 0, mtimeNsec: 0)
        }
        return FileStamp(
            exists: true,
            dev: st.st_dev,
            ino: st.st_ino,
            mode: st.st_mode,
            size: st.st_size,
            mtimeSec: st.st_mtimespec.tv_sec,
            mtimeNsec: st.st_mtimespec.tv_nsec
        )
    }

    private func activeKey(_ target: GrantTarget) -> ActiveKey {
        ActiveKey(storePath: fileURL.standardizedFileURL.path, target: target)
    }

    private func withStoreLock<T>(_ body: () throws -> T) throws -> T {
        do {
            return try MechanismLock.at(lockURL).withLock(body)
        } catch let error as LockError {
            throw GrantStoreError.lockFailed(error.description)
        }
    }

    private func tryWithStoreLock<T>(_ body: () throws -> T) throws -> T? {
        do {
            return try MechanismLock.at(lockURL).tryWithLock(body)
        } catch let error as LockError {
            throw GrantStoreError.lockFailed(error.description)
        }
    }

    private func loadBookmarksFromDisk() throws -> [String: Any]? {
        var st = stat()
        if lstat(fileURL.path, &st) != 0 {
            if errno == ENOENT { return nil }
            throw GrantStoreError.unreadable(errno: errno)
        }
        switch st.st_mode & S_IFMT {
        case S_IFDIR:
            throw GrantStoreError.unexpectedFileType("directory")
        case S_IFREG:
            break
        default:
            throw GrantStoreError.unexpectedFileType("non-regular file")
        }

        let fd = open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 {
            if errno == ENOENT { return nil }
            if errno == ELOOP { throw GrantStoreError.unexpectedFileType("symbolic link") }
            throw GrantStoreError.unreadable(errno: errno)
        }
        defer { close(fd) }

        var fst = stat()
        guard fstat(fd, &fst) == 0 else {
            throw GrantStoreError.unreadable(errno: errno)
        }
        switch fst.st_mode & S_IFMT {
        case S_IFDIR:
            throw GrantStoreError.unexpectedFileType("directory")
        case S_IFREG:
            break
        default:
            throw GrantStoreError.unexpectedFileType("non-regular file")
        }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { ptr in
                read(fd, ptr.baseAddress, ptr.count)
            }
            if count > 0 {
                if data.count + count > Self.maxPlistBytes {
                    throw GrantStoreError.malformed("file exceeds maximum supported size")
                }
                data.append(contentsOf: buffer.prefix(count))
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                throw GrantStoreError.unreadable(errno: errno)
            }
        }

        do {
            let parsed = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
            guard let dict = parsed as? [String: Any] else {
                throw GrantStoreError.malformed("root object is not a dictionary")
            }
            return dict
        } catch let error as GrantStoreError {
            throw error
        } catch {
            throw GrantStoreError.malformed((error as NSError).localizedDescription)
        }
    }

    private func saveBookmarksLocked(_ bookmarks: [String: Any]) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: bookmarks, format: .binary, options: 0)
        try AtomicFile.write(data, to: fileURL)
    }

    private func stopActiveLocked(
        _ targets: [GrantTarget],
        bumpRevokeGeneration: Bool = true
    ) {
        let storePath = fileURL.standardizedFileURL.path
        let scopes: [ActiveScope] = Self.cache.withLock { state in
            if bumpRevokeGeneration {
                state.revokeGeneration[storePath, default: 0] &+= 1
            }
            return targets.compactMap { target in
                let key = activeKey(target)
                if !bumpRevokeGeneration {
                    state.targetRevision[key, default: 0] &+= 1
                }
                state.nonActive.removeValue(forKey: key)
                return state.active.removeValue(forKey: key)
            }
        }
        // Release security-scoped resources outside the leaf Mutex closure (while still inside grants.lock).
        for scope in scopes {
            scope.stop(scope.url)
        }
    }

    private func invalidateCachedState(_ targets: [GrantTarget], bumpTargetRevision: Bool = true) {
        Self.cache.withLock { state in
            for target in targets {
                let key = activeKey(target)
                if bumpTargetRevision {
                    state.targetRevision[key, default: 0] &+= 1
                }
                state.nonActive.removeValue(forKey: key)
            }
        }
    }

    public func hasBookmark(_ target: GrantTarget) -> Bool {
        do {
            return try withStoreLock {
                let all = try loadBookmarksFromDisk()
                return (all?[target.rawValue] as? Data) != nil
            }
        } catch {
            return false
        }
    }

    /// Makes the target's file accessible to this process if a grant allows it, and says how. A stored
    /// bookmark wins; then verified Full Disk Access; a file that merely opens is reported as such, which isn't
    /// consent to read or write it.
    ///
    /// Both cold and warm reads stay lock-free against `grants.lock` (relying on atomic plist replacement and
    /// `O_NOFOLLOW` descriptor reads); `grants.lock` is taken only when writing back a refreshed stale bookmark.
    @discardableResult
    public func activate(_ target: GrantTarget) -> GrantState {
        let key = activeKey(target)
        if Self.cache.withLock({ $0.active[key] != nil }) { return .bookmark(refreshed: false) }
        let currentFDA = effectiveFullDiskAccess()
        if let currentStamp = Self.fileStamp(at: fileURL.path),
           let cached = Self.cache.withLock({ $0.nonActive[key] }),
           cached.fileStamp == currentStamp,
           cached.fda == currentFDA
        {
            return cached.state
        }
        return activateFromDisk(target)
    }

    private func activateFromDisk(
        _ target: GrantTarget,
        allowSupersededRetry: Bool = true,
        requiredRevokeGeneration: UInt64? = nil
    ) -> GrantState {
        let key = activeKey(target)
        let storePath = fileURL.standardizedFileURL.path
        let snapshotOutcome: SnapshotOutcome = Self.cache.withLock { state in
            let currentGen = state.revokeGeneration[storePath] ?? 0
            if let requiredRevokeGeneration, currentGen != requiredRevokeGeneration {
                return .revoked
            }
            guard state.active[key] == nil else { return .alreadyActive }
            return .ready(genBefore: currentGen, revBefore: state.targetRevision[key] ?? 0)
        }
        let snapshot: (genBefore: UInt64, revBefore: UInt64)
        switch snapshotOutcome {
        case .alreadyActive:
            return .bookmark(refreshed: false)
        case .revoked:
            return missingState(fda: effectiveFullDiskAccess(), container: target.container(home: home))
        case let .ready(genBefore, revBefore):
            snapshot = (genBefore, revBefore)
        }

        let fda = effectiveFullDiskAccess()
        let stamp = Self.fileStamp(at: fileURL.path)
        let container = target.container(home: home)
        func cacheAndReturn(_ result: GrantState) -> GrantState {
            if let stamp {
                Self.cache.withLock { state in
                    guard (state.targetRevision[key] ?? 0) == snapshot.revBefore else { return }
                    state.nonActive[key] = CachedState(state: result, fileStamp: stamp, fda: fda)
                }
            }
            return result
        }
        func permanentFailure(_ reason: String) -> GrantState {
            cacheAndReturn(fda ? .fullDiskAccess : .needsRegrant(reason))
        }
        func transientFailure(_ reason: String) -> GrantState {
            Self.cache.withLock { _ = $0.nonActive.removeValue(forKey: key) }
            return fda ? .fullDiskAccess : .needsRegrant(reason)
        }

        if let stamp, !stamp.exists {
            return cacheAndReturn(missingState(fda: fda, container: container))
        }

        let allLoaded: [String: Any]?
        do {
            allLoaded = try loadBookmarksFromDisk()
        } catch let error as GrantStoreError {
            switch error {
            case .malformed, .unexpectedFileType:
                return permanentFailure(error.description)
            case .unreadable, .lockFailed, .unlinkFailed:
                return transientFailure(error.description)
            }
        } catch {
            return transientFailure("\(error)")
        }

        guard let rawValue = allLoaded?[target.rawValue] else {
            return cacheAndReturn(missingState(fda: fda, container: container))
        }
        guard let data = rawValue as? Data else {
            return permanentFailure("bookmark entry for \(target.rawValue) has unexpected type")
        }
        return resolveAndActivateBookmark(
            data: data,
            target: target,
            key: key,
            storePath: storePath,
            genBefore: snapshot.genBefore,
            revBefore: snapshot.revBefore,
            allowSupersededRetry: allowSupersededRetry,
            fda: fda,
            container: container,
            permanentFailure: permanentFailure,
            transientFailure: transientFailure
        )
    }

    private func missingState(fda: Bool, container: PreferenceContainer) -> GrantState {
        if fda { return .fullDiskAccess }
        return ContainerPreferences.access(container) == .readable ? .readableWithoutGrant : .missing
    }

    private func resolveAndActivateBookmark(
        data: Data,
        target: GrantTarget,
        key: ActiveKey,
        storePath: String,
        genBefore: UInt64,
        revBefore: UInt64,
        allowSupersededRetry: Bool,
        fda: Bool,
        container: PreferenceContainer,
        permanentFailure: (String) -> GrantState,
        transientFailure: (String) -> GrantState
    ) -> GrantState {
        var stale = false
        let url: URL
        do {
            url = try URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
        } catch {
            return transientFailure("resolve failed: \((error as NSError).localizedDescription)")
        }
        guard Self.samePath(url.path, container.plistPath) else {
            return transientFailure("bookmark points at \(url.path)")
        }
        let stopScope: @Sendable (URL) -> Void = stopAccessingScopeForTesting ?? { $0.stopAccessingSecurityScopedResource() }
        let started = startAccessingScopeForTesting?(url) ?? url.startAccessingSecurityScopedResource()
        guard started else {
            return transientFailure("access refused")
        }
        onBeforeActiveInstallForTesting?()
        let installOutcome: InstallOutcome = Self.cache.withLock { state in
            guard (state.revokeGeneration[storePath] ?? 0) == genBefore else { return .revoked }
            guard (state.targetRevision[key] ?? 0) == revBefore else { return .superseded }
            guard state.active[key] == nil else { return .alreadyActive }
            state.active[key] = ActiveScope(url: url, revision: revBefore, stop: stopScope)
            state.nonActive.removeValue(forKey: key)
            return .installed
        }
        switch installOutcome {
        case .installed:
            break
        case .alreadyActive:
            stopScope(url)
            return .bookmark(refreshed: false)
        case .superseded:
            stopScope(url)
            if Self.cache.withLock({ $0.active[key] != nil }) {
                return .bookmark(refreshed: false)
            }
            if allowSupersededRetry {
                return activateFromDisk(
                    target,
                    allowSupersededRetry: false,
                    requiredRevokeGeneration: genBefore
                )
            }
            return transientFailure("bookmark superseded during activation")
        case .revoked:
            stopScope(url)
            return missingState(fda: fda, container: container)
        }
        if stale || forceStaleForTesting {
            return refreshStaleBookmark(url: url, resolvedData: data, target: target, fda: fda, container: container)
        }
        return .bookmark(refreshed: false)
    }

    private func writeRefreshedBookmarkLocked(
        fresh: Data,
        resolvedData: Data,
        target: GrantTarget
    ) throws -> StaleRefreshOutcome {
        onBeforeStaleSaveForTesting?()
        guard var current = try loadBookmarksFromDisk(),
              let storedData = current[target.rawValue] as? Data else {
            stopActiveLocked([target], bumpRevokeGeneration: false)
            return .revoked
        }
        // Only overwrite if disk still holds the exact bookmark bytes we resolved; a concurrent
        // re-pick to the same path writes newer bytes that a delayed stale refresh must not clobber.
        guard storedData == resolvedData else {
            return .superseded
        }
        current[target.rawValue] = fresh
        try saveBookmarksLocked(current)
        return .refreshed
    }

    private func refreshStaleBookmark(
        url: URL,
        resolvedData: Data,
        target: GrantTarget,
        fda: Bool,
        container: PreferenceContainer
    ) -> GrantState {
        // Never wait on grants.lock or build refreshed bookmark data on the main actor.
        if Thread.isMainThread {
            scheduleAsyncStaleRefresh(url: url, resolvedData: resolvedData, target: target)
            return .bookmark(refreshed: false)
        }
        guard let fresh = try? url.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) else {
            return .bookmark(refreshed: false)
        }
        do {
            if let outcome = try tryWithStoreLock({
                try writeRefreshedBookmarkLocked(fresh: fresh, resolvedData: resolvedData, target: target)
            }) {
                switch outcome {
                case .refreshed:
                    return .bookmark(refreshed: true)
                case .superseded:
                    return .bookmark(refreshed: false)
                case .revoked:
                    return missingState(fda: fda, container: container)
                }
            }
            // grants.lock is contended: return the active scope immediately and retry write-back off-caller.
            scheduleAsyncStaleRefresh(url: url, resolvedData: resolvedData, target: target, prebuiltFresh: fresh)
            return .bookmark(refreshed: false)
        } catch {
            return .bookmark(refreshed: false)
        }
    }

    private func scheduleAsyncStaleRefresh(
        url: URL,
        resolvedData: Data,
        target: GrantTarget,
        prebuiltFresh: Data? = nil
    ) {
        let store = self
        DispatchQueue.global(qos: .utility).async {
            let fresh = prebuiltFresh ?? (try? url.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            ))
            if let fresh {
                _ = try? store.withStoreLock {
                    try store.writeRefreshedBookmarkLocked(fresh: fresh, resolvedData: resolvedData, target: target)
                }
            }
            store.onAfterAsyncStaleRefreshForTesting?()
        }
    }

    /// Stops this process's access and resolves the bookmark again: for a long-lived process whose access
    /// lapsed (cfprefsd replaces the plist on every write, which makes bookmarks stale).
    @discardableResult
    public func reactivate(_ target: GrantTarget) -> GrantState {
        do {
            return try withStoreLock {
                stopActiveLocked([target], bumpRevokeGeneration: false)
                return activateFromDisk(target)
            }
        } catch {
            return effectiveFullDiskAccess() ? .fullDiskAccess : .needsRegrant("\(error)")
        }
    }

    /// Stores a bookmark for a file the user picked. The pick itself is what grants access.
    public func store(pickedURL url: URL, for target: GrantTarget) throws {
        let expected = target.container(home: home).plistPath
        guard Self.samePath(url.path, expected) else { throw GrantError.wrongFile(expected: expected, chosen: url.path) }
        let data: Data
        do {
            data = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        } catch {
            throw GrantError.bookmarkCreation((error as NSError).localizedDescription)
        }
        try withStoreLock {
            var all = try loadBookmarksFromDisk() ?? [:]
            all[target.rawValue] = data
            try saveBookmarksLocked(all)
            invalidateCachedState([target])
        }
    }

    /// Stops access and deletes the stored bookmark. Returns whether one was stored.
    @discardableResult
    public func revoke(_ target: GrantTarget) throws -> Bool {
        try revokeTargets([target])
    }

    /// Stops access and deletes every known target bookmark in this build's store, preserving unknown keys.
    public func revokeAll() throws {
        _ = try revokeTargets(GrantTarget.allCases)
    }

    /// Stops every active security-scoped resource handle held by this process for this store without touching disk.
    /// Avoids taking `grants.lock` when this process holds no active scopes for this store (e.g., Settings child).
    public func stopAllActiveScopes() {
        let storePath = fileURL.standardizedFileURL.path
        let hasActive: Bool = Self.cache.withLock { state in
            let anyActive = GrantTarget.allCases.contains { state.active[activeKey($0)] != nil }
            if !anyActive {
                state.revokeGeneration[storePath, default: 0] &+= 1
                for target in GrantTarget.allCases {
                    state.nonActive.removeValue(forKey: activeKey(target))
                }
            }
            return anyActive
        }
        guard hasActive else { return }
        if (try? withStoreLock { stopActiveLocked(GrantTarget.allCases) }) == nil {
            stopActiveLocked(GrantTarget.allCases)
        }
    }

    private func revokeTargets(_ targets: [GrantTarget]) throws -> Bool {
        try withStoreLock {
            guard var all = try loadBookmarksFromDisk() else {
                stopActiveLocked(targets)
                return false
            }
            var existed = false
            for target in targets where all.removeValue(forKey: target.rawValue) != nil {
                existed = true
            }
            if all.isEmpty {
                if Darwin.unlink(fileURL.path) != 0, errno != ENOENT {
                    throw GrantStoreError.unlinkFailed(errno: errno)
                }
            } else {
                try saveBookmarksLocked(all)
            }
            stopActiveLocked(targets)
            return existed
        }
    }

    static func samePath(_ lhs: String, _ rhs: String) -> Bool {
        func normal(_ path: String) -> String { ((path as NSString).resolvingSymlinksInPath as NSString).standardizingPath }
        return normal(lhs) == normal(rhs)
    }
}
