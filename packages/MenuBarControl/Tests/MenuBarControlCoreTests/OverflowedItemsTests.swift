import CoreGraphics
import Foundation
import Testing
@testable import MenuBarControlCore

/// Items behind macOS's overflow are named by the keys their app's visible items leave over.
@Suite struct OverflowedItemsTests {
    static let clock = DrawnItem(kind: .systemItem, frame: CGRect(x: 1400, y: 0, width: 200, height: 24), ownerPID: 1, identifier: "com.apple.menuextra.clock", childIndex: 0)
    static let chevron = DrawnItem(kind: .overflowIndicator, frame: CGRect(x: 1082, y: 0, width: 18, height: 24), ownerPID: 1,
                                   identifier: ItemResolver.overflowIndicatorIdentifier, childIndex: 1)

    static func stats(_ x: CGFloat, width: CGFloat = 47, child: Int, pid: Int32 = 40) -> DrawnItem {
        DrawnItem(kind: .statusItem, frame: CGRect(x: x, y: 0, width: width, height: 24), ownerPID: pid, bundleID: "eu.example.meters",
                  bundlePath: "/Applications/Meters.app", executableName: "Meters", childIndex: child)
    }

    /// Two of the app's items on the bar right of the chevron, two stacked behind it; the table keys all four.
    static func bar(pid: Int32 = 40) -> MenuBarSnapshot {
        MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [
            clock, chevron, stats(1052.5, child: 2, pid: pid), stats(1057.5, width: 42, child: 3, pid: pid),
            stats(1306, child: 4, pid: pid), stats(1353, child: 5, pid: pid),
        ])
    }

    static let table = PositionTable(raw: [
        "module:Clock": .real(0), "status:eu.example.meters::CPU_mini": .real(200), "status:eu.example.meters::RAM_mini": .real(247),
        "status:eu.example.meters::GPU_mini": .real(294), "status:eu.example.meters::Disk_mini": .real(341),
    ])

    @Test func namesTheOverflowedItemsByTheKeysTheVisibleOnesLeave() {
        let listed = OverflowedItems.listed(snapshot: Self.bar(), table: Self.table)
        #expect(Set(listed.map(\.key.rawValue)) == ["status:eu.example.meters::GPU_mini", "status:eu.example.meters::Disk_mini"])
        #expect(Set(listed.map(\.ownerPID)) == [40])
        #expect(Set(listed.map(\.frame.minX)) == [1052.5, 1057.5])
        #expect(listed.allSatisfy { $0.appDrawnCount == 4 })
    }

    @Test func aStaleKeyMakesTheCountDisagreeAndListsNothing() {
        var raw = Self.table.raw
        raw["status:eu.example.meters::Old"] = .real(900)
        #expect(OverflowedItems.listed(snapshot: Self.bar(), table: PositionTable(raw: raw)).isEmpty)
    }

    @Test func anAppWithoutKeysListsNothing() {
        #expect(OverflowedItems.listed(snapshot: Self.bar(), table: PositionTable(raw: ["module:Clock": .real(0)])).isEmpty)
    }

    @Test func aBarWithoutAnOverflowListsNothing() {
        let snapshot = MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [Self.clock, Self.stats(1306, child: 2), Self.stats(1353, child: 3)])
        #expect(OverflowedItems.listed(snapshot: snapshot, table: Self.table).isEmpty)
    }
}
