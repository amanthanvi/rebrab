import Foundation
import Testing
@testable import MenuBarControlCore

@Suite struct PositionPlannerTests {
    let dictation = ItemKey("status:com.example.dictation::Item-0")
    let assistant = ItemKey("status:com.example.assistant::Item-0")
    let sensors = ItemKey("status:com.example.meters::Sensors_sensors")
    let cpu = ItemKey("status:com.example.meters::CPU_mini")
    let focus = ItemKey("module:FocusModes")
    let controlCenter = ItemKey("module:BentoBox-0")

    func present() throws -> Set<ItemKey> {
        try ItemResolver.resolve(FixtureData.snapshot(), table: FixtureData.table()).presentKeys
    }

    @Test func floorIsControlCenter() throws {
        #expect(try FixtureData.table().floor == 151)
        #expect(PositionTable().floor == 0)
    }

    @Test func movesBeforeBetweenAnchorAndItsLeftNeighbor() throws {
        let table = try FixtureData.table()
        let changes = try PositionPlanner.move(dictation, .before, sensors, in: table, present: present())
        // Sensors is 317, CPU (its left neighbor on the bar) 359: the midpoint, as a whole number.
        #expect(changes == [PositionChange(key: dictation, from: 247, to: 338)])
    }

    @Test func movesAfterStaysAboveControlCenter() throws {
        let table = try FixtureData.table()
        let changes = try PositionPlanner.move(assistant, .after, focus, in: table, present: present())
        // Between Focus (177) and the stale Sound entry (169.5): neighbours count every key, drawn or not.
        #expect(changes == [PositionChange(key: assistant, from: 279, to: 173)])
        #expect(changes[0].to! > table.floor)
    }

    @Test func alreadyPlacedWritesNothing() throws {
        let table = try FixtureData.table()
        #expect(try PositionPlanner.move(dictation, .before, ItemKey("module:WiFi"), in: table, present: present()).isEmpty)
        #expect(try PositionPlanner.move(ItemKey("module:WiFi"), .after, dictation, in: table, present: present()).isEmpty)
    }

    @Test func refusesPinnedItemsAndPlaces() throws {
        let table = try FixtureData.table()
        #expect(throws: PlanError.pinned(.clock)) { try PositionPlanner.move(.clock, .before, dictation, in: table) }
        #expect(throws: PlanError.pinned(controlCenter)) { try PositionPlanner.move(controlCenter, .after, dictation, in: table) }
        #expect(throws: PlanError.pinned(controlCenter)) { try PositionPlanner.move(dictation, .after, controlCenter, in: table) }
        #expect(throws: PlanError.pinned(.clock)) { try PositionPlanner.move(dictation, .before, .clock, in: table) }
        #expect(throws: PlanError.pinned(.clock)) { try PositionPlanner.move(dictation, .after, .clock, in: table) }
        // Directly left of Control Center is allowed.
        let changes = try PositionPlanner.move(dictation, .before, controlCenter, in: table, present: present())
        #expect(changes.count == 1 && changes[0].to! > 151 && changes[0].to! < 177)
    }

