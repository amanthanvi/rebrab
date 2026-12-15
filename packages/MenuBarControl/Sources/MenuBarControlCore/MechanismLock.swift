import Darwin
import Foundation

public enum LockError: Error, Equatable, CustomStringConvertible {
    case cannotOpen(path: String, errno: Int32)
    case busy(path: String, waited: TimeInterval)

    public var description: String {
        switch self {
        case .cannotOpen(let path, let code): "cannot open lock \(path) (errno \(code))"
        case .busy(let path, let waited): "another Rebrab process holds \(path) (waited \(String(format: "%.1f", waited)) s)"
        }
    }
}

/// The one exclusive lock every writer of the two system containers and of the journal takes, across
/// processes: the app, the CLI and the restore-on-uninstall process all use the same file. Reentrant within a
/// process, so a store can update the journal while it holds the lock.
public final class MechanismLock: @unchecked Sendable {
    public static let defaultURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Rebrab/mechanism.lock")

    private static let registry = NSLock()
    nonisolated(unsafe) private static var instances: [String: MechanismLock] = [:]

    /// One instance per path, so two stores in a process never deadlock on separate descriptors.
    public static func at(_ url: URL) -> MechanismLock {
        registry.withLock {
            let path = url.standardizedFileURL.path
            if let existing = instances[path] { return existing }
            let lock = MechanismLock(url: url)
            instances[path] = lock
            return lock
        }
    }

    public static var shared: MechanismLock { at(defaultURL) }

    public let url: URL
    private let inProcess = NSRecursiveLock()
    private var depth = 0
    private var descriptor: Int32 = -1
    private var acquired = 0

    private init(url: URL) {
        self.url = url
    }

    /// Runs body holding the lock. Waits up to `timeout` for another process to release it.
    public func withLock<T>(timeout: TimeInterval = 10, _ body: () throws -> T) throws -> T {
        inProcess.lock()
        defer { inProcess.unlock() }
        if depth == 0 {
            try acquire(timeout: timeout)
            acquired += 1
        }
        depth += 1
        defer {
            depth -= 1
            if depth == 0 { release() }
        }
        return try body()
    }

    /// Runs body holding the lock if both the in-process lock and cross-process flock are immediately available.
    /// Returns nil without waiting when either lock is held elsewhere.
    public func tryWithLock<T>(_ body: () throws -> T) throws -> T? {
        guard inProcess.try() else { return nil }
        defer { inProcess.unlock() }
        if depth == 0 {
            guard try tryAcquireNonBlocking() else { return nil }
            acquired += 1
        }
        depth += 1
        defer {
            depth -= 1
            if depth == 0 { release() }
        }
        return try body()
    }

    /// How many times this process has taken the lock (a reentrant take inside a held one doesn't count), for a test that
    /// asserts a path takes it no more often than it should.
    @_spi(Testing) public var acquisitionCount: Int { inProcess.withLock { acquired } }

    /// Whether this process currently holds the lock (for assertions in tests).
    public var isHeldHere: Bool { inProcess.withLock { depth > 0 } }

    private func acquire(timeout: TimeInterval) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw LockError.cannotOpen(path: url.path, errno: errno) }
        let start = Date()
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR, Date().timeIntervalSince(start) < timeout else {
                close(fd)
                throw LockError.busy(path: url.path, waited: Date().timeIntervalSince(start))
            }
            usleep(10_000)
        }
        descriptor = fd
    }

    private func tryAcquireNonBlocking() throws -> Bool {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw LockError.cannotOpen(path: url.path, errno: errno) }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            close(fd)
            if code == EWOULDBLOCK || code == EINTR { return false }
            throw LockError.busy(path: url.path, waited: 0)
        }
        descriptor = fd
        return true
    }

    private func release() {
        guard descriptor >= 0 else { return }
        flock(descriptor, LOCK_UN)
        close(descriptor)
        descriptor = -1
    }
}

/// Which build wrote a journal entry: bundle ID, version and build number of the running bundle.
public enum BuildIdentity {
    public static var current: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let id = info["CFBundleIdentifier"] as? String ?? ProcessInfo.processInfo.processName
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "\(id) \(version) (\(build))"
    }
}

/// Item labels learned while MenuBarAgent's values matched the drawn positions exactly, so a later move of
/// one of several items of the same app can be confirmed from AX alone even when the table has not been
/// renormalized. Key → AX label.
public struct IdentityCache: Codable, Sendable, Equatable {
    public var labels: [String: String] = [:]

    public init() {}

    /// Learns labels from a resolution: exact value matches whose label is unique among the owner's drawn items.
    public mutating func learn(from bar: ResolvedBar) {
        let statusItems = bar.items.filter { $0.item.kind == .statusItem }
        for item in statusItems {
            guard let key = item.key, item.ambiguities.isEmpty, let label = item.item.label, !label.isEmpty,
                  let predicted = item.predictedValue, let value = item.tableValue,
                  abs(predicted - value) <= ItemResolver.tolerance else { continue }
            let siblings = statusItems.filter { $0.item.ownerPID == item.item.ownerPID && $0.item.label == label }
            if siblings.count == 1 { labels[key.rawValue] = label }
        }
    }

    public func label(for key: ItemKey) -> String? { labels[key.rawValue] }

    public static func load(_ url: URL) -> IdentityCache {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(IdentityCache.self, from: $0) } ?? IdentityCache()
    }

    public func save(_ url: URL) throws {
        try AtomicFile.write(try JSONEncoder().encode(self), to: url)
    }
}
