import CoreGraphics
import Foundation
import Testing
@testable import MenuBarControlCore

@Suite struct ItemResolverTests {
    @Test func resolvesEveryRecordedItemExactly() throws {
        let bar = try ItemResolver.resolve(FixtureData.snapshot(), table: FixtureData.table())
        #expect(bar.items.count == 20)
        #expect(bar.others.map(\.kind).sorted { $0.rawValue < $1.rawValue } == [.liveActivity, .overflowIndicator])
        for item in bar.items {
            #expect(item.isUnambiguous, "\(item.item.childIndex): \(item.ambiguities)")
            #expect(item.predictedValue == item.tableValue)
        }
        #expect(bar.leftToRight.map(\.rawValue) == [
            "status:com.example.app12::Item-0",
            "status:HelperLauncher::Main Item",
            "status:com.example.meters::Battery_battery",
            "status:com.example.app11::Item-0",
            "status:com.example.app13::Item-0",
            "status:com.example.app16::Item-0",
            "status:com.example.app10::uuid-21",
            "status:com.example.app22::Item-0",
            "status:com.example.meters::Disk_mini",
            "status:com.example.meters::GPU_mini",
            "status:com.example.meters::RAM_mini",
            "status:com.example.meters::CPU_mini",
            "status:com.example.meters::Sensors_sensors",
            "status:com.example.assistant::Item-0",
            "status:com.example.dictation::Item-0",
            "module:WiFi", "module:Battery", "module:FocusModes", "module:BentoBox-0", "module:Clock",
        ])
        #expect(bar.item(for: ItemKey("status:com.example.app22::Item-0"))?.region == .overflow)
        #expect(bar.item(for: ItemKey("module:Clock"))?.region == .visible)
    }

    @Test func placementQueries() throws {
        let bar = try ItemResolver.resolve(FixtureData.snapshot(), table: FixtureData.table())
        let dictation = ItemKey("status:com.example.dictation::Item-0"), wifi = ItemKey("module:WiFi")
        #expect(bar.isPlaced(dictation, .before, wifi) == true)
        #expect(bar.isPlaced(wifi, .after, dictation) == true)
        #expect(bar.isPlaced(wifi, .before, dictation) == false)
        #expect(bar.isPlaced(ItemKey("status:none::x"), .before, wifi) == nil)
    }

    /// MenuBarAgent does not always normalize after a write: an owner with as many keys as drawn items is
    /// still matched by rank, without a value match.
    @Test func unnormalizedValuesStillMatchByRank() throws {
        var table = try FixtureData.table()
        table = table.applying([PositionChange(key: ItemKey("status:com.example.dictation::Item-0"), from: 247, to: 338)])
        let bar = ItemResolver.resolve(try FixtureData.snapshot(), table: table)
        let item = bar.item(for: ItemKey("status:com.example.dictation::Item-0"))!
        #expect(item.ambiguities.isEmpty)
        #expect(item.predictedValue == 247 && item.tableValue == 338)
    }

    /// With a stale key of the same owner in the table, only an exact value match is trusted.
    @Test func staleKeysNeedAnExactValue() throws {
        var table = try FixtureData.table()
        table = table.applying([PositionChange(key: ItemKey("status:com.example.dictation::Item-0"), from: 247, to: 338),
                                PositionChange(key: ItemKey("status:com.example.dictation::old"), from: nil, to: 700)])
        let bar = ItemResolver.resolve(try FixtureData.snapshot(), table: table)
        let item = bar.item(for: ItemKey("status:com.example.dictation::Item-0"))!
        #expect(item.ambiguities == [.valueMismatch(predicted: 247, table: 338)])
    }

    /// Should 11: several items of one app matched by rank, with a value that disagrees with the drawn position.
    @Test func multiItemRankMatchWithDisagreeingValueIsFlagged() throws {
        var table = try FixtureData.table()
        let cpu = ItemKey("status:com.example.meters::CPU_mini")
        table = table.applying([PositionChange(key: cpu, from: 359, to: 380)])
        let bar = ItemResolver.resolve(try FixtureData.snapshot(), table: table)
        #expect(bar.item(for: cpu)?.ambiguities == [.valueMismatch(predicted: 359, table: 380)])
        #expect(bar.item(for: ItemKey("status:com.example.meters::RAM_mini"))?.ambiguities.isEmpty == true)
    }

    /// Stale `Item-N` keys do not make a single-item app ambiguous forever.
    @Test func staleUnnamedKeysDoNotBlockASingleItemApp() throws {
        var table = try FixtureData.table()
        table = table.applying([PositionChange(key: ItemKey("status:com.example.app11::Item-1"), from: nil, to: 990)])
        let snapshot = try FixtureData.snapshot()
        #expect(ItemResolver.identityConflicts(of: ItemKey("status:com.example.app11::Item-0"), table: table, snapshot: snapshot).isEmpty)
        #expect(ItemResolver.identityConflicts(of: ItemKey("status:LocalBuild::Item-0"), table: table, snapshot: snapshot) == [.positionalName(ItemKey("status:LocalBuild::Item-0"))])
    }

    @Test func identityConflictsIgnoreWhatIsDrawn() throws {
        let table = try FixtureData.table()
        let snapshot = try FixtureData.snapshot()
        #expect(ItemResolver.identityConflicts(of: ItemKey("status:LocalBuild::Item-1"), table: table, snapshot: snapshot) == [.positionalName(ItemKey("status:LocalBuild::Item-1"))])
        #expect(ItemResolver.identityConflicts(of: ItemKey("status:com.example.app11::Item-0"), table: table, snapshot: snapshot).isEmpty)
    }

    @Test func signaturesComeFromAXAlone() throws {
        let snapshot = try FixtureData.snapshot()
        let meters = snapshot.items.filter { $0.bundleID == "com.example.meters" }
        #expect(Set(meters.map(\.signature)).count < meters.count)  // same owner, no labels, equal widths: not unique
        #expect(snapshot.items.first { $0.identifier == "com.apple.menuextra.clock" }?.signature == "1130|Clock|151")
    }

    @Test func sharedLocationIsAmbiguous() {
        let table = PositionTable(raw: ["module:Clock": .real(0), "status:tool::Item-0": .real(100), "status:tool::other": .real(130)])
        let snapshot = MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [
            DrawnItem(kind: .systemItem, frame: CGRect(x: 900, y: 0, width: 100, height: 24), ownerPID: 1, childIndex: 0),
            DrawnItem(kind: .statusItem, frame: CGRect(x: 870, y: 0, width: 30, height: 24), ownerPID: 10, bundlePath: "/tmp/a/tool.app", executableName: "tool", childIndex: 1),
            DrawnItem(kind: .statusItem, frame: CGRect(x: 840, y: 0, width: 30, height: 24), ownerPID: 11, bundlePath: "/tmp/b/tool.app", executableName: "tool", childIndex: 2),
        ])
        let bar = ItemResolver.resolve(snapshot, table: table)
        let items = bar.items.filter { $0.item.kind == .statusItem }
        #expect(items.count == 2)
        #expect(items.allSatisfy { $0.ambiguities.contains(.sharedLocation("tool", pids: [10, 11])) })
    }

    /// Drawn where the table doesn't say (130 and 160 against drawn distances 100 and 130), the keys can't be
    /// paired by rank (UnnamedItems).
    @Test func positionalNamesAreAmbiguousWhenAnAppHasSeveral() {
        let table = PositionTable(raw: ["module:Clock": .real(0), "status:com.example.a::Item-0": .real(130), "status:com.example.a::Item-1": .real(160)])
        let snapshot = MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [
            DrawnItem(kind: .systemItem, frame: CGRect(x: 900, y: 0, width: 100, height: 24), ownerPID: 1, childIndex: 0),
            DrawnItem(kind: .statusItem, frame: CGRect(x: 870, y: 0, width: 30, height: 24), ownerPID: 10, bundleID: "com.example.a", bundlePath: "/Applications/A.app", childIndex: 1),
            DrawnItem(kind: .statusItem, frame: CGRect(x: 840, y: 0, width: 30, height: 24), ownerPID: 10, bundleID: "com.example.a", bundlePath: "/Applications/A.app", childIndex: 2),
        ])
        let bar = ItemResolver.resolve(snapshot, table: table)
        #expect(bar.item(for: ItemKey("status:com.example.a::Item-0"))?.ambiguities.contains(.positionalName(ItemKey("status:com.example.a::Item-0"))) == true)
        #expect(bar.item(for: ItemKey("status:com.example.a::Item-1"))?.ambiguities.contains(.positionalName(ItemKey("status:com.example.a::Item-1"))) == true)
    }

    @Test func midChangeReadsAreNotSettled() throws {
        var snapshot = try FixtureData.snapshot()
        #expect(snapshot.isSettled)
        snapshot.items[0].frame.size.width = 0
        #expect(!snapshot.isSettled)
        #expect(!MenuBarSnapshot(agentPID: 1, barFrame: nil, items: []).isSettled)
    }

    @Test func mergesEntriesAcrossDualLocationCandidatesInAscendingOrder() {
        // An app with keys recorded under both its bundle ID and its executable name merges both buckets in value order.
        let table = PositionTable(raw: [
            "module:Clock": .real(0),
            "status:com.example.dual::Primary": .real(100),
            "status:DualApp::Secondary": .real(130),
        ])
        let snapshot = MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [
            DrawnItem(kind: .systemItem, frame: CGRect(x: 900, y: 0, width: 100, height: 24), ownerPID: 1,
                      identifier: "com.apple.menuextra.clock", childIndex: 0),
            DrawnItem(kind: .statusItem, frame: CGRect(x: 870, y: 0, width: 30, height: 24), ownerPID: 20,
                      bundleID: "com.example.dual", bundlePath: "/Applications/DualApp.app", executableName: "DualApp", childIndex: 1),
            DrawnItem(kind: .statusItem, frame: CGRect(x: 840, y: 0, width: 30, height: 24), ownerPID: 20,
                      bundleID: "com.example.dual", bundlePath: "/Applications/DualApp.app", executableName: "DualApp", childIndex: 2),
        ])
        let bar = ItemResolver.resolve(snapshot, table: table)
        #expect(bar.item(for: ItemKey("status:com.example.dual::Primary"))?.item.childIndex == 1)
        #expect(bar.item(for: ItemKey("status:DualApp::Secondary"))?.item.childIndex == 2)
        #expect(bar.items.allSatisfy { $0.isUnambiguous })
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity, .greatestFiniteMagnitude])
    func invalidPositionsNeverMakeAFoldedItemActionable(_ value: Double) throws {
        let table = PositionTable(raw: [
            "module:Clock": .real(0),
            "status:foo::Wrong": .real(value),
            "status:foo::Stale": .real(1),
        ])
        let snapshot = MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [
            DrawnItem(kind: .systemItem, frame: CGRect(x: 900, y: 0, width: 100, height: 24), ownerPID: 1, childIndex: 0),
            DrawnItem(kind: .overflowIndicator, frame: CGRect(x: 850, y: 0, width: 18, height: 24), ownerPID: 1, childIndex: 1),
            DrawnItem(kind: .statusItem, frame: CGRect(x: 800, y: 0, width: 24, height: 24), ownerPID: 10, executableName: "foo", childIndex: 2),
        ])
        let bar = ItemResolver.resolve(snapshot, table: table)
        let folded = try #require(bar.items.first { $0.region == .overflow })
        #expect(folded.key == nil)
        #expect(!folded.isUnambiguous)
        #expect(OverflowedItems.listed(snapshot: snapshot, table: table).isEmpty)
        #expect(table.leftToRight.isEmpty)
        #expect(table[ItemKey("status:foo::Stale")] == nil)
        #expect(table.raw["status:foo::Wrong"]?.number?.bitPattern == value.bitPattern)
        let repaired = table.applying([PositionChange(key: ItemKey("status:foo::Wrong"), from: value, to: 100)])
        #expect(repaired.leftToRight.count == 3)
    }

    @Test func overflowDFSChainsLongestMatchingPrefixWhenTailIsUnnormalized() {
        let table = PositionTable(raw: [
            "module:Clock": .real(0),
            "status:com.example.ovf0::Item-0": .real(100),
            "status:com.example.ovf0::Stale": .real(900),
            "status:com.example.ovf1::Item-0": .real(124),
            "status:com.example.ovf1::Stale": .real(930),
            "status:com.example.ovf2::Item-0": .real(500),
            "status:com.example.ovf2::Stale": .real(960),
        ])
        let snapshot = MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [
            DrawnItem(kind: .systemItem, frame: CGRect(x: 900, y: 0, width: 100, height: 24), ownerPID: 1,
                      identifier: "com.apple.menuextra.clock", childIndex: 0),
            DrawnItem(kind: .overflowIndicator, frame: CGRect(x: 850, y: 0, width: 18, height: 24), ownerPID: 1,
                      identifier: ItemResolver.overflowIndicatorIdentifier, childIndex: 1),
            DrawnItem(kind: .statusItem, frame: CGRect(x: 800, y: 0, width: 24, height: 24), ownerPID: 10,
                      bundleID: "com.example.ovf0", bundlePath: "/Applications/Ovf0.app", childIndex: 2),
            DrawnItem(kind: .statusItem, frame: CGRect(x: 800, y: 0, width: 24, height: 24), ownerPID: 11,
                      bundleID: "com.example.ovf1", bundlePath: "/Applications/Ovf1.app", childIndex: 3),
            DrawnItem(kind: .statusItem, frame: CGRect(x: 800, y: 0, width: 24, height: 24), ownerPID: 12,
                      bundleID: "com.example.ovf2", bundlePath: "/Applications/Ovf2.app", childIndex: 4),
        ])
        let bar = ItemResolver.resolve(snapshot, table: table)
        #expect(bar.item(for: ItemKey("status:com.example.ovf0::Item-0"))?.predictedValue == 100)
        #expect(bar.item(for: ItemKey("status:com.example.ovf1::Item-0"))?.predictedValue == 124)
        let unchained = bar.items.first { $0.item.childIndex == 4 }
        #expect(unchained?.key == nil)
        #expect(unchained?.ambiguities.contains(.overflowOrderUnknown) == true)
    }

    @Test func precomputedOverflowCutMatchesSnapshotOverload() throws {
        let snapshot = try FixtureData.snapshot()
        let cut = ItemResolver.overflowCut(of: snapshot)
        #expect(cut != nil)
        for item in snapshot.items {
            #expect(ItemResolver.isInOverflow(item, overflowCut: cut) == ItemResolver.isInOverflow(item, of: snapshot))
        }
    }
}
