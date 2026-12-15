import CoreGraphics
import Foundation

/// One child of MenuBarAgent's bar window, as read through Accessibility.
public struct DrawnItem: Sendable, Hashable, Codable {
    public enum Kind: String, Sendable, Codable {
        /// Another app's NSStatusItem.
        case statusItem
        /// One of MenuBarAgent's own items (Clock, Control Center, Wi-Fi, …).
        case systemItem
        /// The "Show Hidden Menu Bar Items" button; items left of it are in the overflow.
        case overflowIndicator
        /// A Live Activity pill. Not in the position table.
        case liveActivity
        case other
    }

    public var kind: Kind
    /// MenuBarAgent's frame for the item (top-left origin, points). The owning app's own AX frames are not used.
    public var frame: CGRect
    public var ownerPID: Int32
    public var bundleID: String?
    public var bundlePath: String?
    public var executableName: String?
    /// AXIdentifier of the item element (e.g. `com.apple.menuextra.clock`).
    public var identifier: String?
    /// AXDescription or AXTitle, for display only.
    public var label: String?
    /// Index among the window's children.
    public var childIndex: Int

    public init(kind: Kind, frame: CGRect, ownerPID: Int32, bundleID: String? = nil, bundlePath: String? = nil,
                executableName: String? = nil, identifier: String? = nil, label: String? = nil, childIndex: Int = 0) {
        self.kind = kind
        self.frame = frame
        self.ownerPID = ownerPID
        self.bundleID = bundleID
        self.bundlePath = bundlePath
        self.executableName = executableName
        self.identifier = identifier
        self.label = label
        self.childIndex = childIndex
    }

    public var isTableItem: Bool { kind == .statusItem || kind == .systemItem }

    public var locationCandidates: [String] {
        ItemLocation.candidates(bundleID: bundleID, bundlePath: bundlePath, executableName: executableName)
    }

    /// Identity from MenuBarAgent's AX alone (owner, label, width), independent of the position table.
    public var signature: String { "\(ownerPID)|\(label ?? "")|\(Int(frame.width.rounded()))" }
}

public struct MenuBarSnapshot: Sendable, Hashable, Codable {
    public var agentPID: Int32
    public var barFrame: CGRect?
    public var items: [DrawnItem]

    public init(agentPID: Int32, barFrame: CGRect?, items: [DrawnItem]) {
        self.agentPID = agentPID
        self.barFrame = barFrame
        self.items = items
    }

    /// While an item leaves, the window briefly keeps an empty child for it; such a read is mid-change.
    public var isSettled: Bool {
        !items.isEmpty && items.allSatisfy { $0.frame.width > 0 && $0.frame.height > 0 }
    }
}

/// Why a drawn item's key cannot be trusted as a unique identity.
public enum Ambiguity: Sendable, Hashable, CustomStringConvertible {
    /// No table key matched the item.
    case unresolved
    /// Matched by owner only: the table value is not where the item is drawn (the table may not have settled).
    case valueMismatch(predicted: Double, table: Double)
    /// Several keys of the owner fit equally well.
    case multipleCandidates([ItemKey])
    /// An `Item-N` name, which is creation order, and the app has more than one: renumbering can swap them.
    case positionalName(ItemKey)
    /// Several running processes map to the same `<location>` (e.g. same executable name outside /Applications).
    case sharedLocation(String, pids: [Int32])
    /// In the overflow, where MenuBarAgent's frames do not give the order; matched by owner only.
    case overflowOrderUnknown

    public var description: String {
        switch self {
        case .unresolved: "no matching table entry"
        case .valueMismatch(let predicted, let table): "drawn at \(Self.fmt(predicted)) but table says \(Self.fmt(table))"
        case .multipleCandidates(let keys): "several keys fit: \(keys.map(\.rawValue).joined(separator: ", "))"
        case .positionalName(let key): "\(key) is a positional name and the app has several"
        case .sharedLocation(let location, let pids): "\(pids.count) processes share location \(location) (pids \(pids.map(String.init).joined(separator: ",")))"
        case .overflowOrderUnknown: "in the overflow; order not determined"
        }
    }

