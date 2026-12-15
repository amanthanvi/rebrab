import Foundation

/// MenuBarAgent's name for one menu bar item, as used in `TrailingItemPreferredPositions`.
///
/// - `status:<location>::<autosaveName>` for another app's NSStatusItem. `<location>` is the bundle ID when the
///   app runs from /Applications, otherwise the executable name. Unnamed items are `Item-0`, `Item-1`, … in
///   creation order, so their names are positional and can change when the app creates items in another order.
/// - `module:<name>` for MenuBarAgent's own (Apple) items, e.g. `module:Clock`, `module:BentoBox-0`.
public enum ItemKey: Hashable, Sendable, Comparable, CustomStringConvertible {
    case status(location: String, name: String)
    case module(String)
    /// A key of a shape this package does not know. Kept verbatim and never written.
    case other(String)

    public static let statusPrefix = "status:"
    public static let modulePrefix = "module:"
    public static let separator = "::"

    public static let clock = ItemKey.module("Clock")
    /// Control Center's internal name is BentoBox.
    public static let controlCenterPrefix = "BentoBox"

    public init(_ raw: String) {
        if raw.hasPrefix(Self.statusPrefix) {
            let rest = raw.dropFirst(Self.statusPrefix.count)
            if let range = rest.range(of: Self.separator), range.lowerBound != rest.startIndex {
                self = .status(location: String(rest[..<range.lowerBound]), name: String(rest[range.upperBound...]))
                return
            }
            self = .other(raw)
        } else if raw.hasPrefix(Self.modulePrefix), raw.count > Self.modulePrefix.count {
            self = .module(String(raw.dropFirst(Self.modulePrefix.count)))
        } else {
            self = .other(raw)
        }
    }

    public var rawValue: String {
        switch self {
        case .status(let location, let name): Self.statusPrefix + location + Self.separator + name
        case .module(let name): Self.modulePrefix + name
        case .other(let raw): raw
        }
    }

    public var description: String { rawValue }

    public static func < (lhs: ItemKey, rhs: ItemKey) -> Bool { lhs.rawValue < rhs.rawValue }

    public var location: String? {
        if case .status(let location, _) = self { location } else { nil }
    }

    public var isModule: Bool {
        if case .module = self { true } else { false }
    }

    public var isClock: Bool { self == .clock }

    public var isControlCenter: Bool {
        if case .module(let name) = self { name == Self.controlCenterPrefix || name.hasPrefix(Self.controlCenterPrefix + "-") } else { false }
    }

    /// The Clock and Control Center cannot be moved; nothing may be placed to their right.
    public var isPinned: Bool { isClock || isControlCenter }

    /// For `Item-N` keys, N. These names are positional (creation order), not stable identities.
    public var unnamedIndex: Int? {
        guard case .status(_, let name) = self, name.hasPrefix("Item-") else { return nil }
        return Int(name.dropFirst("Item-".count))
    }

    public var isPositionallyNamed: Bool { unnamedIndex != nil }

    /// Extracts `<location>` from a raw `status:<location>::<name>` key without allocating `<name>`.
    static func statusLocation(of raw: String) -> String? {
        guard raw.hasPrefix(Self.statusPrefix) else { return nil }
        let rest = raw.dropFirst(Self.statusPrefix.count)
        guard let range = rest.range(of: Self.separator), range.lowerBound != rest.startIndex else { return nil }
        return String(rest[..<range.lowerBound])
    }

    /// Some executable names do not round-trip as locations. A final colon becomes part
    /// of the delimiter and a leading combining mark can attach to the prefix itself.
    static func statusPrefix(for location: String) -> String? {
        let prefix = statusPrefix + location + separator
        return statusLocation(of: prefix) == location ? prefix : nil
    }

    /// Whether a raw key is a `status:<location>::Item-<N>` positional key for `location`.
    static func isPositionalRawKey(_ raw: String, prefix: String) -> Bool {
        guard raw.hasPrefix(prefix) else { return false }
        let name = raw.dropFirst(prefix.count)
        guard name.hasPrefix("Item-") else { return false }
        return Int(name.dropFirst("Item-".count)) != nil
    }
}

/// How MenuBarAgent chooses the `<location>` part of a status-item key.
public enum ItemLocation {
    private static let applicationsPrefix = "/Applications/"
    private static let privatePrefix = "/private/"

    /// The location MenuBarAgent is expected to use, first, then any alternative worth trying.
    ///
    /// The documented rule: bundle ID when the app's bundle lives under /Applications, otherwise the
    /// executable name. Observed exceptions exist (helpers inside an /Applications bundle are keyed by executable
    /// name), so the other form is offered as a second candidate.
    public static func candidates(bundleID: String?, bundlePath: String?, executableName: String?) -> [String] {
        var out: [String] = []
        let inApplications = bundlePath.map(isUnderApplications) ?? false
        if inApplications, let bundleID, !bundleID.isEmpty { out.append(bundleID) }
        if let executableName, !executableName.isEmpty, !out.contains(executableName) { out.append(executableName) }
        if !inApplications, let bundleID, !bundleID.isEmpty, !out.contains(bundleID) { out.append(bundleID) }
        return out
    }

    public static func isUnderApplications(_ path: String) -> Bool {
        // Fast path for already-canonical absolute paths: avoids NSString bridging and filesystem lookups.
        let bytes = path.utf8
        if bytes.first == UInt8(ascii: "/"), !path.hasPrefix(privatePrefix), !containsPathNormalizationSyntax(bytes) {
            return path.hasPrefix(applicationsPrefix) && bytes.count > applicationsPrefix.utf8.count
        }
        let standardized = (path as NSString).standardizingPath
        return standardized.hasPrefix(applicationsPrefix)
    }

    /// True when the path contains `//` or `/.` (`.` or `..` segments or hidden entries), requiring NSString standardization.
    private static func containsPathNormalizationSyntax(_ bytes: String.UTF8View) -> Bool {
        var previousWasSlash = false
        for byte in bytes {
            if previousWasSlash && (byte == UInt8(ascii: "/") || byte == UInt8(ascii: ".")) {
                return true
            }
            previousWasSlash = (byte == UInt8(ascii: "/"))
        }
        return false
    }
}
