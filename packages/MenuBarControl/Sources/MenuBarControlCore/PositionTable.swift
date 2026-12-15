import Foundation

/// `TrailingItemPreferredPositions`: item key → points from the trailing edge of the bar (Clock = 0).
///
/// A larger value is further left. After each layout MenuBarAgent rewrites the value of every item it drew
/// to that item's real distance (the sum of the widths of the items to its right); values of items not on
/// the bar are left as they are.
///
/// The table keeps every entry exactly as read, so writing it back changes only the entries a plan names.
public struct PositionTable: Sendable, Equatable {
    public static let preferenceKey = "TrailingItemPreferredPositions"

    public private(set) var raw: [String: PlistValue]

    /// Nonfinite distances invalidate comparisons. At 2^52 we lose half-point precision.
    /// Preserve the raw table for recovery. Dropping just the bad entry could give a stale
    /// sibling an exact match by rank.
    let hasUsablePositions: Bool

    public init(raw: [String: PlistValue] = [:]) {
        self.raw = raw
        hasUsablePositions = raw.values.allSatisfy { value in
            guard let distance = value.number else { return true }
            return abs(distance) < 0x1p52
        }
    }

    public enum FormatError: Error, Equatable, CustomStringConvertible {
        case notADictionary
        public var description: String { "TrailingItemPreferredPositions is not a dictionary" }
    }

    /// nil (no value stored) is an empty table.
    public init(plist: PlistValue?) throws {
        guard let plist else { self.init(); return }
        guard let dictionary = plist.dictionaryValue else { throw FormatError.notADictionary }
        self.init(raw: dictionary)
    }

    public var plist: PlistValue { .dictionary(raw) }

    public subscript(key: ItemKey) -> Double? {
        guard hasUsablePositions, let value = raw[key.rawValue]?.number else { return nil }
        if case .status(let location, _) = key, ItemKey.statusPrefix(for: location) == nil { return nil }
        return value
    }

    public var keys: [ItemKey] { raw.keys.map(ItemKey.init) }

    /// Numeric entries, left to right (largest value first). Ties are broken by key so the order is stable.
    public var leftToRight: [(key: ItemKey, value: Double)] {
        guard hasUsablePositions else { return [] }
        return raw.compactMap { key, value in value.number.map { (ItemKey(key), $0) } }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
    }

    /// Nothing may be placed at or below this value: the larger of the Clock's and Control Center's values.
    public var floor: Double {
        guard hasUsablePositions else { return 0 }
        var highest = 0.0
        for (rawKey, value) in raw where rawKey.hasPrefix(ItemKey.modulePrefix) {
            guard ItemKey(rawKey).isPinned, let number = value.number, number > highest else { continue }
            highest = number
        }
        return highest
    }

    /// Whether the table contains any `status:<location>::<name>` key without allocating all parsed keys.
    public func hasStatusKey(at location: String) -> Bool {
        guard let prefix = ItemKey.statusPrefix(for: location) else { return false }
        return raw.keys.contains { $0.hasPrefix(prefix) }
    }

    /// How many `status:<location>::<name>` keys exist in the table without allocating all parsed keys.
    public func statusKeyCount(at location: String) -> Int {
        guard let prefix = ItemKey.statusPrefix(for: location) else { return 0 }
        return raw.keys.count { $0.hasPrefix(prefix) }
    }

    /// How many positional (`Item-N`) keys exist at `location` without allocating all parsed keys.
    public func positionalKeyCount(at location: String) -> Int {
        guard let prefix = ItemKey.statusPrefix(for: location) else { return 0 }
        return raw.keys.count { ItemKey.isPositionalRawKey($0, prefix: prefix) }
    }

    var hasControlCenter: Bool {
        raw.keys.contains { $0.hasPrefix(ItemKey.modulePrefix) && ItemKey($0).isControlCenter }
    }