    static func fmt(_ value: Double) -> String { String(format: "%g", value) }
}

public struct ResolvedItem: Sendable, Hashable {
    public enum Region: String, Sendable { case visible, overflow, notInTable }

    public var item: DrawnItem
    public var region: Region
    public var key: ItemKey?
    /// The table value the item's drawn position implies (sum of the widths of the items to its right).
    public var predictedValue: Double?
    public var tableValue: Double?
    public var ambiguities: [Ambiguity]

    public var isUnambiguous: Bool { key != nil && ambiguities.isEmpty }
}

public struct ResolvedBar: Sendable {
    /// Table items in drawn order, right to left (Clock first), then any overflow items not placed in the chain.
    public var items: [ResolvedItem]
    /// Drawn children that are not table items (overflow indicator, Live Activities).
    public var others: [DrawnItem]

    public func item(for key: ItemKey) -> ResolvedItem? { items.first { $0.key == key } }

    public var presentKeys: Set<ItemKey> { Set(items.compactMap(\.key)) }

    /// Keys whose place in the bar is known (visible, or chained in the overflow), left to right.
    public var leftToRight: [ItemKey] {
        items.filter { $0.predictedValue != nil && $0.key != nil }
            .sorted { $0.predictedValue! > $1.predictedValue! }
            .compactMap(\.key)
    }

    /// Visible table items, left to right, by drawn position.
    public var visibleLeftToRight: [ResolvedItem] {
        items.filter { $0.region == .visible }.sorted { $0.item.frame.minX < $1.item.frame.minX }
    }

    /// Whether `item` is drawn immediately `placement` `anchor`; nil when either one's place is unknown.
    public func isPlaced(_ item: ItemKey, _ placement: Placement, _ anchor: ItemKey) -> Bool? {
        let order = leftToRight
        guard let i = order.firstIndex(of: item), let a = order.firstIndex(of: anchor) else { return nil }
        return placement == .before ? i + 1 == a : a + 1 == i
    }
}

/// Matches MenuBarAgent's drawn children to position-table keys.
///
/// The table value of a drawn item equals the sum of the widths of the drawn items to its right, so walking
/// the bar from the Clock (value 0) predicts each item's value; the key is the owner's entry with that value.
/// Items in the overflow are stacked in MenuBarAgent's window, so they are chained by searching which owner's
/// entry continues the sum.
public enum ItemResolver {
    public static let tolerance: Double = 1.0
    public static let overflowIndicatorIdentifier = "menu-bar-overflow-indicator"

    public static func resolve(_ snapshot: MenuBarSnapshot, table: PositionTable) -> ResolvedBar {
        resolve(using: BarTableIndex(snapshot: snapshot, table: table))
    }

