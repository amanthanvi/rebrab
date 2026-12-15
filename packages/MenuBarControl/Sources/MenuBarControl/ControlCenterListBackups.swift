import Foundation
import MenuBarControlCore

/// Copies of Control Center's app list (`trackedApplications`), each taken inside the mechanism lock right
/// before a write that changes the list, as Control Center's own plist value. Files are 0600 in a 0700 folder,
/// named `trackedApplications-<UTC time>-<random>.plist`, and only the newest `keep` of those are kept; any other
/// file in the folder is left alone.
public struct ControlCenterListBackups: Sendable {
    public static let keep = 10
    static let prefix = "trackedApplications-"
    static let suffix = ".plist"

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// The folder inside a controller's state directory.
    public static func directory(in stateDirectory: URL) -> URL {
        stateDirectory.appendingPathComponent("ControlCenterBackups", isDirectory: true)
    }

    /// Writes value and prunes the older copies; returns where it went. Throws when the copy can't be
    /// written, so the caller can refuse a write without one (AppAllowanceStore.backUp).
    @discardableResult
    public func save(_ value: PlistValue, now: Date = Date()) throws -> URL {
        let url = directory.appendingPathComponent("\(Self.prefix)\(Self.stamp(now))-\(UUID().uuidString.prefix(8))\(Self.suffix)")
        try AtomicFile.write(value.encoded(format: .binary), to: url)
        // AtomicFile creates a missing folder as 0700; one made earlier by another route is tightened here.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        prune(keeping: url)
        return url
    }

    /// The copies, newest first: regular files with this type's names only.
    public func list() -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix(Self.prefix) && $0.hasSuffix(Self.suffix) }
            .sorted(by: >)
            .map { directory.appendingPathComponent($0) }
            .filter { url in
                let type = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
                return type == .typeRegular
            }
    }

    /// Removes all but the newest `keep` copies. The one just written is never removed.
    func prune(keeping written: URL) {
        let older = list().filter { $0.lastPathComponent != written.lastPathComponent }
        for url in older.dropFirst(Self.keep - 1) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// UTC to the millisecond, so names sort in time order.
    static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss.SSS'Z'"
        return formatter.string(from: date)
    }
}