    /// Numeric entries for `location`, sorted left to right (same order as `leftToRight.filter { $0.key.location == location }`).
    func entries(forLocation location: String) -> [(key: ItemKey, value: Double)] {
        guard hasUsablePositions, let prefix = ItemKey.statusPrefix(for: location) else { return [] }
        var matched: [(key: ItemKey, value: Double)] = []
        for (rawKey, value) in raw where rawKey.hasPrefix(prefix) {
            guard let number = value.number else { continue }
            let name = String(rawKey.dropFirst(prefix.count))
            matched.append((.status(location: location, name: name), number))
        }
        matched.sort { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        return matched
    }

    public func applying(_ changes: [PositionChange]) -> PositionTable {
        var updated = raw
        for change in changes {
            updated[change.key.rawValue] = change.to.map(PlistValue.real)
        }
        return PositionTable(raw: updated)
    }

    /// Keys whose stored value differs between two tables (added, removed or changed), ignoring `excluding`.
    public func changedKeys(comparedTo other: PositionTable, excluding: Set<ItemKey> = []) -> Set<ItemKey> {
        let all = Set(raw.keys).union(other.raw.keys)
        return Set(all.filter { raw[$0] != other.raw[$0] }.map(ItemKey.init)).subtracting(excluding)
    }

    /// Whether both tables hold the same keys in the same left-to-right order, ignoring `excluding`.
    /// MenuBarAgent normalizes values after every layout, so ranks, not values, say whether anything moved.
    public func hasSameRanks(as other: PositionTable, excluding: Set<ItemKey> = []) -> Bool {
        let mine = leftToRight.map(\.key).filter { !excluding.contains($0) }
        let theirs = other.leftToRight.map(\.key).filter { !excluding.contains($0) }
        return mine == theirs
    }

    /// The keys immediately left and right of `key` among `scope` (all entries when nil).
    public func neighbours(of key: ItemKey, among scope: Set<ItemKey>? = nil) -> (left: ItemKey?, right: ItemKey?)? {
        let order = leftToRight.map(\.key).filter { $0 == key || (scope?.contains($0) ?? true) }
        guard let index = order.firstIndex(of: key) else { return nil }
        return (index > 0 ? order[index - 1] : nil, index + 1 < order.count ? order[index + 1] : nil)
    }

    /// Whether `key` still sits between `left` and `right` (either may be nil for an end of the bar).
    /// A neighbour that is no longer in the table cannot be checked, so the rank counts as changed.
    public func holdsRank(of key: ItemKey, left: ItemKey?, right: ItemKey?) -> Bool {
        guard let value = self[key] else { return false }
        if let left { guard let leftValue = self[left], leftValue > value else { return false } }
        if let right { guard let rightValue = self[right], rightValue < value else { return false } }
        return true
    }
}

/// One entry change. `to == nil` removes the entry.
public struct PositionChange: Sendable, Hashable, CustomStringConvertible {
    public var key: ItemKey
    public var from: Double?
    public var to: Double?

    public init(key: ItemKey, from: Double?, to: Double?) {
        self.key = key
        self.from = from
        self.to = to
    }

    public var description: String {
        "\(key): \(from.map { String(format: "%g", $0) } ?? "absent") → \(to.map { String(format: "%g", $0) } ?? "absent")"
    }

    /// Rebrab writes only non-negative whole numbers.
    public var isWritable: Bool {
        guard let to else { return true }
        return to >= 0 && to == to.rounded() && to.isFinite
    }
}

public enum Placement: String, Sendable, CaseIterable {
    /// To the left of the anchor (further from the trailing edge, larger value).
    case before
    /// To the right of the anchor (closer to the trailing edge, smaller value).
    case after
}

public enum PlanError: Error, Equatable, CustomStringConvertible {
    case unknownKey(ItemKey)
    case pinned(ItemKey)
    case sameItem(ItemKey)
    case noRoom(ItemKey, lower: Double, upper: Double)
    case duplicateInOrder(ItemKey)

    public var description: String {
        switch self {
        case .unknownKey(let key): "\(key) is not in the position table"
        case .pinned(let key): "\(key) is pinned: the Clock and Control Center cannot move and nothing can go to their right"
        case .sameItem(let key): "cannot place \(key) relative to itself"
        case .noRoom(let key, let lower, let upper): "no whole number fits between \(String(format: "%g", lower)) and \(String(format: "%g", upper)) for \(key)"
        case .duplicateInOrder(let key): "\(key) appears more than once in the order"
        }
    }
}

/// Turns ordering requests into the fewest value changes. Pure: it never reads or writes the system.
public enum PositionPlanner {
    /// Spacing for items placed past the leftmost fixed item, where there is no upper bound.
    public static let openEndedSpacing: Double = 20