    static func resolve(using index: BarTableIndex) -> ResolvedBar {
        let visible = index.visibleRightToLeft
        let overflow = index.overflow
        let predicted = index.predictedValues
        let overflowStart = index.overflowStart

        var assigned: [Int: (ItemKey, Double, [Ambiguity])] = [:]
        var used = Set<ItemKey>()

        // 1. Rank: an owner whose table keys are exactly as many as its drawn items has them in rank order
        //    (MenuBarAgent draws by rank; its overflow holds the owner's leftmost ones). Values need not match:
        //    MenuBarAgent does not always normalize after a write.
        let groups = Dictionary(grouping: index.tableItems) { $0.item.kind == .systemItem ? -1 : $0.item.ownerPID }
        var pidsByFirstLocation: [String: Set<Int32>] = [:]
        for entry in index.tableItems where entry.item.kind == .statusItem {
            pidsByFirstLocation[entry.locations.first ?? "", default: []].insert(entry.item.ownerPID)
        }
        let visibleByPID = Dictionary(grouping: visible, by: \.item.ownerPID)
        let overflowByPID = Dictionary(grouping: overflow, by: \.item.ownerPID)
        for (_, members) in groups {
            guard let sample = members.first, sample.item.kind == .statusItem,
                  (pidsByFirstLocation[sample.locations.first ?? ""]?.count ?? 0) <= 1 else { continue }
            let keys = index.matchingEntriesAscending(for: sample)
            guard keys.count == members.count else { continue }
            let drawnVisible = visibleByPID[sample.item.ownerPID] ?? []
            let drawnOverflow = overflowByPID[sample.item.ownerPID] ?? []
            // With several items, a rank match whose values disagree with the drawn positions could pair the
            // wrong items (MenuBarAgent has not redrawn yet); say so.
            let several = members.count > 1
            for (indexedItem, entry) in zip(drawnVisible, keys) {
                let predictedValue = predicted[indexedItem.item.childIndex] ?? entry.value
                let notes: [Ambiguity] = several && abs(predictedValue - entry.value) > tolerance
                    ? [.valueMismatch(predicted: predictedValue, table: entry.value)] : []
                assigned[indexedItem.item.childIndex] = (entry.key, entry.value, notes)
                used.insert(entry.key)
            }
            if drawnOverflow.count == 1, drawnVisible.count < keys.count {
                let entry = keys[drawnVisible.count]
                assigned[drawnOverflow[0].item.childIndex] = (entry.key, entry.value, [])
                used.insert(entry.key)
            }
        }

        // 2. Exact values for the rest of the visible items: the owner's entry whose value is the drawn distance.
        for indexedItem in visible where assigned[indexedItem.item.childIndex] == nil {
            let value = predicted[indexedItem.item.childIndex] ?? 0
            let options = index.matchingEntriesAscending(for: indexedItem).filter { !used.contains($0.key) }
            let exact = options.filter { abs($0.value - value) <= tolerance }
            if exact.count == 1 {
                assigned[indexedItem.item.childIndex] = (exact[0].key, exact[0].value, [])
            } else if exact.count > 1 {
                assigned[indexedItem.item.childIndex] = nil
                continue
            } else if let nearest = options.min(by: { abs($0.value - value) < abs($1.value - value) }) {
                assigned[indexedItem.item.childIndex] = (nearest.key, nearest.value, [.valueMismatch(predicted: value, table: nearest.value)])
            }
            if let key = assigned[indexedItem.item.childIndex]?.0 { used.insert(key) }
        }

        // 3. Overflow: depth-first search for the owner entries that continue the width chain (normalized tables).
        var pendingCountByPID: [Int32: Int] = [:]
        for indexedItem in overflow where assigned[indexedItem.item.childIndex] == nil {
            pendingCountByPID[indexedItem.item.ownerPID, default: 0] += 1
        }
        let overflowCandidates = overflow.map { index.matchingEntriesAscending(for: $0) }
        var best: [(DrawnItem, ItemKey, Double, Double)] = []
        var path: [(DrawnItem, ItemKey, Double, Double)] = []
        // Keys matched to visible items are spent; an overflow item may re-find the key it was matched to by rank.
        let overflowIndexes = Set(overflow.map(\.item.childIndex))
        var keyOwner: [ItemKey: Int] = [:]
        for (childIdx, match) in assigned where overflowIndexes.contains(childIdx) { keyOwner[match.0] = childIdx }
        var chainUsed = Set(assigned.filter { !overflowIndexes.contains($0.key) }.map(\.value.0))
        var usedOverflow = [Bool](repeating: false, count: overflow.count)
        var budget = 20_000
        func search(remainingCount: Int, at value: Double) -> Bool {
            if path.count > best.count { best = path }
            if remainingCount == 0 { return true }
            budget -= 1
            if budget <= 0 { return false }
            let minValue = value - tolerance
            let maxValue = value + tolerance
            var options: [(Int, ItemKey, Double)] = []
            for idx in overflow.indices where !usedOverflow[idx] {
                let childIndex = overflow[idx].item.childIndex
                for entry in overflowCandidates[idx] {
                    if entry.value < minValue { continue }
                    if entry.value > maxValue { break }
                    guard abs(entry.value - value) <= tolerance, !chainUsed.contains(entry.key),
                          keyOwner[entry.key] == nil || keyOwner[entry.key] == childIndex else { continue }
                    options.append((idx, entry.key, entry.value))
                }
            }
            if options.count > 1 {
                options.sort { abs($0.2 - value) < abs($1.2 - value) }
            }
            for (idx, key, tableValue) in options {
                guard budget > 0 else { break }
                let item = overflow[idx].item
                usedOverflow[idx] = true
                chainUsed.insert(key)
                path.append((item, key, value, tableValue))
                if search(remainingCount: remainingCount - 1, at: value + item.frame.width) { return true }
                path.removeLast()
                chainUsed.remove(key)
                usedOverflow[idx] = false
            }
            return false
        }
        // The chain runs through every overflow item, including ones already matched by rank.
        if !overflow.isEmpty {
            _ = search(remainingCount: overflow.count, at: overflowStart)
        }
        var chainPredicted: [Int: Double] = [:]
        for (item, key, value, tableValue) in best where assigned[item.childIndex] == nil || assigned[item.childIndex]?.0 == key {
            chainPredicted[item.childIndex] = value
            if assigned[item.childIndex] == nil, !used.contains(key) {
                assigned[item.childIndex] = (key, tableValue, [])
                used.insert(key)
            }
        }

        var resolved: [ResolvedItem] = []
        resolved.reserveCapacity(visible.count + overflow.count)
        var resolvedLocations: [[String]] = []
        resolvedLocations.reserveCapacity(visible.count + overflow.count)
        for indexedItem in visible {
            let item = indexedItem.item
            let match = assigned[item.childIndex]
            var ambiguities = match?.2 ?? []
            if match == nil {
                let options = index.matchingEntriesAscending(for: indexedItem).filter { !used.contains($0.key) }
                ambiguities.append(options.isEmpty ? .unresolved : .multipleCandidates(options.map(\.key).sorted()))
            }
            resolved.append(ResolvedItem(item: item, region: .visible, key: match?.0, predictedValue: predicted[item.childIndex],
                                         tableValue: match?.1, ambiguities: ambiguities))
            resolvedLocations.append(indexedItem.locations)
        }
        for (overflowIdx, indexedItem) in overflow.enumerated() {
            let item = indexedItem.item
            var match = assigned[item.childIndex]
            var ambiguities: [Ambiguity] = match?.2 ?? []
            if match == nil {
                let options = overflowCandidates[overflowIdx].filter { !used.contains($0.key) && $0.value >= overflowStart - tolerance }
                if options.count == 1 && (pendingCountByPID[item.ownerPID] ?? 0) == 1 {
                    match = (options[0].key, options[0].value, [])
                    used.insert(options[0].key)
                } else {
                    ambiguities.append(.overflowOrderUnknown)
                    ambiguities.append(options.isEmpty ? .unresolved : .multipleCandidates(options.map(\.key).sorted()))
                }
            }
            resolved.append(ResolvedItem(item: item, region: .overflow, key: match?.0, predictedValue: chainPredicted[item.childIndex],
                                         tableValue: match?.1, ambiguities: ambiguities))
            resolvedLocations.append(indexedItem.locations)
        }
        markSharedAndPositional(&resolved, locations: resolvedLocations, index: index)
        return ResolvedBar(items: resolved, others: index.others)
    }

