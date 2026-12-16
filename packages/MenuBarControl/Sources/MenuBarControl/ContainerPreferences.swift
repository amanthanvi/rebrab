import CoreFoundation
import Darwin
import Foundation
import MenuBarControlCore

/// A preferences domain stored in another app's group container.
public struct PreferenceContainer: Sendable, Hashable {
    public let domain: String
    public let groupIdentifier: String
    public let homeDirectory: String

    public init(domain: String, groupIdentifier: String, homeDirectory: String = NSHomeDirectory()) {
        self.domain = domain
        self.groupIdentifier = groupIdentifier
        self.homeDirectory = homeDirectory
    }

    /// `TrailingItemPreferredPositions` lives here.
    public static func menuBar(home: String = NSHomeDirectory()) -> PreferenceContainer {
        PreferenceContainer(domain: "com.apple.MenuBar", groupIdentifier: "com.apple.MenuBar", homeDirectory: home)
    }

    /// `trackedApplications` lives here.
    public static func controlCenter(home: String = NSHomeDirectory()) -> PreferenceContainer {
        PreferenceContainer(domain: "group.com.apple.controlcenter", groupIdentifier: "group.com.apple.controlcenter", homeDirectory: home)
    }

    /// The Input menu agent observes a regular user preference in its own domain.
    public static func textInputMenu(home: String = NSHomeDirectory()) -> PreferenceContainer {
        PreferenceContainer(domain: "com.apple.TextInputMenu", groupIdentifier: "", homeDirectory: home)
    }

    var isTextInputMenu: Bool { self == .textInputMenu(home: homeDirectory) }

    public var containerPath: String {
        isTextInputMenu ? homeDirectory : homeDirectory + "/Library/Group Containers/" + groupIdentifier
    }
    public var preferencesDirectory: String { containerPath + "/Library/Preferences" }
    public var plistPath: String { preferencesDirectory + "/\(domain).plist" }
}

public enum PreferenceError: Error, Equatable, CustomStringConvertible {
    /// A private CoreFoundation symbol is missing on this macOS.
    case unsupported(symbol: String)
    /// The container refuses this process: no file grant and no Full Disk Access.
    case accessDenied(path: String)
    case synchronizeFailed(domain: String)
    case conversion(String)

    public var description: String {
        switch self {
        case .unsupported(let symbol): "unsupported on this macOS: \(symbol) is not available"
        case .accessDenied(let path): "no access to \(path): grant the file or give Full Disk Access"
        case .synchronizeFailed(let domain): "cfprefsd did not synchronize \(domain)"
        case .conversion(let detail): "unexpected preference value: \(detail)"
        }
    }
}

/// Reads and writes single keys of a container domain. A seam so the journaled stores can be tested in memory.
public protocol PreferenceStore: Sendable {
    func read(_ key: String, in container: PreferenceContainer) throws -> PlistValue?
    func write(_ value: PlistValue?, forKey key: String, in container: PreferenceContainer) throws
    /// The access check `write` makes before it sets anything, on its own. A refusal here is definitive: nothing
    /// was written, so a caller can undo what it prepared for the write without reading the container back.
    func requireWriteAccess(in container: PreferenceContainer) throws
}

public extension PreferenceStore {
    /// A store without a separate access check refuses, if at all, from `write`.
    func requireWriteAccess(in container: PreferenceContainer) throws {}
}

public enum ContainerAccess: String, Sendable {
    case readable
    case denied
    /// The plist does not exist yet; cfprefsd creates it on first write.
    case missingFile
}

/// The live store, through cfprefsd.
///
/// The position table goes through public CFPreferences calls on the plist's absolute path as the domain
/// (`CFPreferencesCopyValue`, `CFPreferencesSetValue`, `CFPreferencesSynchronize`, all for the current user
/// and any host; a path domain is documented only in defaults(1)): on macOS 27.2.1 a write
/// there moves the item on the live bar as the private container call does (ADR 0014, register). Every other
/// container (trackedApplications) keeps the private container-aware calls, resolved at runtime; the public
/// route is untested there.
public struct ContainerPreferences: PreferenceStore {
    typealias CopyFunction = @convention(c) (CFString, CFString, CFString, CFString, CFString) -> Unmanaged<CFPropertyList>?
    typealias SetFunction = @convention(c) (CFString, CFPropertyList?, CFString, CFString, CFString, CFString) -> Void
    typealias SyncFunction = @convention(c) (CFString, CFString, CFString, CFString) -> DarwinBoolean

    static let copyName = "_CFPreferencesCopyValueWithContainer"
    static let setName = "_CFPreferencesSetValueWithContainer"
    static let syncName = "_CFPreferencesSynchronizeWithContainer"

    /// Symbol addresses (as integers, so they are Sendable), or the first missing name.
    struct Symbols: Sendable {
        let copy: Int
        let set: Int
        let sync: Int
    }

    static let resolved: Result<Symbols, PreferenceError> = {
        guard let handle = dlopen(nil, RTLD_NOW) else { return .failure(.unsupported(symbol: "dlopen")) }
        func address(_ name: String) -> Int? { dlsym(handle, name).map { Int(bitPattern: $0) } }
        guard let copy = address(copyName) else { return .failure(.unsupported(symbol: copyName)) }
        guard let set = address(setName) else { return .failure(.unsupported(symbol: setName)) }
        guard let sync = address(syncName) else { return .failure(.unsupported(symbol: syncName)) }
        return .success(Symbols(copy: copy, set: set, sync: sync))
    }()