    /// The changes that put `item` immediately `placement` `anchor`.
    ///
    /// - Parameter present: the keys MenuBarAgent currently draws; when the item is already placed among
    ///   them, nothing is written. Neighbours are always taken among every key, drawn or not.
    /// - Returns: an empty array when the item is already there.
    public static func move(
        _ item: ItemKey, _ placement: Placement, _ anchor: ItemKey,
        in table: PositionTable, present: Set<ItemKey>? = nil
    ) throws(PlanError) -> [PositionChange] {
        guard item != anchor else { throw .sameItem(item) }
        guard let current = table[item] else { throw .unknownKey(item) }
        guard let anchorValue = table[anchor] else { throw .unknownKey(anchor) }
        if item.isPinned { throw .pinned(item) }
        if placement == .after, anchor.isPinned { throw .pinned(anchor) }
        if placement == .before, anchor.isClock, table.hasControlCenter { throw .pinned(anchor) }

        let floor = table.floor
        let leftToRight = table.leftToRight
        // Already there among the drawn items (when known): nothing to write.
        if let present {
            let drawnOrder = leftToRight.compactMap { entry -> ItemKey? in
                let key = entry.key
                return (key == item || key == anchor || key.isPinned || present.contains(key)) ? key : nil
            }
            if let i = drawnOrder.firstIndex(of: item), let a = drawnOrder.firstIndex(of: anchor),
               placement == .before ? i + 1 == a : a + 1 == i, !hasTie(item, in: table) { return [] }
        }
        // Neighbours among every key, drawn or not: a planned value then never ties a stale value.
        let lower: Double
        let upper: Double?
        switch placement {
        case .before:
            lower = max(anchorValue, floor)
            var smallestAbove: Double?
            for entry in leftToRight where entry.key != item && entry.key != anchor && entry.value > anchorValue {
                if let existing = smallestAbove {
                    if entry.value < existing { smallestAbove = entry.value }
                } else {
                    smallestAbove = entry.value
                }
            }
            upper = smallestAbove
        case .after:
            var largestBelow: Double?
            for entry in leftToRight where entry.key != item && entry.key != anchor && entry.value < anchorValue {
                if let existing = largestBelow {
                    if entry.value > existing { largestBelow = entry.value }
                } else {
                    largestBelow = entry.value
                }
            }
            lower = max(largestBelow ?? floor, floor)
            upper = anchorValue
        }
        if current > lower, upper.map({ current < $0 }) ?? true, !hasTie(item, in: table) { return [] }
        do {
            let target = try wholeNumber(between: lower, and: upper, for: item, anchor: anchor)
            return [PositionChange(key: item, from: current, to: target)]
        } catch .noRoom {
            return try respace(item, placement, anchor, in: table, leftToRight: leftToRight, floor: floor)
        }
    }

    /// Whether another key holds exactly the item's value.
    static func hasTie(_ item: ItemKey, in table: PositionTable) -> Bool {
        guard let value = table[item] else { return false }
        return table.raw.contains { $0.key != item.rawValue && $0.value.number == value }
    }

    /// When no whole number fits next to the anchor, re-spreads the smallest range of neighbours around the
    /// item's new place (growing toward the leading end, which is open) and returns every changed entry.
    static func respace(
        _ item: ItemKey, _ placement: Placement, _ anchor: ItemKey,
        in table: PositionTable,
        leftToRight: [(key: ItemKey, value: Double)]? = nil,
        floor precomputedFloor: Double? = nil
    ) throws(PlanError) -> [PositionChange] {
        let floor = precomputedFloor ?? table.floor
        // Every key, drawn or not: respacing moves neighbours, and must never move one past an item that is
        // not drawn (its value is stale, but it is still its place when it reappears).
        var order = (leftToRight ?? table.leftToRight).filter { $0.key != item }
        guard let anchorIndex = order.firstIndex(where: { $0.key == anchor }), let current = table[item] else { throw .unknownKey(anchor) }
        let insertAt = placement == .before ? anchorIndex : anchorIndex + 1
        order.insert((item, current), at: insertAt)
        var lo = insertAt, hi = insertAt
        while true {
            let upper = lo > 0 ? order[lo - 1].value : nil
            let lower = hi + 1 < order.count ? max(order[hi + 1].value, floor) : floor
            if let values = try? spread(hi - lo + 1, between: lower, and: upper, for: item) {
                return values.enumerated().compactMap { offset, value in
                    let entry = order[lo + offset]
                    return entry.value == value ? nil : PositionChange(key: entry.key, from: entry.value, to: value)
                }
            }
            if lo > 0, !order[lo - 1].key.isPinned { lo -= 1 }
            else if hi + 1 < order.count, !order[hi + 1].key.isPinned { hi += 1 }
            else { throw .noRoom(item, lower: lower, upper: upper ?? lower) }
        }
    }