    @Test func refusesUnknownAndSelf() throws {
        let table = try FixtureData.table()
        #expect(throws: PlanError.unknownKey(ItemKey("status:none::x"))) {
            try PositionPlanner.move(ItemKey("status:none::x"), .before, dictation, in: table)
        }
        #expect(throws: PlanError.sameItem(dictation)) { try PositionPlanner.move(dictation, .before, dictation, in: table) }
    }

    @Test func noRoomRespacesTowardTheLeadingEnd() throws {
        let table = PositionTable(raw: ["module:Clock": .real(0), "module:BentoBox-0": .real(100),
                                        "status:a::A": .real(300), "status:b::B": .real(301), "status:c::C": .real(250)])
        // No whole number between 300 and 301: the neighbour range is respaced toward the open leading end.
        #expect(try PositionPlanner.move(ItemKey("status:c::C"), .before, ItemKey("status:a::A"), in: table)
            == [PositionChange(key: ItemKey("status:b::B"), from: 301, to: 340), PositionChange(key: ItemKey("status:c::C"), from: 250, to: 320)])
    }

    @Test func leftmostAnchorGetsTheNextWholeNumber() throws {
        let table = PositionTable(raw: ["module:Clock": .real(0), "module:BentoBox-0": .real(100),
                                        "status:a::A": .real(300.5), "status:c::C": .real(250)])
        #expect(try PositionPlanner.move(ItemKey("status:c::C"), .before, ItemKey("status:a::A"), in: table)
            == [PositionChange(key: ItemKey("status:c::C"), from: 250, to: 301)])
    }

    /// Every allowed move of a drawn item puts it exactly where asked among all keys, keeps every other key's
    /// relative order, writes only whole numbers above Control Center, and creates no tie. One change unless
    /// there was no room (then neighbours are respaced).
    @Test func everyPlannedMoveIsMinimalWholeAndCorrect() throws {
        let table = try FixtureData.table()
        let present = try present()
        let movable = present.filter { !$0.isPinned }.sorted()
        var planned = 0, respaced = 0
        for item in movable {
            for anchor in present.sorted() where anchor != item {
                for placement in Placement.allCases {
                    guard let changes = try? PositionPlanner.move(item, placement, anchor, in: table, present: present), !changes.isEmpty else { continue }
                    planned += 1
                    if changes.count > 1 { respaced += 1 }
                    #expect(changes.contains { $0.key == item })
                    #expect(changes.allSatisfy { $0.isWritable && $0.to! > table.floor })
                    let after = table.applying(changes)
                    let order = after.leftToRight.map(\.key)
                    let i = order.firstIndex(of: item)!, a = order.firstIndex(of: anchor)!
                    #expect(placement == .before ? i < a : a < i, "\(item) \(placement) \(anchor)")
                    let drawnOrder = order.filter(present.contains)
                    let di = drawnOrder.firstIndex(of: item)!, da = drawnOrder.firstIndex(of: anchor)!
                    #expect(placement == .before ? di + 1 == da : da + 1 == di, "\(item) \(placement) \(anchor) among drawn")
                    #expect(table.leftToRight.map(\.key).filter { $0 != item } == order.filter { $0 != item })
                    for change in changes { #expect(!after.raw.contains { $0.key != change.key.rawValue && $0.value.number == change.to }) }
                }
            }
        }
        #expect(planned > 300)
        #expect(respaced < planned / 4)
    }

    @Test func orderKeepsTheLongestRunAndMovesTheRest() throws {
        let table = try FixtureData.table()
        let desired = [ItemKey("status:com.example.meters::Disk_mini"), ItemKey("status:com.example.meters::GPU_mini"),
                       dictation, ItemKey("status:com.example.meters::RAM_mini"), cpu, sensors, assistant, focus]
        let changes = try PositionPlanner.order(desired, in: table)
        // Disk, GPU, RAM, CPU, Sensors, Assistant, Focus are already decreasing; only dictation moves.
        #expect(changes.map(\.key) == [dictation])
        let after = table.applying(changes)
        let values = desired.map { after[$0]! }
        #expect(values == values.sorted(by: >))
        #expect(changes.allSatisfy { $0.isWritable })
    }

    @Test func orderReversal() throws {
        let table = try FixtureData.table()
        let keys = [assistant, sensors, cpu, ItemKey("status:com.example.meters::RAM_mini")]
        let changes = try PositionPlanner.order(keys, in: table)
        #expect(changes.count == 3)
        let after = table.applying(changes)
        let values = keys.map { after[$0]! }
        #expect(values == values.sorted(by: >) && Set(values).count == values.count)
        #expect(values.allSatisfy { $0 > table.floor && $0 == $0.rounded() })
    }

    @Test func orderRefusesPinnedAndDuplicates() throws {
        let table = try FixtureData.table()
        #expect(throws: PlanError.pinned(.clock)) { try PositionPlanner.order([dictation, .clock], in: table) }
        #expect(throws: PlanError.duplicateInOrder(dictation)) { try PositionPlanner.order([dictation, assistant, dictation], in: table) }
    }

    @Test func spreadFitsTightGaps() throws {
        #expect(try PositionPlanner.spread(1, between: 10, and: 12, for: dictation) == [11])
        #expect(try PositionPlanner.spread(2, between: 10, and: 13, for: dictation) == [12, 11])
        #expect(throws: PlanError.self) { try PositionPlanner.spread(2, between: 10, and: 12, for: dictation) }
        #expect(try PositionPlanner.spread(2, between: 169.5, and: nil, for: dictation) == [209, 189])
    }

    @Test func applyingKeepsEveryOtherEntryExactly() throws {
        let table = try FixtureData.table()
        let after = table.applying([PositionChange(key: dictation, from: 247, to: 338)])
        for (key, value) in table.raw where key != dictation.rawValue { #expect(after.raw[key] == value) }
        #expect(after.raw[dictation.rawValue] == .real(338))
    }
}