    public init() {}

    /// nil when the private calls exist; otherwise why they cannot be used.
    public static var unsupportedReason: PreferenceError? {
        if case .failure(let error) = resolved { error } else { nil }
    }

    /// Why container can't be read or written on this macOS, or nil: the position table needs no private call.
    public static func unsupportedReason(for container: PreferenceContainer) -> PreferenceError? {
        usesPublicPath(container) ? nil : unsupportedReason
    }

    /// Whether container goes through the public calls on its plist's path.
    public static func usesPublicPath(_ container: PreferenceContainer) -> Bool {
        container.isTextInputMenu || container.domain == PreferenceContainer.menuBar(home: container.homeDirectory).domain
    }

    /// The Input menu uses the user domain. The table uses the absolute plist path without its extension.
    static func pathDomain(_ container: PreferenceContainer) -> CFString {
        if container.isTextInputMenu { return container.domain as CFString }
        return (container.preferencesDirectory + "/" + container.domain) as CFString
    }

    /// Whether this process can open the container's plist right now (an active grant or Full Disk Access).
    public static func access(_ container: PreferenceContainer) -> ContainerAccess {
        let fd = open(container.plistPath, O_RDONLY)
        if fd >= 0 { close(fd); return .readable }
        return errno == ENOENT ? .missingFile : .denied
    }

    private func symbols() throws -> Symbols {
        try Self.resolved.get()
    }

    private func requireAccess(_ container: PreferenceContainer) throws {
        // cfprefsd answers a refused read with "no value", so check the file first to tell refusal from absence.
        if Self.access(container) == .denied { throw PreferenceError.accessDenied(path: container.plistPath) }
    }

    public func read(_ key: String, in container: PreferenceContainer) throws -> PlistValue? {
        // The grant is still required: it is the user's consent to Rebrab managing the file (ADR 0014, Permissions).
        try requireAccess(container)
        if Self.usesPublicPath(container) {
            let domain = Self.pathDomain(container)
            // Synchronize first so the read reflects what other processes (MenuBarAgent) wrote since the last read.
            _ = CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            guard let value = CFPreferencesCopyValue(key as CFString, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else { return nil }
            return try Self.convert(value)
        }
        let symbols = try symbols()
        let sync = unsafeBitCast(UnsafeRawPointer(bitPattern: symbols.sync), to: SyncFunction.self)
        let copy = unsafeBitCast(UnsafeRawPointer(bitPattern: symbols.copy), to: CopyFunction.self)
        // Synchronize first so the read reflects what other processes (MenuBarAgent) wrote since the last read.
        _ = sync(container.domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost, container.containerPath as CFString)
        guard let value = copy(key as CFString, container.domain as CFString, kCFPreferencesCurrentUser,
                               kCFPreferencesAnyHost, container.containerPath as CFString)?.takeRetainedValue() else { return nil }
        return try Self.convert(value)
    }

    private static func convert(_ value: CFPropertyList) throws -> PlistValue {
        do {
            return try PlistValue(foundation: value)
        } catch {
            throw PreferenceError.conversion(String(describing: error))
        }
    }

    public func requireWriteAccess(in container: PreferenceContainer) throws {
        try requireAccess(container)
    }

    public func write(_ value: PlistValue?, forKey key: String, in container: PreferenceContainer) throws {
        try requireAccess(container)
        if Self.usesPublicPath(container) {
            let domain = Self.pathDomain(container)
            CFPreferencesSetValue(key as CFString, value.map { $0.foundation as CFPropertyList }, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else {
                throw PreferenceError.synchronizeFailed(domain: container.domain)
            }
            return
        }
        let symbols = try symbols()
        let set = unsafeBitCast(UnsafeRawPointer(bitPattern: symbols.set), to: SetFunction.self)
        let sync = unsafeBitCast(UnsafeRawPointer(bitPattern: symbols.sync), to: SyncFunction.self)
        let object = value.map { $0.foundation as CFPropertyList }
        set(key as CFString, object, container.domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost,
            container.containerPath as CFString)
        guard sync(container.domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost,
                   container.containerPath as CFString).boolValue else {
            throw PreferenceError.synchronizeFailed(domain: container.domain)
        }
    }
}

/// An in-memory store for tests and dry runs.
public final class InMemoryPreferences: PreferenceStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: [String: PlistValue]] = [:]
    /// Called after each read, to simulate another process writing between Rebrab's reads.
    public var afterRead: (@Sendable (InMemoryPreferences, String) -> Void)?
    public private(set) var writeCount = 0

    public init(_ initial: [PreferenceContainer: [String: PlistValue]] = [:]) {
        for (container, entries) in initial { values[container.domain] = entries }
    }

    public func read(_ key: String, in container: PreferenceContainer) throws -> PlistValue? {
        let value = lock.withLock { values[container.domain]?[key] }
        afterRead?(self, key)
        return value
    }

    public func write(_ value: PlistValue?, forKey key: String, in container: PreferenceContainer) throws {
        lock.withLock {
            values[container.domain, default: [:]][key] = value
            writeCount += 1
        }
    }

    /// Reads without calling afterRead, as another process would.
    public func externalRead(_ key: String, in container: PreferenceContainer) -> PlistValue? {
        lock.withLock { values[container.domain]?[key] }
    }

    /// Writes without counting, as another process would.
    public func externalWrite(_ value: PlistValue?, forKey key: String, in container: PreferenceContainer) {
        lock.withLock { values[container.domain, default: [:]][key] = value }
    }
}