    /// The right edge of the overflow chevron, when one is drawn: table items left of it are in the overflow.
    public static func overflowCut(of snapshot: MenuBarSnapshot) -> CGFloat? {
        snapshot.items.first { $0.kind == .overflowIndicator }?.frame.maxX
    }

    /// Whether a drawn item sits in macOS's overflow, where its frame does not give its order.
    public static func isInOverflow(_ item: DrawnItem, of snapshot: MenuBarSnapshot) -> Bool {
        isInOverflow(item, overflowCut: overflowCut(of: snapshot))
    }

    /// Whether a drawn item sits in macOS's overflow against a precomputed overflow edge.
    public static func isInOverflow(_ item: DrawnItem, overflowCut: CGFloat?) -> Bool {
        guard item.isTableItem, let cut = overflowCut else { return false }
        return item.frame.minX < cut - 0.5
    }

    /// The table items drawn on the bar outside the overflow, right to left (Clock first).
    static func visibleRightToLeft(_ snapshot: MenuBarSnapshot) -> [DrawnItem] {
        let cut = overflowCut(of: snapshot)
        return snapshot.items.filter { $0.isTableItem && !isInOverflow($0, overflowCut: cut) }
            .sorted { $0.frame.maxX != $1.frame.maxX ? $0.frame.maxX > $1.frame.maxX : $0.childIndex < $1.childIndex }
    }

