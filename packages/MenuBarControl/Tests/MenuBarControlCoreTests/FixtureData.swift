import Foundation
@testable import MenuBarControlCore

/// Recorded on macOS 27.2.1 (26B131) on 2026-11-23 and anonymized: real structure and values, fictional names.
enum FixtureData {
    static func url(_ name: String) -> URL {
        Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures")!
    }

    static func table() throws -> PositionTable {
        try PositionTable(plist: PlistValue.decode(propertyList: Data(contentsOf: url("position-table.plist"))))
    }

    /// The preference value as cfprefsd returns it: Data wrapping a binary plist.
    static func trackedPlist() throws -> PlistValue {
        try PlistValue.decode(propertyList: Data(contentsOf: url("tracked-applications.plist")))
    }

    static func snapshot() throws -> MenuBarSnapshot {
        try JSONDecoder().decode(MenuBarSnapshot.self, from: Data(contentsOf: url("snapshot.json")))
    }

    static func key(_ raw: String) -> ItemKey { ItemKey(raw) }
}