    /// The changes that make the table order `desired` (left to right) while keeping as many entries as possible.
    ///
    /// Items already in the right relative order (the longest such subsequence) keep their values; the others
    /// get whole numbers between their fixed neighbors. Keys not listed are untouched.
    public static func order(_ desired: [ItemKey], in table: PositionTable) throws(PlanError) -> [PositionChange] {
        var seen = Set<ItemKey>()
        for key in desired {
            guard seen.insert(key).inserted else { throw .duplicateInOrder(key) }
            if key.isPinned { throw .pinned(key) }
            guard table[key] != nil else { throw .unknownKey(key) }
        }
        let floor = table.floor
        let values = desired.map { table[$0]! }
        let keep = longestDecreasingRun(values, above: floor)

        var changes: [PositionChange] = []
        var index = 0
        while index < desired.count {
            if keep.contains(index) { index += 1; continue }
            var end = index
            while end < desired.count, !keep.contains(end) { end += 1 }
            let upper = index > 0 ? values[index - 1] : nil
            let lower = end < desired.count ? values[end] : floor
            let count = end - index
            let targets = try spread(count, between: lower, and: upper, for: desired[index])
            for (offset, target) in targets.enumerated() where target != values[index + offset] {
                changes.append(PositionChange(key: desired[index + offset], from: values[index + offset], to: target))
            }
            index = end
        }
        return changes
    }

    // MARK: - Helpers

    static func wholeNumber(between lower: Double, and upper: Double?, for item: ItemKey, anchor: ItemKey) throws(PlanError) -> Double {
        guard let upper else { return lower.rounded(.down) + 1 }
        let candidate = ((lower + upper) / 2).rounded(.down)
        for value in [candidate, candidate + 1] where value > lower && value < upper && value >= 0 {
            return value
        }
        throw anchor.isPinned && upper <= lower + 1 ? .pinned(anchor) : .noRoom(item, lower: lower, upper: upper)
    }

    /// `count` strictly decreasing whole numbers in (lower, upper), evenly spread; above lower when upper is nil.
    static func spread(_ count: Int, between lower: Double, and upper: Double?, for item: ItemKey) throws(PlanError) -> [Double] {
        let base = Int(lower.rounded(.down))
        guard let upper else {
            return (0..<count).map { Double(base) + openEndedSpacing * Double(count - $0) }
        }
        let top = Int(upper.rounded(.up)) - 1
        let room = top - base
        guard room >= count, count > 0 else {
            if count == 0 { return [] }
            throw .noRoom(item, lower: lower, upper: upper)
        }
        var ascending: [Double] = []
        var last = base
        for j in 1...count {
            var value = base + Int((Double(j) * Double(room + 1) / Double(count + 1)).rounded())
            value = min(max(value, last + 1), top - (count - j))
            ascending.append(Double(value))
            last = value
        }
        return ascending.reversed()
    }

    /// Indexes of a longest strictly decreasing subsequence of values that all lie above floor.
    static func longestDecreasingRun(_ values: [Double], above floor: Double) -> Set<Int> {
        let n = values.count
        var length = [Int](repeating: 0, count: n)
        var previous = [Int](repeating: -1, count: n)
        for i in 0..<n where values[i] > floor {
            length[i] = 1
            for j in 0..<i where values[j] > values[i] && length[j] + 1 > length[i] {
                length[i] = length[j] + 1
                previous[i] = j
            }
        }
        guard var cursor = length.indices.max(by: { length[$0] < length[$1] }), length[cursor] > 0 else { return [] }
        var out = Set<Int>()
        while cursor >= 0 {
            out.insert(cursor)
            cursor = previous[cursor]
        }
        return out
    }
}