    /// The table value each visible item's drawn position implies (the widths of the visible items to its right),
    /// by child index, and the value the overflow chain starts at.
    public static func predictedValues(_ snapshot: MenuBarSnapshot) -> (values: [Int: Double], overflowStart: Double) {
        var predicted: [Int: Double] = [:]
        var position: Double = 0
        for item in visibleRightToLeft(snapshot) {
            predicted[item.childIndex] = position
            position += item.frame.width
        }
        return (predicted, position)
    }

    /// Reasons a key cannot be trusted as one item's identity, whatever is drawn: an `Item-N` name when the app
    /// has several (renumbering can swap them), or several running processes sharing its location. Ambiguous
    /// keys are never moved or pressed.
    public static func identityConflicts(of key: ItemKey, table: PositionTable, snapshot: MenuBarSnapshot) -> [Ambiguity] {
        var out: [Ambiguity] = []
        guard let location = key.location else { return out }
        let drawn = snapshot.items.filter { $0.kind == .statusItem && $0.locationCandidates.contains(location) }
        if key.isPositionallyNamed, positionalIsAmbiguous(location: location, table: table, drawnCount: drawn.count),
           !UnnamedItems.mapping(at: location, snapshot: snapshot, table: table).isExact {
            out.append(.positionalName(key))
        }
        let pids = Set(drawn.map(\.ownerPID))
        if pids.count > 1 { out.append(.sharedLocation(location, pids: pids.sorted())) }
        return out
    }

    /// `Item-N` names are creation order. They are ambiguous when the app has several of them, unless it draws
    /// exactly one item: then the other `Item-N` keys are stale leftovers and the drawn one is the only match.
    /// The callers also accept a mapping whose values are the drawn distances (UnnamedItems.Mapping.isExact),
    /// which pairs them by rank on this bar; one read alone can't tell an order that has stood.
    public static func positionalIsAmbiguous(location: String, table: PositionTable, drawnCount: Int) -> Bool {
        table.positionalKeyCount(at: location) > 1 && drawnCount != 1
    }

    static func markSharedAndPositional(_ items: inout [ResolvedItem], locations: [[String]], index: BarTableIndex) {
        var pidsByLocation: [String: Set<Int32>] = [:]
        var drawnByLocation: [String: Int] = [:]
        for idx in items.indices where items[idx].item.kind == .statusItem {
            if let location = items[idx].key?.location ?? locations[idx].first {
                pidsByLocation[location, default: []].insert(items[idx].item.ownerPID)
                drawnByLocation[location, default: 0] += 1
            }
        }
        var mappings: [String: UnnamedItems.Mapping] = [:]
        for idx in items.indices where items[idx].item.kind == .statusItem {
            let location = items[idx].key?.location ?? locations[idx].first
            if let location, let pids = pidsByLocation[location], pids.count > 1 {
                items[idx].ambiguities.append(.sharedLocation(location, pids: pids.sorted()))
            }
            if let key = items[idx].key, key.isPositionallyNamed, let location = key.location,
               (index.positionalCountByLocation[location] ?? 0) > 1 && (drawnByLocation[location] ?? 0) != 1 {
                // An exact mapping that pairs this very drawn item with the key lifts the ambiguity.
                let certain = mappings[location] ?? {
                    let computed = UnnamedItems.mapping(at: location, index: index)
                    mappings[location] = computed
                    return computed
                }()
                if !certain.isExact || certain.keys[items[idx].item.childIndex] != key {
                    items[idx].ambiguities.append(.positionalName(key))
                }
            }
        }
    }
}
