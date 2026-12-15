import CoreGraphics
import Foundation

/// Which drawn item each of an app's unnamed (`Item-N`) keys names (ADR 0014, Inventory and identity).
///
/// `Item-N` names are creation order, so the name says nothing about which item it is. MenuBarAgent draws an
/// app's items in the rank order of its keys, so on a bar that shows every one of them where the table says,
/// the keys pair with the drawn items by rank. The mapping is certain only then:
/// - the app runs as one process at that location;
/// - it draws exactly as many items as the location has keys, named ones included;
/// - none of them is in macOS's overflow, whose frames don't give the order;
/// - its keys have distinct values, and the table and the bar agree on their order: every one is drawn at the
///   distance from the trailing edge its key's value says, or, since MenuBarAgent doesn't always rewrite the
///   values after a write, the table orders them as the bar does next to the drawn items of one-item apps;
/// - the table's order of the app's keys has stood for `settle` when the values aren't the drawn distances, or
///   when that order changed since the previous read (a bar drawn from an older order would pair them wrongly,
///   whatever the values say: a swap of two same-width items leaves the distances as they were).
///
/// An app with one drawn item and one key has one pairing, which needs neither agreement nor the wait.
/// Otherwise the mapping is refused and says why. A renumbering between two reads (the app relaunched, or
/// created or removed items) is caught against the observation of the previous read (`Observation`).
///
/// MenuBarAgent's children don't identify items across reads: it reorders an app's children relative to each
/// other whenever another app's item comes or goes (seen live, 2026-11-25), so no check here compares children
/// between reads. A stale item list is kept out by the caller instead, which walks the bar before an edit that
/// targets an app with Item-N keys (ADR 0014, M2 notes).
public enum UnnamedItems {
    /// Why an app's `Item-N` keys can't be paired with its drawn items.
    public enum Refusal: Hashable, Sendable, CustomStringConvertible {
        /// The location is shared by several running processes.
        case sharedLocation
        /// The app draws a different number of items than the table has keys for it (a key left from an item
        /// it removed, or items not drawn at all).
        case countMismatch(drawn: Int, keys: Int)
        /// Some of its items are in macOS's overflow, where their order is unknown.
        case inOverflow
        /// None of its items is drawn (hidden, or off the bar), so the bar says nothing of their order.
        case notDrawn
        /// The table and the bar disagree on the order of its items: tied values, items on top of each other, or
        /// an order the bar doesn't show.
        case orderMismatch
        /// The table's order of its keys hasn't stood for `settle` yet: the bar may still show the older one.
        case settling
        /// The app relaunched, or created or removed items, since the last read.
        case renumbered

        public var description: String {
            switch self {
            case .sharedLocation: "several processes share the location"
            case .countMismatch(let drawn, let keys): "\(drawn) drawn, \(keys) keys"
            case .inOverflow: "in macOS's overflow"
            case .notDrawn: "none of its items is drawn"
            case .orderMismatch: "not drawn where the table says"
            case .settling: "its order hasn't stood long enough yet"
            case .renumbered: "renumbered since the last read"
            }
        }
    }

    /// One location's answer for one read.
    public struct Mapping: Hashable, Sendable {
        /// The key of each drawn item by child index; empty when refused.
        public var keys: [Int: ItemKey]
        public var refusal: Refusal?
        /// The process drawing the items, and how many it draws.
        public var ownerPID: Int32?
        public var drawnCount: Int
        /// The location's keys, left to right in the table.
        public var keyOrder: [ItemKey] = []
        /// Whether every item is drawn at the distance its key's value says.
        public var isExact = false
        /// What a later read compares itself with; set by mapping(at:snapshot:table:previous:now:).
        public var observation: Observation?

        /// One drawn item and one key: there is one pairing.
        public var isSingle: Bool {
            drawnCount == 1 && keyOrder.count == 1
        }

        public static func refused(
            _ refusal: Refusal,
            ownerPID: Int32? = nil,
            drawnCount: Int = 0,
            keyOrder: [ItemKey] = []
        ) -> Mapping {
            Mapping(keys: [:], refusal: refusal, ownerPID: ownerPID, drawnCount: drawnCount, keyOrder: keyOrder)
        }
    }

