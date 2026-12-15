import CoreGraphics
import Foundation

/// The items macOS put behind its overflow, named by their keys (ADR 0014, Decision 3: the order table as an
/// inventory source).
///
/// An app whose items are in the overflow often lists none of them in its own Accessibility tree, only the ones
/// still on the bar, while MenuBarAgent's window keeps a child for each. MenuBarAgent puts an app's leftmost
/// items into the overflow, so its overflowed items are the keys of its location that none of its visible items
/// resolves to. The names are certain when those leftover keys are exactly as many as its overflowed children;
/// which child is which isn't, since the overflow's frames don't give the order.
public enum OverflowedItems {
    public struct Listed: Hashable, Sendable {
        public var ownerPID: Int32
        public var key: ItemKey
        /// The overflowed child's frame in MenuBarAgent's window.
        public var frame: CGRect
        /// How many items the app draws in MenuBarAgent's window, overflowed or not.
        public var appDrawnCount: Int

        public init(ownerPID: Int32, key: ItemKey, frame: CGRect, appDrawnCount: Int) {
            self.ownerPID = ownerPID
            self.key = key
            self.frame = frame
            self.appDrawnCount = appDrawnCount
        }
    }

    /// Every app's overflowed items, by the keys its visible items leave over; nothing for an app whose visible
    /// items aren't all keyed, whose location another process shares, or whose leftover keys don't count up.
    public static func listed(snapshot: MenuBarSnapshot, table: PositionTable) -> [Listed] {
        let index = BarTableIndex(snapshot: snapshot, table: table)
        let bar = ItemResolver.resolve(using: index)
        var statusByLocation: [String: [ResolvedItem]] = [:]
        var overflowed: [Int32: [ResolvedItem]] = [:]
        var locationsByChildIndex: [Int: [String]] = [:]
        locationsByChildIndex.reserveCapacity(index.tableItems.count)
        for indexed in index.tableItems where indexed.item.kind == .statusItem {
            locationsByChildIndex[indexed.item.childIndex] = indexed.locations
        }
        for entry in bar.items where entry.item.kind == .statusItem {
            let locations = locationsByChildIndex[entry.item.childIndex] ?? entry.item.locationCandidates
            for loc in locations {
                statusByLocation[loc, default: []].append(entry)
            }
            if entry.region == .overflow {
                overflowed[entry.item.ownerPID, default: []].append(entry)
            }
        }
        var listed: [Listed] = []
        for (pid, entries) in overflowed.sorted(by: { $0.key < $1.key }) {
            guard let sample = entries.first?.item,
                  let sampleLocations = locationsByChildIndex[sample.childIndex],
                  let location = sampleLocations.first(where: { index.allStatusKeysByLocation[$0] != nil })
            else { continue }
            let atLocation = statusByLocation[location] ?? []
            guard Set(atLocation.map(\.item.ownerPID)) == [pid] else { continue }
            let visible = atLocation.filter { $0.region == .visible }
            guard visible.allSatisfy({ $0.key != nil }) else { continue }
            let taken = Set(visible.compactMap(\.key))
            let leftover = (index.descendingByLocation[location] ?? []).map(\.key).filter { !taken.contains($0) }
            guard leftover.count == entries.count else { continue }
            let frames = entries.map(\.item).sorted { $0.frame.minX != $1.frame.minX ? $0.frame.minX < $1.frame.minX : $0.childIndex < $1.childIndex }
            listed += zip(frames, leftover).map { Listed(ownerPID: pid, key: $1, frame: $0.frame, appDrawnCount: atLocation.count) }
        }
        return listed
    }
}
