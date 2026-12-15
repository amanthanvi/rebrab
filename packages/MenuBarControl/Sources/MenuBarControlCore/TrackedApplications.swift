import Foundation

/// Control Center's `trackedApplications` (container `group.com.apple.controlcenter`): the list behind
/// System Settings › Menu Bar › Allow in the Menu Bar.
///
/// Stored as Data holding a binary plist: an array alternating key and value. A key names an app, e.g.
/// `{bundle: {_0: "com.example.app"}}`; a value is a dictionary with `location`, `menuItemLocations` and
/// `isAllowed`. Every pair, key, field and nested value Rebrab does not change is kept as read, including
/// shapes this codec does not know.
public struct TrackedApplications: Sendable, Equatable {
    public static let preferenceKey = "trackedApplications"
    public static let allowedField = "isAllowed"

    public struct Pair: Sendable, Equatable {
        public var key: PlistValue
        public var value: PlistValue

        public init(key: PlistValue, value: PlistValue) {
            self.key = key
            self.value = value
        }

        /// The bundle ID of a `{bundle: {_0: id}}` key; nil for other key shapes.
        public var bundleID: String? {
            key.dictionaryValue?["bundle"]?.dictionaryValue?["_0"]?.stringValue
        }

        public var isAllowed: Bool? {
            value.dictionaryValue?[TrackedApplications.allowedField]?.boolValue
        }
    }

    public enum CodecError: Error, Equatable, CustomStringConvertible {
        case notAnArray
        case oddLength(Int)
        case notTracked(String)
        case malformedValue(String)

        public var description: String {
            switch self {
            case .notAnArray: "trackedApplications is not an array"
            case .oddLength(let count): "trackedApplications has an odd number of elements (\(count))"
            case .notTracked(let id): "\(id) is not in trackedApplications; it appears there after the app has shown a menu bar item"
            case .malformedValue(let id): "the trackedApplications value for \(id) is not a dictionary"
            }
        }
    }

    /// Whether the stored value was wrapped in Data (the observed shape) or stored as a bare array.
    public var isWrapped: Bool
    public var pairs: [Pair]

    public init(pairs: [Pair], isWrapped: Bool = true) {
        self.pairs = pairs
        self.isWrapped = isWrapped
    }

    /// Decodes the preference value as read from the container. nil (absent) is an empty list.
    public init(plist: PlistValue?) throws {
        guard let plist else { self.init(pairs: []); return }
        let list: PlistValue
        let wrapped: Bool
        if case .data(let data) = plist {
            list = try PlistValue.decode(propertyList: data)
            wrapped = true
        } else {
            list = plist
            wrapped = false
        }
        guard case .array(let elements) = list else { throw CodecError.notAnArray }
        guard elements.count.isMultiple(of: 2) else { throw CodecError.oddLength(elements.count) }
        let pairs = stride(from: 0, to: elements.count, by: 2).map { Pair(key: elements[$0], value: elements[$0 + 1]) }
        self.init(pairs: pairs, isWrapped: wrapped)
    }

    /// The preference value to write, in the same shape it was read.
    public func plist() throws -> PlistValue {
        let list = PlistValue.array(pairs.flatMap { [$0.key, $0.value] })
        return isWrapped ? .data(try list.encoded(format: .binary)) : list
    }

    public var bundleIDs: [String] { pairs.compactMap(\.bundleID) }

    /// isAllowed for the app, nil when the app is not tracked. With several pairs for one app, false wins.
    public func isAllowed(bundleID: String) -> Bool? {
        let values = pairs.filter { $0.bundleID == bundleID }.map { $0.isAllowed ?? true }
        return values.isEmpty ? nil : !values.contains(false)
    }

    /// Sets isAllowed on every pair for the app and returns the previous value. Changes nothing else.
    @discardableResult
    public mutating func setAllowed(_ allowed: Bool, bundleID: String) throws -> Bool {
        let indexes = pairs.indices.filter { pairs[$0].bundleID == bundleID }
        guard !indexes.isEmpty else { throw CodecError.notTracked(bundleID) }
        guard indexes.allSatisfy({ pairs[$0].value.dictionaryValue != nil }) else { throw CodecError.malformedValue(bundleID) }
        let previous = isAllowed(bundleID: bundleID) ?? true
        for index in indexes {
            var fields = pairs[index].value.dictionaryValue!
            fields[Self.allowedField] = .bool(allowed)
            pairs[index].value = .dictionary(fields)
        }
        return previous
    }
}

public extension TrackedApplications {
    /// Whether going from self to `updated` only switches apps on: the same pairs in the same order and shape,
    /// and every pair that differs differs only in isAllowed, which it sets to true. A write like that is a
    /// restore (or a reveal) and can't hide anything.
    func onlySwitchesOn(to updated: TrackedApplications) -> Bool {
        guard isWrapped == updated.isWrapped, pairs.count == updated.pairs.count else { return false }
        return zip(pairs, updated.pairs).allSatisfy { before, after in
            guard before.key == after.key else { return false }
            guard before.value != after.value else { return true }
            guard after.isAllowed == true, var was = before.value.dictionaryValue, var now = after.value.dictionaryValue else { return false }
            was[Self.allowedField] = nil
            now[Self.allowedField] = nil
            return was == now
        }
    }
}