    /// What one read saw of an app: a later read whose app has another process, or another number of items,
    /// has renumbered.
    public struct Observation: Hashable, Sendable {
        public var ownerPID: Int32
        public var drawnCount: Int
        /// The table's order of the location's keys.
        public var keyOrder: [ItemKey]
        /// When a read first paired that order without a refusal; nil while every read since it changed refused.
        public var since: ContinuousClock.Instant?
        /// Whether that order replaced another one seen earlier: until it has stood for `settle`, even values that
        /// are the drawn distances may describe a bar not yet redrawn.
        public var followsChange: Bool

        public init(
            ownerPID: Int32,
            drawnCount: Int,
            keyOrder: [ItemKey] = [],
            since: ContinuousClock.Instant?,
            followsChange: Bool = false
        ) {
            self.ownerPID = ownerPID
            self.drawnCount = drawnCount
            self.keyOrder = keyOrder
            self.since = since
            self.followsChange = followsChange
        }
    }

    /// How long the table's order of an app's keys must stand before the bar is trusted to show it, when the
    /// values aren't the drawn distances. MenuBarAgent lays the bar out about 50 ms after a write.
    public static let settle = Duration.milliseconds(500)

    /// The locations with a status key: the apps whose items may be known by another name (their AX title)
    /// than their keys, as unnamed items always are, and need a mapping to be written.
    public static func locationsNeedingMapping(in table: PositionTable) -> Set<String> {
        var locations = Set<String>()
        for rawKey in table.raw.keys {
            if let location = ItemKey.statusLocation(of: rawKey) {
                locations.insert(location)
            }
        }
        return locations
    }

    /// Pairs every location in `table` against `snapshot` in one pre-indexed pass.
    /// Equivalent to calling `mapping(at:snapshot:table:previous:now:)` for each location in `locationsNeedingMapping(in: table)`.
    public static func mappings(
        snapshot: MenuBarSnapshot,
        table: PositionTable,
        previous: [String: Observation] = [:],
        now: ContinuousClock.Instant
    ) -> [String: Mapping] {
        let index = BarTableIndex(snapshot: snapshot, table: table)
        var results: [String: Mapping] = [:]
        results.reserveCapacity(index.allStatusKeysByLocation.count)
        for location in index.allStatusKeysByLocation.keys {
            results[location] = applyObservation(
                mapping(at: location, index: index),
                previous: previous[location],
                now: now
            )
        }
        return results
    }

    /// The pairing of the location's keys with its drawn items on this read, or why there is none.
    public static func mapping(at location: String, snapshot: MenuBarSnapshot, table: PositionTable) -> Mapping {
        var cut: CGFloat?
        var drawn: [DrawnItem] = []
        for item in snapshot.items {
            if cut == nil, item.kind == .overflowIndicator {
                cut = item.frame.maxX
            }
            if item.kind == .statusItem, item.locationCandidates.contains(location) {
                drawn.append(item)
            }
        }
        let pids = Set(drawn.map(\.ownerPID))
        guard pids.count <= 1 else { return .refused(.sharedLocation, drawnCount: drawn.count) }
        let owner = pids.first
        let keys = table.entries(forLocation: location)
        let order = keys.map(\.key)
        func refused(_ refusal: Refusal) -> Mapping {
            .refused(refusal, ownerPID: owner, drawnCount: drawn.count, keyOrder: order)
        }
        guard !drawn.isEmpty || keys.isEmpty else { return refused(.notDrawn) }
        guard drawn.count == keys.count, !keys.isEmpty else { return refused(.countMismatch(drawn: drawn.count, keys: keys.count)) }
        guard !drawn.contains(where: { ItemResolver.isInOverflow($0, overflowCut: cut) }) else { return refused(.inOverflow) }
        let ordered = drawn.sorted { $0.frame.minX != $1.frame.minX ? $0.frame.minX < $1.frame.minX : $0.childIndex < $1.childIndex }
        let predicted = ItemResolver.predictedValues(snapshot).values
        return pairOrdered(
            ordered,
            keys: keys,
            order: order,
            owner: owner,
            predicted: predicted,
            agrees: { pairs in agreesWithBar(pairs, location: location, snapshot: snapshot, table: table, overflowCut: cut) }
        )
    }

