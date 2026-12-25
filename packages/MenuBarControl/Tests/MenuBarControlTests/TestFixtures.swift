import Foundation
import Synchronization
@testable import MenuBarControl
@testable import MenuBarControlCore

/// One value behind a lock, for closures that run on another thread or outlive the call.
final class LockedBox<Value: Sendable>: Sendable {
    private let storage: Mutex<Value>
    init(_ value: Value) { storage = Mutex(value) }
    func get() -> Value { storage.withLock { $0 } }
    func set(_ value: Value) { storage.withLock { $0 = value } }
    @discardableResult func increment() -> Int where Value == Int { storage.withLock { $0 += 1; return $0 } }
    func append<Element>(_ element: Element) where Value == [Element] { storage.withLock { $0.append(element) } }
}

/// Control Center's list with these apps, in bundle ID order.
func list(_ allowed: [String: Bool]) -> TrackedApplications {
    TrackedApplications(pairs: allowed.sorted { $0.key < $1.key }.map { bundleID, isAllowed in
        .init(key: .dictionary(["bundle": .dictionary(["_0": .string(bundleID)])]), value: .dictionary(["isAllowed": .bool(isAllowed)]))
    })
}

/// An in-memory position table for the suites that test its store.
protocol PositionTableSuite {}

extension PositionTableSuite {
    var container: PreferenceContainer { .menuBar(home: "/nonexistent") }
    func key(_ name: String) -> ItemKey { ItemKey("status:com.example.\(name.lowercased())::\(name)") }

    func table(_ values: [String: Double], cc: Double = 151, extra: [String: PlistValue] = [:]) -> [String: PlistValue] {
        var raw: [String: PlistValue] = ["module:Clock": .real(0), "module:BentoBox-0": .real(cc)]
        for (name, value) in values { raw[key(name).rawValue] = .real(value) }
        return raw.merging(extra) { $1 }
    }

    func makeStore(_ raw: [String: PlistValue], directory: URL? = nil) -> (InMemoryPreferences, PositionTableStore, URL) {
        let directory = directory ?? FileManager.default.temporaryDirectory.appendingPathComponent("mbc-table-\(UUID().uuidString)")
        let preferences = InMemoryPreferences([container: [PositionTable.preferenceKey: .dictionary(raw)]])
        let store = PositionTableStore(preferences: preferences, container: container,
                                       journal: JournalStore(url: directory.appendingPathComponent("journal.json"), lock: testLock))
        return (preferences, store, directory)
    }

    /// Sets (or, with nil, removes) entries as MenuBarAgent or the user would.
    func external(_ preferences: InMemoryPreferences, _ changes: [String: Double?]) {
        var raw = preferences.externalRead(PositionTable.preferenceKey, in: container)?.dictionaryValue ?? [:]
        for (name, value) in changes { raw[key(name).rawValue] = value.map(PlistValue.real) }
        preferences.externalWrite(.dictionary(raw), forKey: PositionTable.preferenceKey, in: container)
    }

    func order(_ store: PositionTableStore, _ names: [String]) throws -> [String] {
        let keys = names.map(key)
        return try store.read().leftToRight.map(\.key).filter(keys.contains).map { $0.rawValue.components(separatedBy: "::").last! }
    }

    func drawn(_ names: [String]) -> Set<ItemKey> { Set(names.map(key)).union([.clock, ItemKey("module:BentoBox-0")]) }
}
