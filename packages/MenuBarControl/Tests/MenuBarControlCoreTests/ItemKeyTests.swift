import Foundation
import Testing
@testable import MenuBarControlCore

@Suite struct ItemKeyTests {
    @Test func parsesStatusKeys() {
        #expect(ItemKey("status:com.example.app::Item-0") == .status(location: "com.example.app", name: "Item-0"))
        #expect(ItemKey("status:Some Tool::Main Item") == .status(location: "Some Tool", name: "Main Item"))
        // Only the first separator splits; autosave names may contain "::".
        #expect(ItemKey("status:com.example.app::a::b") == .status(location: "com.example.app", name: "a::b"))
    }

    @Test func parsesModuleAndUnknownKeys() {
        #expect(ItemKey("module:Clock") == .clock)
        #expect(ItemKey("module:BentoBox-0").isControlCenter)
        #expect(ItemKey("status:missing-separator") == .other("status:missing-separator"))
        #expect(ItemKey("status:::name") == .other("status:::name"))
        #expect(ItemKey("module:") == .other("module:"))
        #expect(ItemKey("weird") == .other("weird"))
    }

    @Test func roundTripsEveryRecordedKey() throws {
        for key in try FixtureData.table().raw.keys {
            let parsed = ItemKey(key)
            #expect(parsed.rawValue == key)
            if case .other = parsed { Issue.record("recorded key \(key) did not parse") }
        }
    }

    @Test func pinnedItems() {
        #expect(ItemKey.clock.isPinned)
        #expect(ItemKey("module:BentoBox-0").isPinned)
        #expect(ItemKey("module:BentoBox").isPinned)
        #expect(!ItemKey("module:BentoBoxer").isPinned)
        #expect(!ItemKey("module:WiFi").isPinned)
        #expect(!ItemKey("status:com.example.app::Item-0").isPinned)
    }

    @Test func positionalNames() {
        #expect(ItemKey("status:x::Item-3").unnamedIndex == 3)
        #expect(ItemKey("status:x::Item-3").isPositionallyNamed)
        #expect(ItemKey("status:x::Item-x").unnamedIndex == nil)
        #expect(ItemKey("status:x::MyItem-0").unnamedIndex == nil)
    }

    @Test func locationRule() {
        #expect(ItemLocation.candidates(bundleID: "com.example.a", bundlePath: "/Applications/A.app", executableName: "A")
            == ["com.example.a", "A"])
        #expect(ItemLocation.candidates(bundleID: "com.example.a", bundlePath: "/Applications/Setapp/A.app", executableName: "A")
            == ["com.example.a", "A"])
        #expect(ItemLocation.candidates(bundleID: "com.example.a", bundlePath: "/Users/me/Downloads/A.app", executableName: "A")
            == ["A", "com.example.a"])
        #expect(ItemLocation.candidates(bundleID: nil, bundlePath: nil, executableName: "helper") == ["helper"])
        #expect(!ItemLocation.isUnderApplications("/Applications.app/x"))
        #expect(ItemLocation.isUnderApplications("/Applications/../Applications/A.app"))
    }

    @Test func isUnderApplicationsMatchesStandardizingPathOnEdgeCases() {
        let cases = [
            "/Applications/A.app",
            "/Applications/Setapp/A.app",
            "/Applications/",
            "/Applications",
            "/Applications/.",
            "/Applications/A.app/",
            "/Applications/../Applications/A.app",
            "/Applications/..",
            "/Applications.app/x",
            "/Applications//A.app",
            "/Applications/.hidden.app",
            "/Applications/A..app",
            "/private/Applications/A.app",
            "/Users/dev/Tools/A.app",
            "/System/Applications/Safari.app",
            "~/Applications/A.app",
            "/a/b/../../Applications/A.app",
            "Applications/A.app",
            "",
        ]
        for path in cases {
            let expected = (path as NSString).standardizingPath.hasPrefix("/Applications/")
            #expect(ItemLocation.isUnderApplications(path) == expected, "mismatch for \(path)")
        }
    }

    @Test func statusAndPositionalKeyLookupsMatchFullTableScan() {
        let table = PositionTable(raw: [
            "module:Clock": .real(0),
            "module:BentoBox-0": .real(150),
            "status:com.example.a::Item-0": .real(200),
            "status:com.example.a::Item-1": .real(230),
            "status:com.example.a::Item-x": .real(260),
            "status:com.example.a::Named": .string("non-numeric"),
            "status:com.example.b::": .real(300),
            "status:weird": .real(310),
            "status:Tool:::Item-0": .real(340),
            "status:\u{301}foo::Item-0": .real(350),
        ])
        for location in ["com.example.a", "com.example.b", "com.example.c", "", "a::b", "Clock", "Tool", "Tool:", "\u{301}foo"] {
            let expectedKeys = table.keys.filter { $0.location == location }
            let expectedPositional = expectedKeys.count(where: \.isPositionallyNamed)
            #expect(table.hasStatusKey(at: location) == !expectedKeys.isEmpty, "hasStatusKey(\(location))")
            #expect(table.statusKeyCount(at: location) == expectedKeys.count, "statusKeyCount(\(location))")
            #expect(table.positionalKeyCount(at: location) == expectedPositional, "positionalKeyCount(\(location))")
            let expectedEntries = table.leftToRight.filter { $0.key.location == location }
            let actualEntries = table.entries(forLocation: location)
            #expect(actualEntries.map(\.key) == expectedEntries.map(\.key), "entries keys(\(location))")
            #expect(actualEntries.map(\.value) == expectedEntries.map(\.value), "entries values(\(location))")
        }
    }
}