    static func mapping(at location: String, index: BarTableIndex) -> Mapping {
        let drawn = index.drawnStatusByLocation[location] ?? []
        let pids = Set(drawn.map(\.item.ownerPID))
        guard pids.count <= 1 else { return .refused(.sharedLocation, drawnCount: drawn.count) }
        let owner = pids.first
        let keys = index.descendingByLocation[location] ?? []
        let order = keys.map(\.key)
        func refused(_ refusal: Refusal) -> Mapping {
            .refused(refusal, ownerPID: owner, drawnCount: drawn.count, keyOrder: order)
        }
        guard !drawn.isEmpty || keys.isEmpty else { return refused(.notDrawn) }
        guard drawn.count == keys.count, !keys.isEmpty else { return refused(.countMismatch(drawn: drawn.count, keys: keys.count)) }
        guard !drawn.contains(where: { index.isInOverflow($0.item) }) else { return refused(.inOverflow) }
        let ordered = drawn.map(\.item).sorted { $0.frame.minX != $1.frame.minX ? $0.frame.minX < $1.frame.minX : $0.childIndex < $1.childIndex }
        return pairOrdered(
            ordered,
            keys: keys,
            order: order,
            owner: owner,
            predicted: index.predictedValues,
            agrees: { pairs in agreesWithBar(pairs, location: location, index: index) }
        )
    }

    private static func pairOrdered(
        _ ordered: [DrawnItem],
        keys: [(key: ItemKey, value: Double)],
        order: [ItemKey],
        owner: Int32?,
        predicted: [Int: Double],
        agrees: ([Int: ItemKey]) -> Bool
    ) -> Mapping {
        let exact = zip(ordered, keys).allSatisfy { item, entry in
            predicted[item.childIndex].map { abs($0 - entry.value) <= ItemResolver.tolerance } ?? false
        }
        let pairs = Dictionary(zip(ordered, keys).map { ($0.childIndex, $1.key) }, uniquingKeysWith: { first, _ in first })
        // One drawn item and one key: there is one pairing, whatever the values or the neighbours say.
        if ordered.count == 1 {
            return Mapping(keys: pairs, refusal: nil, ownerPID: owner, drawnCount: 1, keyOrder: order, isExact: exact)
        }
        // Two of its items on top of each other have no order on the bar (an item moving, or stacked).
        guard zip(ordered, ordered.dropFirst()).allSatisfy({ $0.frame.maxX <= $1.frame.minX + 0.5 }) else {
            return .refused(.orderMismatch, ownerPID: owner, drawnCount: ordered.count, keyOrder: order)
        }
        let distinct = zip(keys, keys.dropFirst()).allSatisfy { $0.value > $1.value }
        guard distinct, exact || agrees(pairs) else {
            return .refused(.orderMismatch, ownerPID: owner, drawnCount: ordered.count, keyOrder: order)
        }
        return Mapping(keys: pairs, refusal: nil, ownerPID: owner, drawnCount: ordered.count, keyOrder: order, isExact: exact)
    }

    /// Whether two frames are one item's: on the same row, middles within a point, and widths within 20 pt of each
    /// other, both over 0. MenuBarAgent's child pads the app's own button (a 34 pt button in a 32 pt child, a 24 pt
    /// one in 38, seen live), so edges don't match; a neighbour's middle is a slot away. Symmetric.
    public static func isSamePlace(_ first: CGRect, _ second: CGRect) -> Bool {
        first.width > 0 && second.width > 0
            && first.minY < second.maxY && second.minY < first.maxY
            && abs(first.midX - second.midX) <= 1 && abs(first.width - second.width) <= 20
    }

    /// Whether the table orders the paired keys as the bar draws them, next to the visible items of one-item apps
    /// (one drawn item and one key at their location), left to right. Only neighbours of which one is the
    /// location's own are judged: two other apps tied or out of order say nothing of this one.
    static func agreesWithBar(
        _ pairs: [Int: ItemKey],
        location: String,
        snapshot: MenuBarSnapshot,
        table: PositionTable,
        overflowCut: CGFloat? = nil
    ) -> Bool {
        let cut = overflowCut ?? ItemResolver.overflowCut(of: snapshot)
        var allStatusKeys: [String: [ItemKey]] = [:]
        for rawKey in table.raw.keys {
            let key = ItemKey(rawKey)
            if case .status(let loc, _) = key {
                allStatusKeys[loc, default: []].append(key)
            }
        }
        let visible = snapshot.items
            .filter { $0.kind == .statusItem && !ItemResolver.isInOverflow($0, overflowCut: cut) }
            .sorted { $0.frame.minX != $1.frame.minX ? $0.frame.minX < $1.frame.minX : $0.childIndex < $1.childIndex }
            .map { BarTableIndex.IndexedItem(item: $0, locations: $0.locationCandidates) }
        return agreesWithBar(pairs, location: location, visibleLeftToRight: visible, allStatusKeysByLocation: allStatusKeys, table: table)
    }

    static func agreesWithBar(_ pairs: [Int: ItemKey], location: String, index: BarTableIndex) -> Bool {
        agreesWithBar(
            pairs,
            location: location,
            visibleLeftToRight: index.visibleStatusLeftToRight,
            allStatusKeysByLocation: index.allStatusKeysByLocation,
            table: index.table
        )
    }

    private static func agreesWithBar(
        _ pairs: [Int: ItemKey],
        location: String,
        visibleLeftToRight: [BarTableIndex.IndexedItem],
        allStatusKeysByLocation: [String: [ItemKey]],
        table: PositionTable
    ) -> Bool {
        var byLocation: [String: [DrawnItem]] = [:]
        for indexed in visibleLeftToRight where !indexed.locations.contains(location) {
            if let matched = indexed.locations.first(where: { allStatusKeysByLocation[$0] != nil }) {
                byLocation[matched, default: []].append(indexed.item)
            }
        }
        var known = pairs
        for (other, items) in byLocation where items.count == 1 {
            if let otherKeys = allStatusKeysByLocation[other], otherKeys.count == 1, let item = items.first {
                known[item.childIndex] = otherKeys[0]
            }
        }
        let own = Set(pairs.values)
        var previous: (key: ItemKey, value: Double)?
        for indexed in visibleLeftToRight {
            guard let key = known[indexed.item.childIndex], let value = table[key] else { continue }
            if let left = previous, own.contains(left.key) || own.contains(key), !(left.value > value) {
                return false
            }
            previous = (key, value)
        }
        return true
    }

    /// mapping(at:snapshot:table:) against the previous read of the same app, decided at now (monotonic):
    /// - refused as renumbered when the app has another process, or draws another number of items, than at the
    ///   last read that saw it; refused reads keep its process and count, so a relaunch is still caught;
    /// - refused as settling until the table's order of its keys has stood for `settle` since the first read that
    ///   paired it without a refusal, when the values aren't the drawn distances or that order replaced another.
    ///   An app with one drawn item and one key never waits.
    ///
    /// A read where the app draws nothing (hidden, or quit) keeps the previous observation, so a relaunch seen
    /// across it still counts as renumbered. The answer's observation is what the next read compares with.
    public static func mapping(
        at location: String,
        snapshot: MenuBarSnapshot,
        table: PositionTable,
        previous: Observation?,
        now: ContinuousClock.Instant
    ) -> Mapping {
        applyObservation(mapping(at: location, snapshot: snapshot, table: table), previous: previous, now: now)
    }

    private static func applyObservation(
        _ initial: Mapping,
        previous: Observation?,
        now: ContinuousClock.Instant
    ) -> Mapping {
        var mapping = initial
        guard let owner = mapping.ownerPID, mapping.drawnCount > 0 else {
            mapping.observation = previous
            return mapping
        }
        let renumbered = previous.map { $0.ownerPID != owner || $0.drawnCount != mapping.drawnCount } ?? false
        let sameOrder = previous.map { $0.keyOrder == mapping.keyOrder }
        // The clock starts at the first read that pairs this order without a refusal.
        var since: ContinuousClock.Instant?
        if !renumbered, mapping.refusal == nil {
            since = sameOrder == true ? previous?.since ?? now : now
        }
        let followsChange = sameOrder.map { $0 ? previous?.followsChange ?? false : true } ?? false
        let seen = Observation(
            ownerPID: owner, drawnCount: mapping.drawnCount, keyOrder: mapping.keyOrder, since: since, followsChange: followsChange
        )
        var refusal: Refusal?
        if renumbered {
            refusal = .renumbered
        } else if mapping.refusal == nil, !mapping.isSingle, !mapping.isExact || followsChange, since.map({ $0.duration(to: now) < settle }) ?? true {
            refusal = .settling
        }
        if let refusal {
            mapping = .refused(refusal, ownerPID: owner, drawnCount: mapping.drawnCount, keyOrder: mapping.keyOrder)
        }
        mapping.observation = seen
        return mapping
    }
}
