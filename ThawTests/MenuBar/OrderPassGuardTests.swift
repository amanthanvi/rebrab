//
//  OrderPassGuardTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

/// An order write never moves a key past one outside its plan against the order, and an explicit Layout edit
/// never writes, or plans around, a hidden item the user didn't move (ADR 0014, M1 notes). The tables are the
/// live S3 rerun's: GC1, Rebrab's icon (here N), FocusModes, B's two Item-N keys, A, D and WiFi at their values;
/// the user's items are stand-ins.
/// On a scratch store: a placement notes the user's move in a swap's memory (SwapController.noteMovedByUser), which is
/// in Defaults, so without the trait it wrote whichever scratch store another suite's test held (#152's flake).
@MainActor
@Suite(.serialized, .scratchDefaults)
struct OrderPassGuardTests {
    /// The live table's fixture, Apple and pinned values.
    private static let liveValues: [String: Double] = [
        "module:Clock": 0, "module:BentoBox-0": 146.5, "module:FocusModes": 198.5, "module:WiFi": 220.5,
        "status:com.example.a::GA1": 226, "status:com.example.a::GA2": 228, "status:com.example.a::GA3": 230,
        "status:com.example.b::Item-0": 232, "status:com.example.b::Item-1": 234,
    ]

    // MARK: The live S3 steps, through the store

    @Test("S3 step 1: stepping C left past N writes C only; D, hidden at its snapshot's place among drawn items, stays")
    func hiddenUnmovedItemStaysPut() throws {
        let table = Self.liveValues.merging([
            "status:com.example.u1::U1": 542.5, "status:com.example.u2::U2": 495.5, "status:com.example.w::W": 242.5,
            "status:com.example.n::N": 241, "status:com.example.p::P": 237, "status:com.example.c::GC1": 236,
            "status:com.example.d::D": 238,
        ]) { $1 }
        // Drawn left to right as the table orders them; D isn't drawn (an app outside /Applications while A is hidden).
        let drawn: [String: Double] = ["u1": 1000, "u2": 1030, "w": 1060, "n": 1090, "p": 1120, "c": 1150]
        let (store, preferences, directory) = make(table, bar: Bar(apps: drawn))
        defer { try? FileManager.default.removeItem(at: directory) }
        let u1 = app("u1", "U1", x: 1000), u2 = app("u2", "U2", x: 1030), w = app("w", "W", x: 1060)
        let n = app("n", "N", x: 1090), p = app("p", "P", x: 1120), c = app("c", "GC1", x: 1150)
        // Layout lists D at its retained snapshot's x, between U1 and U2.
        let d = app("d", "D", x: 1015)
        let live = [u1, u2, w, n, p, c, d]
        let written = ExplicitLayoutEdit.perform {
            EditScope.$moved.withValue([MenuBarItemTag.canonicalPersistentIdentifier(c.uniqueIdentifier)]) {
                holding { store.applyOrder(desiredOrder: [u1, d, u2, w, c, n, p].map(\.uniqueIdentifier), liveItems: live, experimentalSystemItemHiding: false) }
            }
        }
        #expect(written == ["status:com.example.c::GC1"])
        #expect(value("status:com.example.d::D", in: preferences) == 238, "D isn't written")
        #expect(value("status:com.example.c::GC1", in: preferences) == 242, "C lands between W and N")
    }

    @Test("S3 step 2: stepping C right of N lands it next to N, left of B's items, not past them and WiFi")
    func planDoesNotOvershootOutsideKeys() throws {
        let table = Self.liveValues.merging([
            "status:com.example.w::W": 242.5, "status:com.example.c::GC1": 242, "status:com.example.n::N": 241,
            "status:com.example.d::D": 238,
        ]) { $1 }
        let (store, preferences, directory) = make(table, bar: Bar(apps: ["w": 1100, "c": 1130, "n": 1160], b: [1190, 1220], focus: true))
        defer { try? FileManager.default.removeItem(at: directory) }
        let w = app("w", "W", x: 1100), c = app("c", "GC1", x: 1130), n = app("n", "N", x: 1160)
        // B's items (Item-1 left of Item-0) can't be keyed for certain: the plan leaves them out.
        let b1 = app("b", "Item-1", x: 1190), b0 = app("b", "Item-0", x: 1220)
        let focus = system("com.apple.menuextra.focusmode", x: 1350, width: 22)
        let clock = system("com.apple.menuextra.clock", x: 1401.5, width: 198.5)
        let live = [w, c, n, b1, b0, focus, clock]
        let written = ExplicitLayoutEdit.perform {
            EditScope.$moved.withValue([MenuBarItemTag.canonicalPersistentIdentifier(c.uniqueIdentifier)]) {
                holding { store.applyOrder(desiredOrder: [w, n, c, b1, b0, focus, clock].map(\.uniqueIdentifier), liveItems: live, experimentalSystemItemHiding: false) }
            }
        }
        #expect(written == ["status:com.example.c::GC1"])
        let landed = try #require(value("status:com.example.c::GC1", in: preferences))
        #expect(landed > 234 && landed < 241, "right of N, left of B's Item-1 (234); landed at \(landed)")
        #expect(value("status:com.example.b::Item-1", in: preferences) == 234)
    }

    @Test("B's Item-N items are placed by their keys even with another display's bounds, so C still stops at B")
    func itemNItemsPlacedByKey() throws {
        let table = Self.liveValues.merging([
            "status:com.example.w::W": 242.5, "status:com.example.c::GC1": 242, "status:com.example.n::N": 241,
        ]) { $1 }
        let (store, preferences, directory) = make(table, bar: Bar(apps: ["w": 1100, "c": 1130, "n": 1160], b: [1190, 1220], focus: true))
        defer { try? FileManager.default.removeItem(at: directory) }
        let w = app("w", "W", x: 1100), c = app("c", "GC1", x: 1130), n = app("n", "N", x: 1160)
        // Their cached bounds come from a display to the right, where nothing of B's is drawn.
        let b1 = app("b", "Item-1", x: 3190), b0 = app("b", "Item-0", x: 3220)
        let focus = system("com.apple.menuextra.focusmode", x: 1350, width: 22)
        let clock = system("com.apple.menuextra.clock", x: 1401.5, width: 198.5)
        let live = [w, c, n, b1, b0, focus, clock]
        let positions = try #require(store.readTable())
        #expect(store.barPlaces(among: [b1, b0], in: positions, peers: live).values.allSatisfy { $0 == .bar })
        let written = stepC(store, order: [w, n, c, b1, b0, focus, clock], live: live)
        #expect(written == ["status:com.example.c::GC1"])
        let landed = try #require(value("status:com.example.c::GC1", in: preferences))
        #expect(landed > 234 && landed < 241, "right of N, left of B's Item-1 (234); landed at \(landed)")
    }

    @Test("Without B, WiFi drawn away from its table value has no key to read: C goes next to N, still left of WiFi")
    func unknownDrawnMemberTakesTheFallback() throws {
        let (store, preferences, directory, items) = try withoutB(focusWidth: 30)
        defer { try? FileManager.default.removeItem(at: directory) }
        let positions = try #require(store.readTable())
        let wifi = try #require(items.first { $0.tag.title == "com.apple.menuextra.wifi" })
        #expect(store.placeKey(of: wifi, in: positions, peers: items) == nil, "a nearest-value match is no key")
        #expect(store.plannedKeys(of: items, in: positions, peers: items).hasUnknownMember)
        let written = stepC(store, order: items, live: items)
        #expect(written == ["status:com.example.c::GC1"])
        let landed = try #require(value("status:com.example.c::GC1", in: preferences))
        #expect(landed > 230 && landed < 241, "between N (241) and the next table value below it, A's 230; landed at \(landed)")
    }

    @Test("Without B, with WiFi keyed exactly, nothing in the order is unknown and the planner's spread is taken")
    func knownMembersKeepThePlannersSpread() throws {
        let (store, preferences, directory, items) = try withoutB(focusWidth: 22)
        defer { try? FileManager.default.removeItem(at: directory) }
        let positions = try #require(store.readTable())
        #expect(!store.plannedKeys(of: items, in: positions, peers: items).hasUnknownMember)
        let written = stepC(store, order: items, live: items)
        #expect(written == ["status:com.example.c::GC1"])
        // Spread between N (241) and WiFi (220.5); placing next to N would have given 235.
        #expect(value("status:com.example.c::GC1", in: preferences) == 231)
    }

    // MARK: What the edit moved

    @Test("Live S3 rerun: a one-slot step left past Wispr's Item-0 writes C, not the neighbour it stepped past")
    func leftStepWritesTheMovedKey() throws {
        // B's items are titled B1 and B0, not their Item-N keys: drawn without a key, they send the plan to the fallback.
        let (store, preferences, directory, live) = makeStepBar(c: 236)
        defer { try? FileManager.default.removeItem(at: directory) }
        let byTitle = Dictionary(uniqueKeysWithValues: live.map { ($0.tag.title, $0) })
        let order = ["N", "U1", "GC1", "W", "B1", "B0"].compactMap { byTitle[$0] }
        let written = stepC(store, order: order, live: live)
        #expect(written == ["status:com.example.c::GC1"], "the unmoved W stays")
        #expect(value("status:com.example.w::W", in: preferences) == 242.5)
        let landed = try #require(value("status:com.example.c::GC1", in: preferences))
        #expect(landed > 242.5 && landed < 270, "between W and U1; landed at \(landed)")
    }

    @Test("The mirror step: a one-slot step right past W writes C, landing between W and B")
    func rightStepWritesTheMovedKey() throws {
        let (store, preferences, directory, live) = makeStepBar(c: 250)
        defer { try? FileManager.default.removeItem(at: directory) }
        let byTitle = Dictionary(uniqueKeysWithValues: live.map { ($0.tag.title, $0) })
        let order = ["N", "U1", "W", "GC1", "B1", "B0"].compactMap { byTitle[$0] }
        let written = stepC(store, order: order, live: live)
        #expect(written == ["status:com.example.c::GC1"])
        let landed = try #require(value("status:com.example.c::GC1", in: preferences))
        #expect(landed > 234 && landed < 242.5, "between B's Item-1 and W; landed at \(landed)")
    }

    @Test("Live run 6b: C stepped left past W, with an unkeyed item G left of it, lands between W and G, not past G")
    func leftStepStaysOnTheNearSideOfAnUnknownItem() throws {
        let (store, preferences, directory, live) = makeUnknownBar(c: 236, g: 260)
        defer { try? FileManager.default.removeItem(at: directory) }
        let byTitle = Dictionary(uniqueKeysWithValues: live.map { ($0.tag.title, $0) })
        let written = stepC(store, order: ["P", "ChatGPT", "GC1", "W"].compactMap { byTitle[$0] }, live: live)
        #expect(written == ["status:com.example.c::GC1"])
        let landed = try #require(value("status:com.example.c::GC1", in: preferences))
        #expect(landed > 242.5 && landed < 260, "between W and G's own key; landed at \(landed)")
    }

    @Test("The mirror: C stepped right past W, with an unkeyed item G right of it, lands between W and G")
    func rightStepStaysOnTheNearSideOfAnUnknownItem() throws {
        let (store, preferences, directory, live) = makeUnknownBar(c: 250, g: 230)
        defer { try? FileManager.default.removeItem(at: directory) }
        let byTitle = Dictionary(uniqueKeysWithValues: live.map { ($0.tag.title, $0) })
        let written = stepC(store, order: ["P", "W", "GC1", "ChatGPT"].compactMap { byTitle[$0] }, live: live)
        #expect(written == ["status:com.example.c::GC1"])
        let landed = try #require(value("status:com.example.c::GC1", in: preferences))
        #expect(landed > 230 && landed < 242.5, "between G's own key and W; landed at \(landed)")
    }

    @Test("With an unkeyed item on both sides of the moved key, the edit is refused; with none, it lands as before")
    func unknownItemsOnBothSidesRefuse() throws {
        let table = try PositionTable(plist: .dictionary([
            "module:Clock": .real(0), "status:c::C": .real(400), "status:p::P": .real(300), "status:n::N": .real(100),
        ]))
        let c = ItemKey("status:c::C"), p = ItemKey("status:p::P"), n = ItemKey("status:n::N")
        #expect(throws: MechanismPositionStore.PassesUnknownItem.self) {
            try MechanismPositionStore.orderChanges([p, c, n], in: table, members: [p, c, n], spreads: false, moved: [c], sequence: [p, nil, c, nil, n])
        }
        let changes = try MechanismPositionStore.orderChanges([p, c, n], in: table, members: [p, c, n], spreads: false, moved: [c], sequence: [p, c, n])
        #expect(changes.map(\.key) == [c])
        #expect((changes.first?.to ?? 0) > 100 && (changes.first?.to ?? 0) < 300, "after P, as before")
    }

    @Test("WiFi without a key: C dropped just right of it lands right of it, not short of it")
    func dropJustRightOfAnUnknownItem() throws {
        let (store, preferences, directory, items) = try withoutB(focusWidth: 30)
        defer { try? FileManager.default.removeItem(at: directory) }
        let byTitle = Dictionary(uniqueKeysWithValues: items.map { ($0.tag.title, $0) })
        let order = ["W", "N", "com.apple.menuextra.wifi", "GC1", "com.apple.menuextra.focusmode", "com.apple.menuextra.clock"]
        let written = stepC(store, order: order.compactMap { byTitle[$0] }, live: items)
        #expect(written == ["status:com.example.c::GC1"])
        let landed = try #require(value("status:com.example.c::GC1", in: preferences))
        #expect(landed > 198.5 && landed < 220.5, "between FocusModes and WiFi; landed at \(landed)")
    }

    @Test("The mirror: C put first, left of WiFi without a key, has only that side to land from and is refused")
    func keyPutFirstLeftOfAnUnknownItemIsRefused() throws {
        let (store, preferences, directory, items) = try withoutB(focusWidth: 30)
        defer { try? FileManager.default.removeItem(at: directory) }
        let byTitle = Dictionary(uniqueKeysWithValues: items.map { ($0.tag.title, $0) })
        let order = ["GC1", "com.apple.menuextra.wifi", "W", "N", "com.apple.menuextra.focusmode", "com.apple.menuextra.clock"]
        #expect(stepC(store, order: order.compactMap { byTitle[$0] }, live: items).isEmpty)
        #expect(value("status:com.example.c::GC1", in: preferences) == 242)
    }

    @Test("An edit that moved two keys writes those two, past the unmoved key they stepped over")
    func twoMovedKeysAreTheOnesWritten() throws {
        let table = try PositionTable(plist: .dictionary([
            "module:Clock": .real(0), "status:x::X": .real(300), "status:w::W": .real(280), "status:c::C": .real(260),
            "status:d::D": .real(240),
        ]))
        let x = ItemKey("status:x::X"), w = ItemKey("status:w::W"), c = ItemKey("status:c::C"), d = ItemKey("status:d::D")
        // The planner alone keeps C and D, the longer run, and writes W.
        #expect(try PositionPlanner.order([x, c, d, w], in: table).map(\.key) == [w])
        let changes = try MechanismPositionStore.orderChanges([x, c, d, w], in: table, moved: [c, d])
        #expect(Set(changes.map(\.key)) == [c, d])
        let after = table.applying(changes)
        let order = [x, c, d, w].map { after[$0] ?? -1 }
        #expect(order == order.sorted(by: >), "X, C, D, W left to right")
        // Without a named moved set, as for a profile switch, the longest run stands as before.
        #expect(try MechanismPositionStore.orderChanges([x, c, d, w], in: table).map(\.key) == [w])
    }

    // MARK: The guard, on tables alone

    @Test("A planner plan with no key outside it in the gap is taken as the planner made it")
    func plannerPlanStands() throws {
        let table = try PositionTable(plist: .dictionary([
            "module:Clock": .real(0), "status:p::P": .real(400), "status:q::Q": .real(100), "status:r::R": .real(50),
            "status:s::S": .real(40), "status:y::Y1": .real(20), "status:y::Y2": .real(10), "status:o::O": .real(5),
        ]))
        let p = ItemKey("status:p::P"), q = ItemKey("status:q::Q"), r = ItemKey("status:r::R"), s = ItemKey("status:s::S")
        let y1 = ItemKey("status:y::Y1"), y2 = ItemKey("status:y::Y2"), o = ItemKey("status:o::O")
        // O is outside the plan but nowhere between Y1's and Y2's old and new values.
        let changes = try MechanismPositionStore.orderChanges([p, y1, y2, q, r, s], in: table, members: [p, y1, y2, q, r, s, o])
        #expect(changes == (try PositionPlanner.order([p, y1, y2, q, r, s], in: table)))
        #expect(Set(changes.map(\.key)) == [y1, y2])
    }

    @Test("The fallback's neighbour sits next to a key outside the plan: the edit lands between them")
    func fallbackRespectsNeighboursOutsideKey() throws {
        let table = try PositionTable(plist: .dictionary([
            "module:Clock": .real(0), "status:w::W": .real(300), "status:c::C": .real(260), "status:n::N": .real(241),
            "status:b::Item-1": .real(240), "status:f::F": .real(100),
        ]))
        let w = ItemKey("status:w::W"), c = ItemKey("status:c::C"), n = ItemKey("status:n::N")
        let b = ItemKey("status:b::Item-1"), f = ItemKey("status:f::F")
        // C goes right of N and stays left of B, which sits 1 right of N.
        let changes = try MechanismPositionStore.orderChanges([w, n, c, f], in: table, members: [w, n, c, b, f])
        #expect(!changes.contains { $0.key == b }, "B isn't written")
        let after = table.applying(changes)
        let order = [w, n, c, b, f].map { after[$0] ?? -1 }
        #expect(order == order.sorted(by: >), "W, N, C, B, F left to right")
    }

    @Test("The fallback keeps the order's keys outside the plan as anchors: N goes left of C rather than C past X")
    func fallbackAnchorsOutsideKeys() throws {
        // The order wants C between N and X, but X sits left of N in the table: C, X and F stay, and N moves.
        let table = try PositionTable(plist: .dictionary([
            "module:Clock": .real(0), "status:c::C": .real(300), "status:x::X": .real(280), "status:n::N": .real(250),
            "status:f::F": .real(100),
        ]))
        let c = ItemKey("status:c::C"), x = ItemKey("status:x::X"), n = ItemKey("status:n::N"), f = ItemKey("status:f::F")
        let changes = try MechanismPositionStore.orderChanges([n, c, f], in: table, members: [n, c, x, f])
        #expect(changes == [PositionChange(key: n, from: 250, to: 301)])
    }

    @Test("The live step: F dragged just left of N lands there, B's keys standing, rather than being refused")
    func fallbackLandsWithOutsideAnchors() throws {
        let table = try PositionTable(plist: .dictionary([
            "module:Clock": .real(0), "status:w::W": .real(242.5), "status:c::C": .real(242), "status:n::N": .real(241),
            "status:b::Item-1": .real(234), "status:b::Item-0": .real(232), "module:FocusModes": .real(198.5),
        ]))
        let w = ItemKey("status:w::W"), c = ItemKey("status:c::C"), n = ItemKey("status:n::N")
        let b1 = ItemKey("status:b::Item-1"), b0 = ItemKey("status:b::Item-0"), f = ItemKey("module:FocusModes")
        let changes = try MechanismPositionStore.orderChanges([w, c, f, n], in: table, members: [w, c, f, n, b1, b0])
        #expect(!changes.contains { $0.key == b1 || $0.key == b0 || $0.key == n }, "B's keys and N stay")
        let after = table.applying(changes)
        let order = [w, c, f, n, b1, b0].map { after[$0] ?? -1 }
        #expect(order == order.sorted(by: >), "W, C, F, N, B left to right")
    }

    @Test("A respace that shifts a key outside the plan keeps its rank, and isn't counted as passing it")
    func respacingAnOutsideKeyKeepsItsRank() throws {
        let table = try PositionTable(plist: .dictionary([
            "module:Clock": .real(0), "status:c::C": .real(300), "status:o::O": .real(242), "status:n::N": .real(241),
            "status:x::X": .real(240),
        ]))
        let c = ItemKey("status:c::C"), o = ItemKey("status:o::O"), n = ItemKey("status:n::N"), x = ItemKey("status:x::X")
        let changes = try MechanismPositionStore.orderChanges([n, c], in: table, members: [o, n, c, x])
        #expect(Set(changes.map(\.key)) == [o, n, c])
        let after = table.applying(changes)
        let order = [o, n, c, x].map { after[$0] ?? -1 }
        #expect(order == order.sorted(by: >), "O, N, C, X left to right: O kept its rank")
    }

    @Test("The live shape: C stepped between B's two items lands there, B's Item-1 respaced keeping its rank")
    func respacingAnItemNKeyIsNoPass() throws {
        let table = try PositionTable(plist: .dictionary([
            "module:Clock": .real(0), "status:w::W": .real(242.5), "status:c::C": .real(242), "status:n::N": .real(241),
            "status:d::D": .real(238), "status:b::Item-1": .real(233), "status:b::Item-0": .real(232),
        ]))
        let w = ItemKey("status:w::W"), c = ItemKey("status:c::C"), n = ItemKey("status:n::N"), d = ItemKey("status:d::D")
        let b1 = ItemKey("status:b::Item-1"), b0 = ItemKey("status:b::Item-0")
        let changes = try MechanismPositionStore.orderChanges([w, n, d, c], in: table, members: [w, n, d, b1, c, b0])
        let after = table.applying(changes)
        let order = [w, n, d, b1, c, b0].map { after[$0] ?? -1 }
        #expect(order == order.sorted(by: >), "W, N, D, B1, C, B0 left to right")
        #expect(after[b0] == 232, "B0 stays")
    }

    @Test("A respace that would reach a key the writer may not write is refused, not trimmed")
    func respaceIntoAnUnwritableKeyIsRefused() throws {
        // Rebrab's own N, H and X order, beside the user's W and U2 (members empty, as applyControlItemOrder calls).
        let table = try PositionTable(plist: .dictionary([
            "module:Clock": .real(0), "status:own::N": .real(242), "status:own::H": .real(241), "status:own::X": .real(300),
            "status:user::W": .real(242.5), "status:user::U2": .real(495.5),
        ]))
        let n = ItemKey("status:own::N"), h = ItemKey("status:own::H"), x = ItemKey("status:own::X")
        let unwritable: Set<ItemKey> = [ItemKey("status:user::W"), ItemKey("status:user::U2")]
        #expect(throws: MechanismPositionStore.RespacesFixedKey.self) {
            try MechanismPositionStore.orderChanges([n, x, h], in: table, fixed: unwritable)
        }
        #expect(throws: MechanismPositionStore.RespacesFixedKey.self) {
            try MechanismPositionStore.refusingUnwritable([PositionChange(key: ItemKey("status:user::W"), from: 242.5, to: 432)])
        }
    }

    @Test("A fallback that would respace a fixed key is refused; respacing other keys keeps their rank")
    func respacingAFixedKeyIsRefused() throws {
        // C goes right of N, with no whole number between N (241) and X (240): the respace reaches the fixed O.
        let table = try PositionTable(plist: .dictionary([
            "module:Clock": .real(0), "status:c::C": .real(300), "status:o::O": .real(242), "status:n::N": .real(241),
            "status:x::X": .real(240),
        ]))
        let c = ItemKey("status:c::C"), o = ItemKey("status:o::O"), n = ItemKey("status:n::N"), x = ItemKey("status:x::X")
        #expect(throws: MechanismPositionStore.RespacesFixedKey.self) {
            try MechanismPositionStore.orderChanges([o, n, c], in: table, fixed: [o], members: [o, n, c, x])
        }
    }

    // MARK: Hidden items

    @Test("A hidden item is written only when the user moved it, or by a profile switch, or an automatic pass")
    func hiddenWriteRule() {
        #expect(!OverflowOrderPolicy.mayWriteHidden("com.a:A", isExplicitEdit: true, isProfileEdit: false, editMoved: []))
        #expect(OverflowOrderPolicy.mayWriteHidden("com.a:A", isExplicitEdit: true, isProfileEdit: false, editMoved: ["com.a:A"]))
        #expect(OverflowOrderPolicy.mayWriteHidden("com.a:A", isExplicitEdit: true, isProfileEdit: true, editMoved: []))
        #expect(OverflowOrderPolicy.mayWriteHidden("com.a:A", isExplicitEdit: false, isProfileEdit: false, editMoved: []))
    }

    @Test("A drawn item dropped into Hidden lands between the hidden items it was dropped between")
    func drawnDropIntoHidden() throws {
        try dropIntoHidden(drawn: true)
    }

    @Test("An item moved into Hidden from another concealed section lands between them too")
    func concealedDropIntoHidden() throws {
        try dropIntoHidden(drawn: false)
    }

    @Test("A sort inside Hidden lands: there everything outside one common subsequence counts as moved")
    func concealedSortLands() throws {
        #expect(OverflowOrderPolicy.paneMoved(previous: ["c", "b", "a"], order: ["a", "b", "c"], reassigned: [], concealed: true).count == 2)
        #expect(OverflowOrderPolicy.paneMoved(previous: ["c", "b", "a"], order: ["a", "b", "c"], reassigned: []).isEmpty, "Visible keeps the tie rule")
        let moved = OverflowOrderPolicy.paneMoved(previous: ["d", "a", "c", "b"], order: ["a", "b", "c", "d"], reassigned: [], concealed: true)
        #expect(moved.count == 2 && moved.contains("d"))
        try sortHidden(from: ["sc": 300, "sb": 200, "sa": 100], previous: ["sc", "sb", "sa"], sorted: ["sa", "sb", "sc"])
        try sortHidden(from: ["sd": 400, "sa": 300, "sc": 200, "sb": 100], previous: ["sd", "sa", "sc", "sb"], sorted: ["sa", "sb", "sc", "sd"])
    }

    @Test("A sort of Hidden while it's revealed keeps Visible's rule: items that traded places stay unmoved")
    func revealedSortKeepsTheTieRule() {
        let hidden = MenuBarSectionName.hidden, alwaysHidden = MenuBarSectionName.alwaysHidden
        let concealedWhenNothingRevealed = OverflowOrderPolicy.isConcealed(hidden, revealed: nil)
        let concealedWhenRevealed = OverflowOrderPolicy.isConcealed(hidden, revealed: hidden)
        let concealedUnderAlwaysHidden = OverflowOrderPolicy.isConcealed(hidden, revealed: alwaysHidden)
        #expect(concealedWhenNothingRevealed)
        #expect(concealedWhenRevealed == false)
        #expect(concealedUnderAlwaysHidden == false, "revealing Always Hidden draws Hidden too")
        #expect(OverflowOrderPolicy.isConcealed(alwaysHidden, revealed: hidden))
        #expect(OverflowOrderPolicy.isConcealed(.visible, revealed: nil) == false)
        // Revealed, an overflowed item that traded places with its neighbour isn't named, so it isn't written.
        #expect(OverflowOrderPolicy.paneMoved(previous: ["a", "b", "c"], order: ["b", "a", "c"], reassigned: [], concealed: concealedWhenRevealed).isEmpty)
    }

    @Test("A profile switch still re-establishes a hidden item's order; a Layout edit that didn't move it doesn't")
    func profileSwitchWritesHiddenItems() throws {
        let table = ["module:Clock": 0.0, "status:com.example.u1::U1": 300, "status:com.example.u2::U2": 200, "status:com.example.h::H": 100]
        let u1 = app("u1", "U1", x: 1000), u2 = app("u2", "U2", x: 1030), h = app("h", "H", x: 990)
        let order = [h, u1, u2].map(\.uniqueIdentifier)
        // A Layout edit that moved nothing: H is fixed and its place a guess, so nothing changes.
        let (layout, layoutPreferences, layoutDirectory) = make(table, bar: Bar(apps: ["u1": 1000, "u2": 1030]))
        defer { try? FileManager.default.removeItem(at: layoutDirectory) }
        let unmoved = ExplicitLayoutEdit.perform {
            holding { layout.applyOrder(desiredOrder: order, liveItems: [u1, u2, h], experimentalSystemItemHiding: false) }
        }
        #expect(unmoved.isEmpty)
        #expect(value("status:com.example.h::H", in: layoutPreferences) == 100)
        // A profile switch whose order puts H first writes it there.
        let (profile, profilePreferences, profileDirectory) = make(table, bar: Bar(apps: ["u1": 1000, "u2": 1030]))
        defer { try? FileManager.default.removeItem(at: profileDirectory) }
        let switched = ProfileEdit(moved: [], apple: AppleScope(owned: [], listed: [])).run {
            holding { profile.applyOrder(desiredOrder: order, liveItems: [u1, u2, h], experimentalSystemItemHiding: false) }
        }
        #expect(switched == ["status:com.example.h::H"])
        #expect((value("status:com.example.h::H", in: profilePreferences) ?? 0) > 300, "H left of U1")
    }

    // MARK: The swap's landing (round 5 on #62)

    /// Runs body as a swap's landing whose arriving items have these keys, for planning alone (SwapWriteScope); a write
    /// works its keys out itself, from arriving.
    private func landing<T>(_ keys: Set<String>, _ body: () throws -> T) rethrows -> T {
        try SwapWriteScope.$active.withValue(true) { try SwapWriteScope.$keys.withValue(keys, operation: body) }
    }

    /// Runs body as a swap's landing placing these items, by canonical identifier.
    private func landing<T>(arriving: Set<String>, _ body: () throws -> T) rethrows -> T {
        try SwapWriteScope.$active.withValue(true) { try SwapWriteScope.$arriving.withValue(arriving, operation: body) }
    }

    @Test("Under a landing a plan that changes a departing key, as Sol's X 102 to 160, is refused whole: every value stays")
    func landingRefusesAPlanReachingADepartingKey() throws {
        let table: [String: Double] = ["module:Clock": 0, "status:com.example.a::A": 100, "status:com.example.x::X": 102]
        let (store, preferences, directory) = make(table, bar: Bar(apps: ["a": 1000]))
        defer { try? FileManager.default.removeItem(at: directory) }
        let plan = { (current: PositionTable) in
            [
                PositionChange(key: ItemKey("status:com.example.a::A"), from: current[ItemKey("status:com.example.a::A")], to: 150),
                PositionChange(key: ItemKey("status:com.example.x::X"), from: current[ItemKey("status:com.example.x::X")], to: 160),
            ]
        }
        // A is arriving, and the write's own pairing allows its key; X's isn't.
        let written = landing(arriving: ["com.example.a:A"]) {
            ExplicitLayoutEdit.perform {
                holding { store.write(.orderItems(count: 1), arriving: { _ in ["status:com.example.a::A": "com.example.a:A"] }, plan: plan) }
            }
        }
        #expect(written.isEmpty)
        #expect(value("status:com.example.x::X", in: preferences) == 102, "the departing key is exactly as it was")
        #expect(value("status:com.example.a::A", in: preferences) == 100, "nothing of the plan is written")
        // The same plan outside a landing is written: the allowlist is what refused it.
        let outside = ExplicitLayoutEdit.perform { holding { store.write(.orderItems(count: 1), plan: plan) } }
        #expect(Set(outside) == ["status:com.example.a::A", "status:com.example.x::X"])
    }

    @Test("Under a landing the fallback's respace of a key outside the arriving ones is refused, where without it it shifts that key")
    func landingRefusesTheFallbackRespace() throws {
        // N and C arrive; O and X aren't the landing's. Without the landing the fallback respaces O, keeping its rank.
        let table = try PositionTable(plist: .dictionary([
            "module:Clock": .real(0), "status:c::C": .real(300), "status:o::O": .real(242), "status:n::N": .real(241),
            "status:x::X": .real(240),
        ]))
        let c = ItemKey("status:c::C"), o = ItemKey("status:o::O"), n = ItemKey("status:n::N"), x = ItemKey("status:x::X")
        let free = try ExplicitLayoutEdit.perform {
            try MechanismPositionStore.orderChanges([n, c], in: table, fixed: OrderWriteOrigin.unwritableKeys(in: table), members: [o, n, c, x])
        }
        #expect(free.contains { $0.key == o }, "the fallback respaces O")
        ExplicitLayoutEdit.perform {
            landing(["status:n::N", "status:c::C"]) {
                _ = #expect(throws: MechanismPositionStore.RespacesFixedKey.self) {
                    try MechanismPositionStore.orderChanges([n, c], in: table, fixed: OrderWriteOrigin.unwritableKeys(in: table), members: [o, n, c, x])
                }
            }
        }
    }

    @Test("Under a landing an order whose arriving key lands without moving another is written; one that isn't arriving isn't")
    func landingWritesTheArrivingKey() throws {
        let table = Self.liveValues.merging([
            "status:com.example.u1::U1": 542.5, "status:com.example.u2::U2": 495.5, "status:com.example.w::W": 242.5,
            "status:com.example.n::N": 241, "status:com.example.p::P": 237, "status:com.example.c::GC1": 236,
        ]) { $1 }
        let drawn: [String: Double] = ["u1": 1000, "u2": 1030, "w": 1060, "n": 1090, "p": 1120, "c": 1150]
        let live = [
            app("u1", "U1", x: 1000), app("u2", "U2", x: 1030), app("w", "W", x: 1060), app("n", "N", x: 1090),
            app("p", "P", x: 1120), app("c", "GC1", x: 1150),
        ]
        // C stepped between W and N, as the S3 step: U1, U2, W, C, N, P.
        let order = [live[0], live[1], live[2], live[5], live[3], live[4]]
        let c = MenuBarItemTag.canonicalPersistentIdentifier(live[5].uniqueIdentifier)
        for allowed in [Set([c]), []] {
            let (store, preferences, directory) = make(table, bar: Bar(apps: drawn))
            defer { try? FileManager.default.removeItem(at: directory) }
            let written = landing(arriving: allowed) {
                ExplicitLayoutEdit.perform {
                    EditScope.$moved.withValue([c]) {
                        holding { store.applyOrder(desiredOrder: order.map(\.uniqueIdentifier), liveItems: live, experimentalSystemItemHiding: false) }
                    }
                }
            }
            #expect(written == (allowed.isEmpty ? [] : ["status:com.example.c::GC1"]))
            #expect(value("status:com.example.c::GC1", in: preferences) == (allowed.isEmpty ? 236 : 242))
            for key in table.keys where key != "status:com.example.c::GC1" {
                #expect(value(key, in: preferences) == table[key], "\(key) is exactly as it was")
            }
        }
    }

    @Test("A landing names only the item a refused write was to place, by identifier, even when names are alike")
    func refusalsAreNamedByItem() throws {
        // C (E's part) and W arrive; U1, N and P don't. C's move lands; W's, right after N, has no whole number between N
        // (241) and P (240), so its respace reaches a key that isn't arriving and it is refused.
        let table: [String: Double] = [
            "module:Clock": 0, "status:com.example.c::E": 300, "status:com.example.w::W": 100,
            "status:com.example.u1::U1": 242, "status:com.example.n::N": 241, "status:com.example.p::P": 240,
        ]
        let drawn: [String: Double] = ["c": 1000, "u1": 1030, "n": 1060, "p": 1090, "w": 1200]
        for alike in [false, true] {
            let (store, preferences, directory) = make(table, bar: Bar(apps: drawn))
            defer { try? FileManager.default.removeItem(at: directory) }
            let e = app("c", "E", x: 1000), w = app("w", "W", x: 1200)
            let n = app("n", "N", x: 1060), p = app("p", "P", x: 1090), u1 = app("u1", "U1", x: 1030)
            let live = [e, u1, n, p, w]
            let (eID, wID) = (e.canonicalIdentifier, w.canonicalIdentifier)
            let report = SwapLandingReport()
            SwapLandingReport.$current.withValue(report) {
                landing(arriving: [eID, wID]) {
                    ExplicitLayoutEdit.perform {
                        EditScope.$moved.withValue([eID, wID]) {
                            holding {
                                _ = store.move(item: e, to: .rightOfItem(p), liveItems: live, experimentalSystemItemHiding: false)
                                _ = store.move(item: w, to: .rightOfItem(n), liveItems: live, experimentalSystemItemHiding: false)
                            }
                        }
                    }
                }
            }
            #expect((value("status:com.example.c::E", in: preferences) ?? 300) < 240, "E landed right of P")
            #expect(report.refused.keys.sorted() == [wID], "only W\(alike ? ", whatever the names" : "")")
            #expect(report.refused[wID] == "placing it would have moved other items")
            #expect(value("status:com.example.u1::U1", in: preferences) == 242 && value("status:com.example.n::N", in: preferences) == 241)
        }
    }

    @Test("Under a landing no key is removed")
    func landingRemovesNoKey() throws {
        let (store, preferences, directory) = make(["module:Clock": 0, "status:com.example.z::Z": 300], bar: Bar(apps: [:]))
        defer { try? FileManager.default.removeItem(at: directory) }
        let hold = PositionWriteHold(label: "test") { true }
        let removed = try landing(arriving: ["com.example.z:Z"]) { try store.removePositions(["status:com.example.z::Z"], hold: hold) }
        #expect(removed.isEmpty)
        #expect(value("status:com.example.z::Z", in: preferences) == 300)
    }

    // MARK: Steps

    /// Steps C, as the user's edit naming only C, into order.
    private func stepC(_ store: MechanismPositionStore, order: [MenuBarItem], live: [MenuBarItem]) -> [String] {
        let c = live.first { $0.tag.title == "GC1" }.map { MenuBarItemTag.canonicalPersistentIdentifier($0.uniqueIdentifier) }
        return ExplicitLayoutEdit.perform {
            EditScope.$moved.withValue(Set([c].compactMap { $0 })) {
                holding { store.applyOrder(desiredOrder: order.map(\.uniqueIdentifier), liveItems: live, experimentalSystemItemHiding: false) }
            }
        }
    }

    /// The live step 2 without B: W, N, C, WiFi, FocusModes and the Clock, in that order, with C stepped right of
    /// N. WiFi is drawn left of FocusModes, whose width sets the value WiFi's place implies (198.5 + width): 22
    /// gives WiFi's own 220.5, so the bar keys it; 30 gives 228.5, a nearest match only.
    private func withoutB(focusWidth: Double) throws -> (MechanismPositionStore, InMemoryPreferences, URL, [MenuBarItem]) {
        var table = Self.liveValues.merging([
            "status:com.example.w::W": 242.5, "status:com.example.c::GC1": 242, "status:com.example.n::N": 241,
            "status:com.example.d::D": 519,
        ]) { $1 }
        table["status:com.example.b::Item-0"] = nil
        table["status:com.example.b::Item-1"] = nil
        let (store, preferences, directory) = make(table, bar: Bar(apps: ["w": 1100, "c": 1130, "n": 1160], focus: true, focusWidth: focusWidth, wifi: true))
        let items = [
            app("w", "W", x: 1100), app("n", "N", x: 1160), app("c", "GC1", x: 1130),
            system("com.apple.menuextra.wifi", x: 1310, width: 24), system("com.apple.menuextra.focusmode", x: 1350, width: focusWidth),
            system("com.apple.menuextra.clock", x: 1401.5, width: 198.5),
        ]
        return (store, preferences, directory, items)
    }

    /// The live S3 rerun's bar around C: N (Rebrab's icon, 306), U1 (270), W (Wispr's Item-0, 242.5), C, and B's two
    /// items, titled B1 and B0 while the table keys them Item-1 (234) and Item-0 (232), all drawn.
    private func makeStepBar(c: Double) -> (MechanismPositionStore, InMemoryPreferences, URL, [MenuBarItem]) {
        let table = Self.liveValues.merging([
            "status:com.example.n::N": 306, "status:com.example.u1::U1": 270, "status:com.example.w::W": 242.5,
            "status:com.example.c::GC1": c,
        ]) { $1 }
        let leftOfW = c > 242.5
        let x: [String: Double] = ["n": 1000, "u1": 1030, "w": leftOfW ? 1090 : 1060, "c": leftOfW ? 1060 : 1090]
        let (store, preferences, directory) = make(table, bar: Bar(apps: x, b: [1120, 1150]))
        let live = [
            app("n", "N", x: 1000), app("u1", "U1", x: 1030), app("w", "W", x: x["w"] ?? 0), app("c", "GC1", x: x["c"] ?? 0),
            app("b", "B1", x: 1120), app("b", "B0", x: 1150),
        ]
        return (store, preferences, directory, live)
    }

    /// P (550), an item of app G titled ChatGPT while the table keys it Item-9 (g), W (242.5) and C, all drawn: G has
    /// no key the plan can read, so it sends the plan to the fallback.
    private func makeUnknownBar(c: Double, g: Double) -> (MechanismPositionStore, InMemoryPreferences, URL, [MenuBarItem]) {
        let table = ["module:Clock": 0.0, "status:com.example.p::P": 550, "status:com.example.g::Item-9": g, "status:com.example.w::W": 242.5, "status:com.example.c::GC1": c]
        let byValue = ["p": 550, "g": g, "w": 242.5, "c": c].sorted { $0.value > $1.value }
        let x = Dictionary(uniqueKeysWithValues: byValue.enumerated().map { ($1.key, 1000 + Double($0) * 30) })
        let (store, preferences, directory) = make(table, bar: Bar(apps: x))
        let live = [app("p", "P", x: x["p"] ?? 0), app("g", "ChatGPT", x: x["g"] ?? 0), app("w", "W", x: x["w"] ?? 0), app("c", "GC1", x: x["c"] ?? 0)]
        return (store, preferences, directory, live)
    }

    /// Drops V into Hidden between H1 and H2, as the user's edit naming V. V is drawn (from Visible) or not
    /// (from Always Hidden); the hidden items aren't.
    private func dropIntoHidden(drawn: Bool) throws {
        let table = ["module:Clock": 0.0, "status:com.example.h1::H1": 400, "status:com.example.h2::H2": 300, "status:com.example.h3::H3": 200, "status:com.example.v::V": 500]
        let (store, preferences, directory) = make(table, bar: Bar(apps: drawn ? ["v": 1000] : [:], clock: true))
        defer { try? FileManager.default.removeItem(at: directory) }
        let h1 = app("h1", "H1", x: 900), h2 = app("h2", "H2", x: 930), h3 = app("h3", "H3", x: 960), v = app("v", "V", x: 1000)
        let written = ExplicitLayoutEdit.perform {
            EditScope.$moved.withValue([MenuBarItemTag.canonicalPersistentIdentifier(v.uniqueIdentifier)]) {
                holding { store.applyOrder(desiredOrder: [h1, v, h2, h3].map(\.uniqueIdentifier), liveItems: [h1, h2, h3, v], experimentalSystemItemHiding: false) }
            }
        }
        #expect(written == ["status:com.example.v::V"])
        let landed = try #require(value("status:com.example.v::V", in: preferences))
        #expect(landed > 300 && landed < 400, "between H1 and H2; landed at \(landed)")
        #expect(value("status:com.example.h2::H2", in: preferences) == 300)
    }

    /// Sorts concealed items, each named by its app, from the previous pane order, as a sort commits it.
    private func sortHidden(from values: [String: Double], previous: [String], sorted: [String]) throws {
        let table = values.reduce(into: ["module:Clock": 0.0]) { $0["status:com.example.\($1.key)::\($1.key.uppercased())"] = $1.value }
        let (store, preferences, directory) = make(table, bar: Bar(apps: [:], clock: true))
        defer { try? FileManager.default.removeItem(at: directory) }
        let items = Dictionary(uniqueKeysWithValues: values.keys.enumerated().map { index, name in
            (name, app(name, name.uppercased(), x: 900 + Double(index) * 30))
        })
        let ids = { (names: [String]) in names.compactMap { items[$0] }.map { MenuBarItemTag.canonicalPersistentIdentifier($0.uniqueIdentifier) } }
        let moved = OverflowOrderPolicy.editMoved(explicit: nil, previous: ids(previous), order: ids(sorted), reassigned: [], concealed: true)
        _ = ExplicitLayoutEdit.perform {
            EditScope.$moved.withValue(moved) {
                holding { store.applyOrder(desiredOrder: sorted.compactMap { items[$0]?.uniqueIdentifier }, liveItems: Array(items.values), experimentalSystemItemHiding: false) }
            }
        }
        let landed = sorted.map { value("status:com.example.\($0)::\($0.uppercased())", in: preferences) ?? -1 }
        #expect(landed == landed.sorted(by: >), "\(sorted) left to right; values \(landed)")
    }

    // MARK: Drift correction (M2 S2)

    @Test("Drift correction, an automatic pass, writes the drifted key and nothing else")
    func driftScopeWritesOnlyTheDriftedKey() throws {
        let table = Self.liveValues.merging([
            "status:com.example.u1::U1": 542.5, "status:com.example.w::W": 242.5, "status:com.example.n::N": 241,
            "status:com.example.c::GC1": 236,
        ]) { $1 }
        let drawn: [String: Double] = ["u1": 1000, "w": 1060, "n": 1090, "c": 1150]
        let (store, preferences, directory) = make(table, bar: Bar(apps: drawn))
        defer { try? FileManager.default.removeItem(at: directory) }
        let u1 = app("u1", "U1", x: 1000), w = app("w", "W", x: 1060), n = app("n", "N", x: 1090), c = app("c", "GC1", x: 1150)
        let scope = DriftCorrectionScope.Scope(identifiers: [c.canonicalIdentifier], keys: ["status:com.example.c::GC1"])
        // C drifted to the right end; the record has it between U1 and W.
        let written = DriftCorrectionScope.$current.withValue(scope) {
            holding { store.applyOrder(desiredOrder: [u1, c, w, n].map(\.uniqueIdentifier), liveItems: [u1, w, n, c], experimentalSystemItemHiding: false) }
        }
        #expect(written == ["status:com.example.c::GC1"])
        #expect(value("status:com.example.w::W", in: preferences) == 242.5)
        #expect(value("status:com.example.n::N", in: preferences) == 241)
        let landed = try #require(value("status:com.example.c::GC1", in: preferences))
        #expect(landed > 242.5 && landed < 542.5, "between U1 and W; landed at \(landed)")
    }

    @Test("Drift correction refuses a write that needs a key outside its scope respaced, rather than writing it")
    func driftScopeRefusesARespace() throws {
        // W and N sit half a point apart: C fits between them only if one of them moves.
        let table = Self.liveValues.merging([
            "status:com.example.u1::U1": 542.5, "status:com.example.w::W": 241.5, "status:com.example.n::N": 241,
            "status:com.example.c::GC1": 236,
        ]) { $1 }
        let drawn: [String: Double] = ["u1": 1000, "w": 1060, "n": 1090, "c": 1150]
        let (store, preferences, directory) = make(table, bar: Bar(apps: drawn))
        defer { try? FileManager.default.removeItem(at: directory) }
        let u1 = app("u1", "U1", x: 1000), w = app("w", "W", x: 1060), n = app("n", "N", x: 1090), c = app("c", "GC1", x: 1150)
        let scope = DriftCorrectionScope.Scope(identifiers: [c.canonicalIdentifier], keys: ["status:com.example.c::GC1"])
        let written = DriftCorrectionScope.$current.withValue(scope) {
            holding { store.applyOrder(desiredOrder: [u1, w, c, n].map(\.uniqueIdentifier), liveItems: [u1, w, n, c], experimentalSystemItemHiding: false) }
        }
        #expect(!written.contains("status:com.example.w::W") && !written.contains("status:com.example.n::N"), "wrote \(written)")
        #expect(value("status:com.example.w::W", in: preferences) == 241.5)
        #expect(value("status:com.example.n::N", in: preferences) == 241)
    }

    @Test("Under drift correction an item the bar doesn't draw is never written, even in the scope")
    func driftScopeLeavesHiddenItems() throws {
        let table = ["module:Clock": 0.0, "status:com.example.u1::U1": 300, "status:com.example.u2::U2": 200, "status:com.example.h::H": 100]
        let u1 = app("u1", "U1", x: 1000), u2 = app("u2", "U2", x: 1030), h = app("h", "H", x: 990)
        let (store, preferences, directory) = make(table, bar: Bar(apps: ["u1": 1000, "u2": 1030]))
        defer { try? FileManager.default.removeItem(at: directory) }
        let scope = DriftCorrectionScope.Scope(identifiers: [h.canonicalIdentifier], keys: ["status:com.example.h::H"])
        let written = DriftCorrectionScope.$current.withValue(scope) {
            holding { store.applyOrder(desiredOrder: [h, u1, u2].map(\.uniqueIdentifier), liveItems: [u1, u2, h], experimentalSystemItemHiding: false) }
        }
        #expect(written.isEmpty)
        #expect(value("status:com.example.h::H", in: preferences) == 100)
    }

    @Test("Under drift correction a drifted key in macOS's overflow isn't moved out of it")
    func driftScopeLeavesTheOverflow() throws {
        // C is drawn at x 900, left of the chevron at 950: overflowed, though its x is positive and it's in the scope.
        let table = ["module:Clock": 0.0, "status:com.example.u1::U1": 300, "status:com.example.w::W": 200, "status:com.example.c::GC1": 900]
        let (store, preferences, directory) = make(table, bar: Bar(apps: ["c": 900, "u1": 1000, "w": 1060], chevron: 950))
        defer { try? FileManager.default.removeItem(at: directory) }
        let u1 = app("u1", "U1", x: 1000), w = app("w", "W", x: 1060), c = app("c", "GC1", x: 900)
        let scope = DriftCorrectionScope.Scope(identifiers: [c.canonicalIdentifier], keys: ["status:com.example.c::GC1"])
        let written = DriftCorrectionScope.$current.withValue(scope) {
            holding { store.applyOrder(desiredOrder: [u1, c, w].map(\.uniqueIdentifier), liveItems: [c, u1, w], experimentalSystemItemHiding: false) }
        }
        #expect(written.isEmpty, "wrote \(written)")
        #expect(value("status:com.example.c::GC1", in: preferences) == 900)
    }

    @Test("Under drift correction a drifted key doesn't pass the Item-N keys of an app the bar doesn't draw")
    func driftScopeDoesNotPassUndrawnItemKeys() throws {
        // B's two items are concealed: keyed at 250 and 240 between U1 and C; the bar doesn't draw them (their frames are stale).
        let table = [
            "module:Clock": 0.0, "status:com.example.u1::U1": 300, "status:com.example.b::Item-1": 250, "status:com.example.b::Item-0": 240,
            "status:com.example.c::GC1": 200,
        ]
        let (store, preferences, directory) = make(table, bar: Bar(apps: ["u1": 1000, "c": 1030]))
        defer { try? FileManager.default.removeItem(at: directory) }
        let u1 = app("u1", "U1", x: 1000), c = app("c", "GC1", x: 1030)
        let b1 = app("b", "Item-1", x: 5), b0 = app("b", "Item-0", x: 35)
        let scope = DriftCorrectionScope.Scope(identifiers: [c.canonicalIdentifier], keys: ["status:com.example.c::GC1"])
        // The record has C first, left of U1: getting there passes B's keys.
        let written = DriftCorrectionScope.$current.withValue(scope) {
            holding { store.applyOrder(desiredOrder: [c, b1, b0, u1].map(\.uniqueIdentifier), liveItems: [u1, c, b1, b0], experimentalSystemItemHiding: false) }
        }
        let landed = value("status:com.example.c::GC1", in: preferences) ?? 0
        #expect(landed < 240, "C stays right of B's keys; wrote \(written), C at \(landed)")
        #expect(value("status:com.example.b::Item-1", in: preferences) == 250)
        #expect(value("status:com.example.b::Item-0", in: preferences) == 240)
    }

    @Test("Under drift correction a spread that would pass an undrawn key gives way to a placement next to the kept neighbour")
    func driftFallsBackRatherThanPassingAnUndrawnKey() throws {
        // The live round 3 bar: C, P (drifted left), D, V, W drawn; H (as FocusModes was) keyed at 226, between V
        // and W, and not drawn. The record has P between V and W.
        let table = [
            "module:Clock": 0.0, "status:com.example.c::C": 240, "status:com.example.p::P": 239, "status:com.example.d::D": 238,
            "status:com.example.v::V": 236, "status:com.example.h::H": 226, "status:com.example.w::W": 204,
        ]
        let (store, preferences, directory) = make(table, bar: Bar(apps: ["c": 1000, "p": 1030, "d": 1060, "v": 1090, "w": 1120]))
        defer { try? FileManager.default.removeItem(at: directory) }
        let c = app("c", "C", x: 1000), p = app("p", "P", x: 1030), d = app("d", "D", x: 1060), v = app("v", "V", x: 1090), w = app("w", "W", x: 1120)
        let scope = DriftCorrectionScope.Scope(identifiers: [p.canonicalIdentifier], keys: ["status:com.example.p::P"])
        let written = DriftCorrectionScope.$current.withValue(scope) {
            holding { store.applyOrder(desiredOrder: [c, d, v, p, w].map(\.uniqueIdentifier), liveItems: [c, p, d, v, w], experimentalSystemItemHiding: false) }
        }
        #expect(written == ["status:com.example.p::P"])
        let landed = try #require(value("status:com.example.p::P", in: preferences))
        #expect(landed > 226 && landed < 236, "between V and the undrawn H; landed at \(landed)")
        #expect(value("status:com.example.h::H", in: preferences) == 226)
    }

    @Test("The live round 3 rerun: the corrected order lands P after V, short of U and the undrawn FocusModes tied with it")
    func driftLiveRerunShape() throws {
        let table = [
            "module:Clock": 0.0, "status:com.example.c::C": 240, "status:com.example.p::P": 239, "status:com.example.d::D": 238,
            "status:com.example.v::V": 236, "module:FocusModes": 226, "status:com.example.u1::U1": 226, "status:com.example.w::W": 204,
        ]
        let (store, preferences, directory) = make(table, bar: Bar(apps: ["c": 1000, "p": 1030, "d": 1060, "v": 1090, "u1": 1120, "w": 1160]))
        defer { try? FileManager.default.removeItem(at: directory) }
        let c = app("c", "C", x: 1000), p = app("p", "P", x: 1030), d = app("d", "D", x: 1060), v = app("v", "V", x: 1090)
        let u1 = app("u1", "U1", x: 1120), w = app("w", "W", x: 1160)
        let scope = DriftCorrectionScope.Scope(identifiers: [p.canonicalIdentifier], keys: ["status:com.example.p::P"])
        let written = DriftCorrectionScope.$current.withValue(scope) {
            holding { store.applyOrder(desiredOrder: [c, d, v, p, u1, w].map(\.uniqueIdentifier), liveItems: [c, p, d, v, u1, w], experimentalSystemItemHiding: false) }
        }
        let landed = value("status:com.example.p::P", in: preferences) ?? -1
        #expect(written == ["status:com.example.p::P"], "wrote \(written), P at \(landed)")
        #expect(landed > 226 && landed < 236, "landed at \(landed)")
    }

    @Test("Under drift correction the store writes nothing when the order doesn't carry out the prepared plan")
    func driftPlanIsCheckedByTheStore() throws {
        let table = Self.liveValues.merging([
            "status:com.example.u1::U1": 542.5, "status:com.example.w::W": 242.5, "status:com.example.n::N": 241,
            "status:com.example.c::GC1": 236,
        ]) { $1 }
        let u1 = app("u1", "U1", x: 1000), w = app("w", "W", x: 1060), n = app("n", "N", x: 1090), c = app("c", "GC1", x: 1150)
        let p = app("p", "P", x: 1030)
        let agreeing = Set([u1, c, w, n].map(\.canonicalIdentifier))
        func scope(key: String, agreedValue: Double = 300) -> DriftCorrectionScope.Scope {
            var scope = DriftCorrectionScope.Scope(identifiers: [c.canonicalIdentifier], keys: [key])
            scope.plan = [c.canonicalIdentifier: .init(
                key: key, owner: Self.pid("c"), anchor: .init(identifier: u1.canonicalIdentifier, isBefore: true), agreedValue: agreedValue
            )]
            scope.agreeing = agreeing
            return scope
        }
        for (label, order, key) in [
            ("a late arrival P between U1 and C", [u1, p, c, w, n], "status:com.example.c::GC1"),
            ("a sibling took the scoped key", [u1, c, w, n], "status:com.example.c::Item-0"),
        ] {
            let (store, preferences, directory) = make(table, bar: Bar(apps: ["u1": 1000, "p": 1030, "w": 1060, "n": 1090, "c": 1150]))
            defer { try? FileManager.default.removeItem(at: directory) }
            let written = DriftCorrectionScope.$current.withValue(scope(key: key)) {
                holding { store.applyOrder(desiredOrder: order.map(\.uniqueIdentifier), liveItems: [u1, p, w, n, c], experimentalSystemItemHiding: false) }
            }
            #expect(written.isEmpty, "\(label): wrote \(written)")
            #expect(value("status:com.example.c::GC1", in: preferences) == 236, "\(label)")
        }
        let (store, preferences, directory) = make(table, bar: Bar(apps: ["u1": 1000, "w": 1060, "n": 1090, "c": 1150]))
        defer { try? FileManager.default.removeItem(at: directory) }
        let written = DriftCorrectionScope.$current.withValue(scope(key: "status:com.example.c::GC1")) {
            holding { store.applyOrder(desiredOrder: [u1, c, w, n].map(\.uniqueIdentifier), liveItems: [u1, w, n, c], experimentalSystemItemHiding: false) }
        }
        #expect(written == ["status:com.example.c::GC1"], "the plan as prepared is written")
        #expect(value("status:com.example.c::GC1", in: preferences) != 236)
        // S1: on the write's own table C has the value it had when the bar agreed: no sign it moved.
        let (store2, preferences2, directory2) = make(table, bar: Bar(apps: ["u1": 1000, "w": 1060, "n": 1090, "c": 1150]))
        defer { try? FileManager.default.removeItem(at: directory2) }
        let unmoved = DriftCorrectionScope.$current.withValue(scope(key: "status:com.example.c::GC1", agreedValue: 236)) {
            holding { store2.applyOrder(desiredOrder: [u1, c, w, n].map(\.uniqueIdentifier), liveItems: [u1, w, n, c], experimentalSystemItemHiding: false) }
        }
        #expect(unmoved.isEmpty, "wrote \(unmoved)")
        #expect(value("status:com.example.c::GC1", in: preferences2) == 236)
        // R1: C has moved when the store plans (236), and is put back at its agreeing value (235) between that read and
        // the write's re-read under the lock. 235 keeps C's rank (right of N, left of B's keys at 232 and 234), so neither the
        // write's rank check nor the unplanned-key guard refuses; only the final read's evidence check does.
        let (store4, preferences4, directory4) = make(table, bar: Bar(apps: ["u1": 1000, "w": 1060, "n": 1090, "c": 1150]))
        defer { try? FileManager.default.removeItem(at: directory4) }
        let putBack = OnceFlag()
        let hold = PositionWriteHold(label: "test") {
            if putBack.set() { Self.setValue("status:com.example.c::GC1", 235, in: preferences4) }
            return true
        }
        let finalRead = DriftCorrectionScope.$current.withValue(scope(key: "status:com.example.c::GC1", agreedValue: 235)) {
            PositionWriteHold.$current.withValue(hold) {
                store4.applyOrder(desiredOrder: [u1, c, w, n].map(\.uniqueIdentifier), liveItems: [u1, w, n, c], experimentalSystemItemHiding: false)
            }
        }
        #expect(putBack.isSet && finalRead.isEmpty, "wrote \(finalRead)")
        #expect(value("status:com.example.c::GC1", in: preferences4) == 235)
        // R2: P is drawn but has no key, so it can't be placed in the result: nothing is written.
        let (store5, preferences5, directory5) = make(table, bar: Bar(apps: ["u1": 1000, "p": 1030, "w": 1060, "n": 1090, "c": 1150]))
        defer { try? FileManager.default.removeItem(at: directory5) }
        let keyless = DriftCorrectionScope.$current.withValue(scope(key: "status:com.example.c::GC1")) {
            holding { store5.applyOrder(desiredOrder: [u1, c, w, n].map(\.uniqueIdentifier), liveItems: [u1, p, w, n, c], experimentalSystemItemHiding: false) }
        }
        #expect(keyless.isEmpty, "wrote \(keyless)")
        #expect(value("status:com.example.c::GC1", in: preferences5) == 236)
        // R2, narrowed after the live check: a keyless P drawn away from where C lands (right of N) doesn't stop it.
        let (store6, preferences6, directory6) = make(table, bar: Bar(apps: ["u1": 1000, "w": 1060, "n": 1090, "c": 1150, "p": 1180]))
        defer { try? FileManager.default.removeItem(at: directory6) }
        let pFar = app("p", "P", x: 1180)
        let elsewhere = DriftCorrectionScope.$current.withValue(scope(key: "status:com.example.c::GC1")) {
            holding { store6.applyOrder(desiredOrder: [u1, c, w, n].map(\.uniqueIdentifier), liveItems: [u1, w, n, c, pFar], experimentalSystemItemHiding: false) }
        }
        #expect(elsewhere == ["status:com.example.c::GC1"], "wrote \(elsewhere)")
        #expect(value("status:com.example.c::GC1", in: preferences6) != 236)
        // S2: P first appears in the write's own walk, not in the order asked for; C would end next to it.
        let withP = table.merging(["status:com.example.p::P": 400]) { $1 }
        let (store3, preferences3, directory3) = make(withP, bar: Bar(apps: ["u1": 1000, "p": 1030, "w": 1060, "n": 1090, "c": 1150]))
        defer { try? FileManager.default.removeItem(at: directory3) }
        let besideP = DriftCorrectionScope.$current.withValue(scope(key: "status:com.example.c::GC1")) {
            holding { store3.applyOrder(desiredOrder: [u1, c, w, n].map(\.uniqueIdentifier), liveItems: [u1, p, w, n, c], experimentalSystemItemHiding: false) }
        }
        #expect(besideP.isEmpty, "wrote \(besideP)")
        #expect(value("status:com.example.c::GC1", in: preferences3) == 236)
    }

    @Test("Without the scope an automatic pass writes none of the user's keys")
    func noScopeWritesNothing() throws {
        let table = Self.liveValues.merging([
            "status:com.example.u1::U1": 542.5, "status:com.example.w::W": 242.5, "status:com.example.c::GC1": 236,
        ]) { $1 }
        let (store, _, directory) = make(table, bar: Bar(apps: ["u1": 1000, "w": 1060, "c": 1150]))
        defer { try? FileManager.default.removeItem(at: directory) }
        let u1 = app("u1", "U1", x: 1000), w = app("w", "W", x: 1060), c = app("c", "GC1", x: 1150)
        let written = holding { store.applyOrder(desiredOrder: [u1, c, w].map(\.uniqueIdentifier), liveItems: [u1, w, c], experimentalSystemItemHiding: false) }
        #expect(written.isEmpty)
    }

    // MARK: Fixtures

    /// A bar drawing each app's one item at x, B's two Item-N items, and FocusModes and the Clock at the right
    /// end so the resolver keys FocusModes by its value (198.5 right of the Clock's 0).
    private struct Bar: BarReading {
        var apps: [String: Double]
        var b: [Double] = []
        var focus = false
        var focusWidth: Double = 22
        /// WiFi, drawn just left of FocusModes.
        var wifi = false
        /// The overflow chevron's x, when macOS shows one.
        var chevron: Double?
        /// The Clock alone: a drawn bar always lists it, and a read that lists nothing is no read (HiddenBarGate).
        var clock = false
        /// Reads that list nothing before the bar reads: the store has no bar read for them (barSnapshot).
        var emptyReads: CountDown?

        func snapshot() throws -> MenuBarSnapshot {
            if let emptyReads, emptyReads.take() { return MenuBarSnapshot(agentPID: 1, barFrame: nil, items: []) }
            var items = apps.sorted { $0.value < $1.value }.map { name, x in
                DrawnItem(
                    kind: .statusItem, frame: CGRect(x: x, y: 0, width: 24, height: 24), ownerPID: OrderPassGuardTests.pid(name),
                    bundleID: "com.example.\(name)", bundlePath: "/Applications/\(name).app", executableName: name
                )
            }
            items += b.map { x in
                DrawnItem(
                    kind: .statusItem, frame: CGRect(x: x, y: 0, width: 24, height: 24), ownerPID: OrderPassGuardTests.pid("b"),
                    bundleID: "com.example.b", bundlePath: "/Applications/b.app", executableName: "b"
                )
            }
            if let chevron {
                items.append(DrawnItem(kind: .overflowIndicator, frame: CGRect(x: chevron, y: 0, width: 18, height: 24), ownerPID: 1))
            }
            if wifi {
                items.append(DrawnItem(kind: .systemItem, frame: CGRect(x: 1310, y: 0, width: 24, height: 24), ownerPID: 1, identifier: "com.apple.menuextra.wifi"))
            }
            if focus {
                items.append(DrawnItem(kind: .systemItem, frame: CGRect(x: 1350, y: 0, width: focusWidth, height: 24), ownerPID: 1, identifier: "com.apple.menuextra.focusmode"))
            }
            if focus || clock {
                items.append(DrawnItem(kind: .systemItem, frame: CGRect(x: 1401.5, y: 0, width: 198.5, height: 24), ownerPID: 1, identifier: "com.apple.menuextra.clock"))
            }
            return MenuBarSnapshot(agentPID: 1, barFrame: nil, items: items.enumerated().map { index, item in
                var item = item
                item.childIndex = index
                return item
            })
        }

        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot {
            try snapshot()
        }
    }

    /// Keep these sources outside the range macOS gives to running apps.
    nonisolated static func pid(_ name: String) -> Int32 {
        999_000 + (["u1": 211, "u2": 212, "w": 213, "n": 214, "p": 215, "c": 216, "d": 217, "b": 218, "h": 219, "v": 221, "g": 222][name] ?? 220)
    }

    /// An item of app com.example.<name>, owned by Control Center (pid 100) as on macOS 26 and later.
    private func app(_ name: String, _ title: String, x: Double) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.\(name)"), title: title, instanceIndex: 0),
            windowID: CGWindowID(x * 10) + 1, ownerPID: 100, sourcePID: Self.pid(name),
            bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: title, isOnScreen: true
        )
    }

    private func system(_ identifier: String, x: Double, width: Double) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .menuBarAgent, title: identifier, instanceIndex: 0),
            windowID: CGWindowID(x * 10) + 1, ownerPID: 1, sourcePID: nil,
            bounds: CGRect(x: x, y: 0, width: width, height: 24), title: identifier, isOnScreen: true
        )
    }

    private func make(_ table: [String: Double], bar: Bar) -> (MechanismPositionStore, InMemoryPreferences, URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "OrderPassGuardTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let preferences = InMemoryPreferences([
            .menuBar(home: "/nonexistent"): [PositionTable.preferenceKey: .dictionary(table.mapValues(PlistValue.real))],
        ])
        let control = MenuBarController(
            stateDirectory: directory, preferences: preferences, home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: bar, requiresGrants: false
        )
        return (MechanismPositionStore(mechanism: MenuBarMechanism(testing: control)), preferences, directory)
    }

    /// Sets one key in the fake table, as another writer would.
    private static func setValue(_ key: String, _ value: Double, in preferences: InMemoryPreferences) {
        let container = PreferenceContainer.menuBar(home: "/nonexistent")
        guard case var .dictionary(entries)? = preferences.externalRead(PositionTable.preferenceKey, in: container) else { return }
        entries[key] = .real(value)
        try? preferences.write(.dictionary(entries), forKey: PositionTable.preferenceKey, in: container)
    }

    private func value(_ key: String, in preferences: InMemoryPreferences) -> Double? {
        (try? PositionTable(plist: preferences.externalRead(PositionTable.preferenceKey, in: .menuBar(home: "/nonexistent"))))?[ItemKey(key)]
    }

    private func holding<T>(_ body: () throws -> T) rethrows -> T {
        try PositionWriteHold.$current.withValue(PositionWriteHold(label: "test") { true }, operation: body)
    }
}

// MARK: MB-SEC-041, through the real writer

extension OrderPassGuardTests {
    /// A new app's first icon N, drawn where macOS put it (left of everything), placed right of W by the placement's own
    /// write (ArrivalPlacement.write), whose concealed closure runs the store's order write as writeConcealedOrderNow does.
    private func placeN(_ table: [String: Double]) async -> (ArrivalPlacement.Outcome, SwapLanding, InMemoryPreferences, URL) {
        let drawn: [String: Double] = ["n": 970, "u1": 1000, "w": 1060, "p": 1120]
        let (store, preferences, directory) = make(table, bar: Bar(apps: drawn))
        let n = app("n", "N", x: 970), u1 = app("u1", "U1", x: 1000), w = app("w", "W", x: 1060), p = app("p", "P", x: 1120)
        let live = [n, u1, w, p]
        let log = ArrivalPlacementTests.Log()
        var environment = ArrivalPlacementTests.environment(log)
        environment.writeConcealed = { _ in
            !self.holding { store.applyOrder(desiredOrder: [u1, w, n, p].map(\.uniqueIdentifier), liveItems: live, experimentalSystemItemHiding: false) }.isEmpty
        }
        let landing = await ArrivalPlacement.write(n.canonicalIdentifier, in: .hidden, since: .now, environment: environment)
        return (ArrivalPlacement.outcome(of: landing, for: n.canonicalIdentifier), landing, preferences, directory)
    }

    @Test("MB-SEC-041: a first icon placed at the marker writes its key alone, every other value exact, and the store says it wrote it")
    func arrivalWritesItsKeyAlone() async {
        let table: [String: Double] = [
            "module:Clock": 0, "status:com.example.u1::U1": 542.5, "status:com.example.w::W": 242.5, "status:com.example.p::P": 237,
            "status:com.example.n::N": 600,
        ]
        let (outcome, landing, preferences, directory) = await placeN(table)
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(outcome == .placed && landing.placed == ["com.example.n:N"])
        let placed = value("status:com.example.n::N", in: preferences) ?? 600
        #expect(placed < 242.5 && placed > 237, "N lands between W and P")
        for key in table.keys where key != "status:com.example.n::N" {
            #expect(value(key, in: preferences) == table[key], "\(key) is exactly as it was")
        }
    }

    @Test("MB-SEC-041: with no whole number between the marker's neighbours the respace is refused whole and nothing is written")
    func arrivalRespaceIsRefused() async {
        let table: [String: Double] = [
            "module:Clock": 0, "status:com.example.u1::U1": 542.5, "status:com.example.w::W": 241, "status:com.example.p::P": 240,
            "status:com.example.n::N": 600,
        ]
        let (outcome, landing, preferences, directory) = await placeN(table)
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(outcome == .refused("placing it would have moved other items"))
        #expect(landing.placed.isEmpty && !landing.posted)
        for key in table.keys {
            #expect(value(key, in: preferences) == table[key], "\(key) is exactly as it was")
        }
    }
}

// MARK: MB-SEC-041 in Visible: one store move beside the anchor (#152 round 2)

extension OrderPassGuardTests {
    /// What a Visible placement of N right of W did: its outcome, the store calls it made (WriteSpy), the table writes.
    private struct VisibleRun {
        let outcome: ArrivalPlacement.Outcome
        let landing: SwapLanding
        let preferences: InMemoryPreferences
        let directory: URL
        let calls: [String]
        let tableWrites: Int
        let events: [String]
        let reads: Int

        func count(_ event: String) -> Int {
            events.count { $0 == event }
        }
    }

    private static let titles = ["n": "N", "u1": "U1", "w": "W", "p": "P"]

    private static func key(_ name: String) -> String {
        "status:com.example.\(name)::\(titles[name] ?? name)"
    }

    nonisolated private static let drawnAt: [String: Double] = ["n": 970, "u1": 1000, "w": 1060, "p": 1120]

    /// How a test's bar behaves.
    private struct BarScript {
        var drawnAt = OrderPassGuardTests.drawnAt
        /// Every later read draws the first read's order: MenuBarAgent never takes the write.
        var keepsItsOrder = false
        /// Whether the user ordered the bar since the placement began, asked with the log.
        var userOrdered: @MainActor (ArrivalPlacementTests.Log) -> Bool = { _ in false }
        /// Whether a swap or a layout apply is under way, asked with the log.
        var stopped: @MainActor (ArrivalPlacementTests.Log) -> Bool = { _ in false }
        var iconTitle = "N"
        /// Whether MenuBarAgent's nudge is armed (didWrite).
        var nudges = true
        /// The gates, asked with the log (whose events say whether the lane was entered).
        var refusal: @MainActor (ArrivalPlacementTests.Log) -> String? = { _ in nil }
        /// Called at each read with its number, before it is drawn.
        var onRead: @MainActor (Int) -> Void = { _ in }
        /// Called at each fresh walk with the number of reads so far.
        var onWalk: @MainActor (Int) -> Void = { _ in }
        /// How many writes the store says an app's order hasn't stood after (takeSettleDeadline).
        var settles = 0
        /// The store asks for a fresh walk to pair from (WriteSpy.forcesFreshWalk).
        var forcesFreshWalk = false
        /// Every fresh walk fails.
        var freshWalkFails = false
        /// Items not drawn while the lane is held.
        var goneUnderLane: Set<String> = []
        /// The store's bar reads that list nothing before the bar reads (Bar.emptyReads).
        var emptyReads = 0
    }

    /// The bar a Visible placement reads and writes, the real writer under spy. MenuBarAgent draws N where macOS put it
    /// (left of everything) until it is nudged (didWrite), then the table's order. log counts the reads (looks) and notes
    /// them (read), the fresh walks (walk), the lane (enter, leave), the breaker (breaker), the nudge (nudge) and the gates
    /// (gate).
    private func visibleBar(
        _ names: [String], spy: WriteSpy, preferences: InMemoryPreferences, log: ArrivalPlacementTests.Log, script: BarScript = BarScript()
    ) -> ArrivalPlacement.VisibleBar {
        let lane = RepairLane()
        let draw: @MainActor () -> [MenuBarItem] = {
            let inLane = (log.events.lastIndex(of: "enter") ?? -1) > (log.events.lastIndex(of: "leave") ?? -1)
            let shown = inLane ? names.filter { !script.goneUnderLane.contains($0) } : names
            let slots = shown.compactMap { script.drawnAt[$0] }.sorted()
            let asDrawn = !log.events.contains("nudge") || script.keepsItsOrder
            let order = asDrawn
                ? shown.sorted { script.drawnAt[$0] ?? 0 < script.drawnAt[$1] ?? 0 }
                : shown.sorted { self.value(Self.key($0), in: preferences) ?? 0 > self.value(Self.key($1), in: preferences) ?? 0 }
            return order.enumerated().map { index, name in
                self.app(name, name == "n" ? script.iconTitle : Self.titles[name] ?? name, x: slots[index])
            }
        }
        return ArrivalPlacement.VisibleBar(
            enter: {
                log.events.append("enter")
                return lane.enterIfFree(.authoredOrderApply)
            },
            leave: {
                log.events.append("leave")
                lane.leave($0)
            },
            read: {
                log.looks += 1
                log.events.append("read")
                script.onRead(log.looks)
                return draw()
            },
            freshWalk: { _ in
                log.events.append("walk")
                script.onWalk(log.looks)
                return script.freshWalkFails ? nil : draw()
            },
            inVisible: { _ in true },
            store: { PermittedPositionStore(wrapping: spy) },
            readiness: { spy.base.arrivalReadiness(of: $0, anchor: $1, peers: $2) },
            noteWrite: { log.events.append("breaker") },
            didWrite: {
                log.events.append("nudge")
                return script.nudges
            },
            userOrdered: { script.userOrdered(log) },
            stopped: { script.stopped(log) },
            refusal: {
                log.events.append("gate")
                return script.refusal(log)
            },
            pause: { _ in await Task.yield() }
        )
    }

    /// N placed right of W by ArrivalPlacement.writeVisible, with the bar drawing names and macOS's overflow chevron at
    /// chevron when there is one, under token's pending count when given.
    private func moveN(
        _ table: [String: Double],
        drawn names: [String] = ["n", "u1", "w", "p"],
        chevron: Double? = nil,
        script: BarScript = BarScript(),
        token: ArrivalPlacement.PendingToken? = nil
    ) async -> VisibleRun {
        let reads = script.emptyReads > 0 ? CountDown(script.emptyReads) : nil
        let (store, preferences, directory) = make(table, bar: Bar(apps: script.drawnAt.filter { names.contains($0.key) }, chevron: chevron, emptyReads: reads))
        let spy = WriteSpy(base: store)
        spy.settles = script.settles
        spy.forcesFreshWalk = script.forcesFreshWalk
        let log = ArrivalPlacementTests.Log()
        let tableWritesBefore = preferences.writeCount
        let bar = visibleBar(names, spy: spy, preferences: preferences, log: log, script: script)
        let icon = "com.example.n:\(script.iconTitle)"
        let landing = await ArrivalPending.$token.withValue(token) {
            await ArrivalPlacement.writeVisible(icon, beside: ArrivalPlacement.Beside(anchor: "com.example.w:W", rightOfAnchor: true), on: bar)
        }
        return VisibleRun(
            outcome: ArrivalPlacement.outcome(of: landing, for: icon), landing: landing, preferences: preferences, directory: directory,
            calls: spy.calls, tableWrites: preferences.writeCount - tableWritesBefore, events: log.events, reads: log.looks
        )
    }

    private static let roomy: [String: Double] = [
        "module:Clock": 0, "status:com.example.u1::U1": 542.5, "status:com.example.w::W": 242.5, "status:com.example.p::P": 237,
        "status:com.example.n::N": 600,
    ]

    private func expectUnchanged(_ table: [String: Double], in run: VisibleRun, except changed: String? = nil) {
        for key in table.keys where key != changed {
            #expect(value(key, in: run.preferences) == table[key], "\(key) is exactly as it was")
        }
    }

    @Test("MB-SEC-041 Visible: one store move of the icon beside its anchor, its key alone; one table write; then MenuBarAgent's nudge")
    func visibleArrivalIsOneMove() async {
        let run = await moveN(Self.roomy)
        defer { try? FileManager.default.removeItem(at: run.directory) }
        #expect(run.outcome == .placed && run.landing.placed == ["com.example.n:N"])
        #expect(run.calls == ["move com.example.n:N right of com.example.w:W"], "one move, the icon's; no order or respace apply")
        #expect(run.tableWrites == 1 && run.count("breaker") == 1 && run.count("nudge") == 1, "one write, told to the breaker, then the nudge")
        let placed = value(Self.key("n"), in: run.preferences) ?? 600
        #expect(placed < 242.5 && placed > 237, "N lands between W and P")
        expectUnchanged(Self.roomy, in: run, except: Self.key("n"))
    }

    @Test("MB-SEC-041 Visible: a pairing still settling is retried once on a fresh read, and the icon is placed")
    func visibleArrivalSettlingRetries() async {
        var script = BarScript()
        script.settles = 1
        let run = await moveN(Self.roomy, script: script)
        defer { try? FileManager.default.removeItem(at: run.directory) }
        #expect(run.outcome == .placed)
        let move = "move com.example.n:N right of com.example.w:W"
        #expect(run.calls == [move, move] && run.count("breaker") == 2, "the move, then its one retry, each told to the breaker")
        let breakers = run.events.indices.filter { run.events[$0] == "breaker" }
        #expect(run.events[breakers[0] ..< breakers[1]].contains("walk"), "the retry pairs from a fresh walk")
        expectUnchanged(Self.roomy, in: run, except: Self.key("n"))
    }

    @Test("MB-SEC-041 Visible: a write MenuBarAgent couldn't be nudged to take isn't confirmed")
    func visibleArrivalUnnudged() async {
        var script = BarScript()
        script.nudges = false
        let run = await moveN(Self.roomy, script: script)
        defer { try? FileManager.default.removeItem(at: run.directory) }
        #expect(run.outcome == .notConfirmed && run.tableWrites == 1 && run.count("nudge") == 1)
    }

    @Test("MB-SEC-041 Visible: a record that lists only the icon and its anchor still places it, moving nothing the record doesn't list")
    func visibleArrivalNeedsNoFullRecord() async throws {
        let fixture = ListingFixture(prefix: "OrderPassGuardTests")
        // The record lists N and W only, as a fixture-only .dev record does; the bar also draws U1 and P.
        let controller = try fixture.controller(saved: ["visible": ["com.example.n:N", "com.example.w:W"]])
        let (store, preferences, directory) = make(Self.roomy, bar: Bar(apps: Self.drawnAt))
        defer { try? FileManager.default.removeItem(at: directory) }
        let spy = WriteSpy(base: store)
        let log = ArrivalPlacementTests.Log()
        let marker = NewItemsPlacement(sectionKey: "visible", anchorIdentifier: "com.example.w:W", relation: .rightOfAnchor)
        var environment = ArrivalPlacementTests.environment(log)
        environment.markerIndex = { section, others in
            ArrivalPlacement.userSetMarkerIndex(marker, markerSection: .visible, newItemsSection: .visible, in: section, among: others)
        }
        environment.markerBeside = { ArrivalPlacement.userSetMarkerAnchor(marker, markerSection: .visible, newItemsSection: .visible, in: $0) }
        environment.commit = { identifier, section, index in controller.commitArrival(identifier, in: section, markerIndex: index) }
        let bar = visibleBar(["n", "u1", "w", "p"], spy: spy, preferences: preferences, log: log)
        environment.writeVisible = { canonical, beside, _ in await ArrivalPlacement.writeVisible(canonical, beside: beside, on: bar) }
        await ArrivalPlacement.place(NewIconArrivals.Placement(identifier: "com.example.n:N", section: .visible, isNewApp: true), in: environment)
        #expect(controller.sectionItemOrder[.visible] == ["com.example.w:W", "com.example.n:N"], "the record has N right of W")
        #expect(spy.calls == ["move com.example.n:N right of com.example.w:W"] && log.posted.isEmpty)
        let placed = value(Self.key("n"), in: preferences) ?? 600
        #expect(placed < 242.5 && placed > 237, "N lands between W and P")
        for key in Self.roomy.keys where key != Self.key("n") {
            #expect(value(key, in: preferences) == Self.roomy[key], "\(key), which the record doesn't list, is exactly as it was")
        }
    }

    @Test("MB-SEC-041 Visible: an anchor that isn't drawn refuses with why after the wait, and nothing is written")
    func visibleArrivalUndrawnAnchorRefuses() async {
        let run = await moveN(Self.roomy, drawn: ["n", "u1", "p"])
        defer { try? FileManager.default.removeItem(at: run.directory) }
        #expect(run.outcome == .refused("the item the New Items marker is next to isn’t on the menu bar"))
        #expect(run.calls.isEmpty && run.tableWrites == 0 && run.count("breaker") == 0 && run.count("enter") == 0)
        #expect(run.reads == ArrivalPlacement.readyLooks, "it looked for the whole wait")
        expectUnchanged(Self.roomy, in: run)
    }

    @Test("MB-SEC-041 Visible: an icon with no key in the table yet refuses with why, and nothing is written")
    func visibleArrivalUnkeyedIconRefuses() async {
        var table = Self.roomy
        table[Self.key("n")] = nil
        let run = await moveN(table)
        defer { try? FileManager.default.removeItem(at: run.directory) }
        #expect(run.outcome == .refused("macOS hasn’t given it a place in the order yet"))
        #expect(run.calls.isEmpty && run.tableWrites == 0)
    }

    @Test("MB-SEC-041 Visible: an icon whose key appears during the wait is then placed")
    func visibleArrivalLateKey() async {
        var table = Self.roomy
        table[Self.key("n")] = nil
        let (store, prefs, directory) = make(table, bar: Bar(apps: Self.drawnAt))
        defer { try? FileManager.default.removeItem(at: directory) }
        var script = BarScript()
        // MenuBarAgent gives N its key at the fourth look.
        script.onRead = { look in if look == 4 { Self.setValue(Self.key("n"), 600, in: prefs) } }
        let spy = WriteSpy(base: store)
        let log = ArrivalPlacementTests.Log()
        let landing = await ArrivalPlacement.writeVisible(
            "com.example.n:N", beside: ArrivalPlacement.Beside(anchor: "com.example.w:W", rightOfAnchor: true),
            on: visibleBar(["n", "u1", "w", "p"], spy: spy, preferences: prefs, log: log, script: script)
        )
        #expect(ArrivalPlacement.outcome(of: landing, for: "com.example.n:N") == .placed && log.looks > 4)
        #expect(spy.calls == ["move com.example.n:N right of com.example.w:W"])
    }

    @Test("MB-SEC-041 Visible: an icon macOS put in its overflow is refused with why, even with a key; once drawn it is placed")
    func visibleArrivalInOverflowRefuses() async {
        // The fourth live slot: on a full bar the new icon lands in macOS's overflow. The chevron's right edge is past N's middle.
        for title in ["N", "Item-0"] {
            var script = BarScript()
            script.iconTitle = title
            let run = await moveN(Self.roomy, chevron: 976, script: script)
            defer { try? FileManager.default.removeItem(at: run.directory) }
            #expect(run.outcome == .refused("macOS put it in the menu bar’s overflow, so there’s no room to place it"), "\(title)")
            #expect(run.calls.isEmpty && run.tableWrites == 0 && run.reads <= 3, "\(title): two overflow looks end the wait")
            expectUnchanged(Self.roomy, in: run)
        }
        // Drawn on the bar, an icon listed by a positional title pairs with its app's one key, and is placed.
        var script = BarScript()
        script.iconTitle = "Item-0"
        let drawn = await moveN(Self.roomy, script: script)
        defer { try? FileManager.default.removeItem(at: drawn.directory) }
        #expect(drawn.outcome == .placed && drawn.calls == ["move com.example.n:Item-0 right of com.example.w:W"])
    }

    @Test("MB-SEC-041 Visible: a gate is waited out; one that holds stops it quietly; Manual once the lane is held refuses the move")
    func visibleArrivalGates() async {
        var waits = BarScript()
        waits.refusal = { log in log.events.count { $0 == "gate" } <= 2 ? "hidden is shown" : nil }
        let waited = await moveN(Self.roomy, script: waits)
        defer { try? FileManager.default.removeItem(at: waited.directory) }
        #expect(waited.outcome == .placed && waited.calls.count == 1, "a reveal that ends is waited out")
        var holds = BarScript()
        holds.refusal = { _ in "Hidden is open with room made" }
        let held = await moveN(Self.roomy, script: holds)
        defer { try? FileManager.default.removeItem(at: held.directory) }
        #expect(held.outcome == .notConfirmed && held.landing.refused.isEmpty && held.calls.isEmpty && held.reads == 0)
        var manual = BarScript()
        manual.refusal = { log in log.events.contains("enter") ? "Manual leaves the bar to the user" : nil }
        let late = await moveN(Self.roomy, script: manual)
        defer { try? FileManager.default.removeItem(at: late.directory) }
        #expect(late.outcome == .notConfirmed && late.calls.isEmpty && late.count("enter") == 1, "checked again under the lane")
    }

    @Test("MB-SEC-041 Visible: the placement's pending count ends once the move returns, before the bar's confirmation reads")
    func visibleArrivalEndsPendingBeforeConfirming() async {
        await ArrivalPending.$pendingCount.withValue(.init()) {
            let token = ArrivalPlacement.beginPending()
            var script = BarScript()
            let seen = ArrivalPlacementTests.Log()
            script.onRead = { _ in seen.events.append(token.isEnded ? "ended" : "pending") }
            script.onWalk = { _ in seen.events.append(token.isEnded ? "ended" : "pending") }
            let run = await moveN(Self.roomy, script: script, token: token)
            defer { try? FileManager.default.removeItem(at: run.directory) }
            #expect(ArrivalPlacement.pending == 0, "ended by the move")
            token.end()
            #expect(run.outcome == .placed)
            #expect(seen.events.first == "pending" && seen.events.last == "ended", "pending before the move, ended for the confirmation")
        }
    }

    @Test("MB-SEC-041 Visible: an icon already beside its anchor ends quietly, with no write")
    func visibleArrivalAlreadyThere() async {
        var script = BarScript()
        script.drawnAt = ["u1": 1000, "w": 1060, "n": 1090, "p": 1120]
        var table = Self.roomy
        table[Self.key("n")] = 240
        let run = await moveN(table, script: script)
        defer { try? FileManager.default.removeItem(at: run.directory) }
        #expect(run.outcome == .alreadyThere && run.calls.isEmpty && run.tableWrites == 0 && run.count("enter") == 0)
        #expect(run.count("walk") == 1, "a fresh walk confirms it")
        // A walk that fails keeps it waiting, and the wait ends saying so.
        script.freshWalkFails = true
        let unread = await moveN(table, script: script)
        defer { try? FileManager.default.removeItem(at: unread.directory) }
        #expect(unread.outcome == .refused("Rebrab can’t read the menu bar now") && unread.calls.isEmpty)
        #expect(unread.count("walk") == ArrivalPlacement.readyLooks)
    }

    @Test("MB-SEC-041 Visible: a move that would respace a neighbour is refused whole, with why; no other move, nothing written")
    func visibleArrivalRespaceRefuses() async {
        var table = Self.roomy
        table[Self.key("w")] = 241
        table[Self.key("p")] = 240
        let run = await moveN(table)
        defer { try? FileManager.default.removeItem(at: run.directory) }
        #expect(run.outcome == .refused("placing it would have moved other items"))
        #expect(run.calls == ["move com.example.n:N right of com.example.w:W"] && run.tableWrites == 0, "no fallback: no order apply")
        #expect(run.count("nudge") == 0)
        expectUnchanged(table, in: run)
    }

    @Test("MB-SEC-041 Visible: a bar that never shows it there is not confirmed after its looks, with nothing written again")
    func visibleArrivalUnconfirmed() async {
        var script = BarScript()
        script.keepsItsOrder = true
        let run = await moveN(Self.roomy, script: script)
        defer { try? FileManager.default.removeItem(at: run.directory) }
        #expect(run.outcome == .notConfirmed && run.landing.refused.isEmpty)
        #expect(run.calls.count == 1 && run.tableWrites == 1 && run.reads == 2 && run.count("walk") == ArrivalPlacement.besideLooks)
    }

    @Test("MB-SEC-041 Visible: the user's order since the placement began stands: no move")
    func visibleArrivalYields() async {
        var script = BarScript()
        script.userOrdered = { _ in true }
        let run = await moveN(Self.roomy, script: script)
        defer { try? FileManager.default.removeItem(at: run.directory) }
        #expect(run.outcome == .notConfirmed && run.landing.yielded)
        #expect(run.calls.isEmpty && run.tableWrites == 0)
    }

    // MARK: Round 3 (#152): the overflow, an unreadable bar, a swap or layout apply, and the checks right before each write

    private static let moveNRightOfW = "move com.example.n:N right of com.example.w:W"

    @Test("MB-SEC-041 Visible: an anchor macOS folded into its overflow is refused with why within two looks; drawn, it is placed")
    func visibleArrivalAnchorInOverflowRefuses() async {
        var script = BarScript()
        script.drawnAt = ["w": 970, "u1": 1000, "n": 1050, "p": 1120]
        // The table in the bar's order: W, U1, N, P.
        let table: [String: Double] = [
            "module:Clock": 0, Self.key("w"): 642.5, Self.key("u1"): 542.5, Self.key("n"): 300, Self.key("p"): 237,
        ]
        let folded = await moveN(table, chevron: 988, script: script)
        defer { try? FileManager.default.removeItem(at: folded.directory) }
        #expect(folded.outcome == .refused("the item the New Items marker is next to is in the menu bar’s overflow, so there’s no room to place it"))
        #expect(folded.calls.isEmpty && folded.tableWrites == 0 && folded.reads <= 3, "nothing written; the overflow ends the wait")
        expectUnchanged(table, in: folded)
        let drawn = await moveN(table, script: script)
        defer { try? FileManager.default.removeItem(at: drawn.directory) }
        #expect(drawn.outcome == .placed && drawn.calls == [Self.moveNRightOfW])
    }

    @Test("MB-SEC-041 Visible: nothing is written while the bar can't be read; a bar unreadable for the whole wait refuses with why")
    func visibleArrivalUnreadableBar() async {
        var script = BarScript()
        script.emptyReads = 2
        let late = await moveN(Self.roomy, script: script)
        defer { try? FileManager.default.removeItem(at: late.directory) }
        #expect(late.outcome == .placed && late.calls == [Self.moveNRightOfW] && late.reads > 2, "placed once the bar reads")
        script.emptyReads = 10000
        let never = await moveN(Self.roomy, script: script)
        defer { try? FileManager.default.removeItem(at: never.directory) }
        #expect(never.outcome == .refused("Rebrab can’t read the menu bar now"))
        #expect(never.calls.isEmpty && never.tableWrites == 0 && never.reads == ArrivalPlacement.readyLooks)
    }

    @Test("MB-SEC-041 Visible: a swap or layout apply under way during the wait stops it quietly, with nothing written")
    func visibleArrivalStoppedWaiting() async {
        var table = Self.roomy
        table[Self.key("n")] = nil
        var script = BarScript()
        script.stopped = { log in log.looks >= 2 }
        let run = await moveN(table, script: script)
        defer { try? FileManager.default.removeItem(at: run.directory) }
        #expect(run.outcome == .notConfirmed && run.landing.yielded && run.landing.refused.isEmpty)
        #expect(run.reads == 2 && run.calls.isEmpty && run.count("enter") == 0)
    }

    @Test("MB-SEC-041 Visible: a swap or layout apply, or the user's order, once the lane is held: no move, quietly")
    func visibleArrivalStandsBackUnderTheLane() async {
        var stopped = BarScript()
        stopped.stopped = { log in log.events.contains("enter") }
        var ordered = BarScript()
        ordered.userOrdered = { log in log.events.contains("enter") }
        for (name, script) in [("stopped", stopped), ("the user's order", ordered)] {
            let run = await moveN(Self.roomy, script: script)
            defer { try? FileManager.default.removeItem(at: run.directory) }
            #expect(run.outcome == .notConfirmed && run.landing.yielded && run.landing.refused.isEmpty, "\(name)")
            #expect(run.calls.isEmpty && run.count("enter") == 1 && run.reads == 1, "\(name): no read under the lane, no write")
        }
    }

    @Test("MB-SEC-041 Visible: the user's order after the read under the lane is caught right before the write: no write")
    func visibleArrivalUserOrderedBeforeTheWrite() async {
        var script = BarScript()
        script.userOrdered = { log in
            guard let entered = log.events.lastIndex(of: "enter") else { return false }
            return log.events[entered...].contains("read")
        }
        let run = await moveN(Self.roomy, script: script)
        defer { try? FileManager.default.removeItem(at: run.directory) }
        #expect(run.outcome == .notConfirmed && run.landing.yielded)
        #expect(run.calls.isEmpty && run.tableWrites == 0 && run.count("breaker") == 0, "held before the store was asked")
    }

    @Test("MB-SEC-041 Visible: a settle retry is held when the user ordered the bar since the first write; the first write stands")
    func visibleArrivalRetryHeld() async {
        var script = BarScript()
        script.settles = 1
        script.userOrdered = { log in log.events.contains("breaker") }
        let run = await moveN(Self.roomy, script: script)
        defer { try? FileManager.default.removeItem(at: run.directory) }
        #expect(run.calls == [Self.moveNRightOfW] && run.count("breaker") == 1, "the retry wrote nothing")
        #expect(run.outcome == .placed)
    }

    @Test("MB-SEC-041 Visible: the move pairs from a fresh walk when the store asks for one; a walk that fails writes nothing")
    func visibleArrivalFreshWalk() async {
        var script = BarScript()
        script.forcesFreshWalk = true
        let run = await moveN(Self.roomy, script: script)
        defer { try? FileManager.default.removeItem(at: run.directory) }
        #expect(run.outcome == .placed && run.calls == [Self.moveNRightOfW])
        #expect((run.events.firstIndex(of: "walk") ?? .max) < (run.events.firstIndex(of: "breaker") ?? -1), "walked before the write")
        script.freshWalkFails = true
        let failed = await moveN(Self.roomy, script: script)
        defer { try? FileManager.default.removeItem(at: failed.directory) }
        #expect(failed.outcome == .refused("the order couldn’t be written"))
        #expect(failed.calls.isEmpty && failed.tableWrites == 0 && failed.count("breaker") == 0)
    }

    @Test("MB-SEC-041 Visible: the confirmation walks the bar afresh; walks that fail count as not shown")
    func visibleArrivalConfirmationWalks() async {
        var script = BarScript()
        script.freshWalkFails = true
        let run = await moveN(Self.roomy, script: script)
        defer { try? FileManager.default.removeItem(at: run.directory) }
        #expect(run.outcome == .notConfirmed && run.calls == [Self.moveNRightOfW] && run.tableWrites == 1)
        #expect(run.count("walk") == ArrivalPlacement.besideLooks && run.reads == 2, "the confirmation's reads are walks")
    }

    @Test("MB-SEC-041 Visible: an anchor gone once the lane is held keeps its reason, and the wait ends saying it")
    func visibleArrivalLaneLookKeepsItsReason() async {
        var script = BarScript()
        script.goneUnderLane = ["w"]
        let run = await moveN(Self.roomy, script: script)
        defer { try? FileManager.default.removeItem(at: run.directory) }
        #expect(run.outcome == .refused("the item the New Items marker is next to isn’t on the menu bar"))
        #expect(run.calls.isEmpty && run.count("enter") == ArrivalPlacement.readyLooks)
    }
}

// MARK: MB-SEC-041 in Hidden: through the real concealed write (#152 round 2, item 8)

extension OrderPassGuardTests {
    @Test("A mixed profile removes the spacer from moved scope and protects its key through the concealed and overflow passes")
    func mixedSpacerProfileProtectsThePhysicalPasses() async throws {
        let spacer = try LayoutEditorWorld.spacer()
        let id = try #require(MenuBarSpacerIdentity.currentID(in: spacer.tag.title))
        let a = app("w", "W", x: 1230), b = app("p", "P", x: 1260)
        let manager = MenuBarItemManager()
        manager.positionsDomainAccessCache = (true, .now)
        manager.itemCache[.hidden] = [a, spacer, b]
        let saved = ["hidden": [a.uniqueIdentifier, spacer.uniqueIdentifier, b.uniqueIdentifier]]
        let fixture = ListingFixture(prefix: "MixedSpacerProfile")
        let controller = try fixture.controller(saved: saved)
        let order = ["hidden": [b.uniqueIdentifier, spacer.uniqueIdentifier, a.uniqueIdentifier]]
        let location = try #require(OrderWriteOrigin.ownLocation)
        // A generic table key represents the spacer while its AppKit title is being published.
        let spacerKey = ItemKey.status(location: location, name: "Item-0").rawValue
        let (store, preferences, directory) = make(Self.roomy.merging([spacerKey: 410]) { _, next in next }, bar: Bar(apps: ["w": 1230, "p": 1260]))
        defer { try? FileManager.default.removeItem(at: directory) }
        let spy = WriteSpy(base: store)
        spy.beforeRespace = {
            _ = try? store.patchPositions([spacerKey: 418], hold: PositionWriteHold(label: "concealed collateral") { true })
            #expect(self.value(spacerKey, in: preferences) == 410)
        }
        let inherited = ProfileEdit(moved: [spacer.canonicalIdentifier, a.canonicalIdentifier], apple: AppleScope(owned: [], listed: []))
        let edit = inherited.run {
            manager.prepareProfileEdit(itemSectionMap: [:], itemOrder: order, controller: controller, override: nil, input: .local)
        }
        #expect(!edit.moved.contains(spacer.canonicalIdentifier))
        #expect(edit.moved.contains(a.canonicalIdentifier))
        var ranFollowUp = false
        let applied = await RulesController.$override.withValue(RulesController.Box(controller: controller)) {
            await edit.apply(
                concealed: [.hidden],
                commit: { controller.commitProfileLayout(itemSectionMap: [:], itemOrder: order) },
                shouldApplyOrder: { SpacerOrderProtection.current?.onlyCorrection != true },
                applyVisible: { #expect(!EditScope.moved.contains(spacer.canonicalIdentifier)) },
                writeConcealed: { section in
                    _ = await manager.writeConcealedOrderNow(in: section, store: PermittedPositionStore(wrapping: spy))
                },
                rebalance: {
                    ranFollowUp = true
                    #expect(!ExplicitLayoutEdit.isActive)
                    #expect(SpacerOrderProtection.current?.protectedIDs == [id])
                    _ = try? store.patchPositions([spacerKey: 415], hold: PositionWriteHold(label: "overflow follow-up") { true })
                    #expect(value(spacerKey, in: preferences) == 410)
                }
            )
        }
        #expect(applied && ranFollowUp)
        #expect(spy.calls == ["respaceOrder 2"])
        #expect(controller.record.assignedSection(of: spacer.uniqueIdentifier) == .hidden)

        try ExplicitLayoutEdit.perform {
            _ = try store.patchPositions([spacerKey: 415], hold: PositionWriteHold(label: "later Visible edit") { true })
        }
        #expect(value(spacerKey, in: preferences) == 415)
        withExtendedLifetime(fixture) {}
    }

    @Test("With no spacer corrected, concealed ordering leaves both Visible spacers writable in the overflow follow-up")
    func overflowFollowUpKeepsOrdinarySpacersWritable() async throws {
        let descriptors = [MenuBarSpacer(), MenuBarSpacer()]
        Defaults.set(try JSONEncoder().encode(descriptors), forKey: .menuBarSpacers)
        let names = descriptors.map { MenuBarSpacerIdentity.autosavePrefix + $0.id.uuidString }
        let spacers = names.map { LayoutEditorWorld.item(MenuBarItemTag(namespace: .thaw, title: $0)) }
        let a = app("w", "W", x: 1230), b = app("p", "P", x: 1260)
        let manager = MenuBarItemManager()
        manager.positionsDomainAccessCache = (true, .now)
        manager.itemCache[.visible] = spacers
        manager.itemCache[.hidden] = [a, b]
        let order = ["visible": spacers.map(\.uniqueIdentifier), "hidden": [a.uniqueIdentifier, b.uniqueIdentifier]]
        let fixture = ListingFixture(prefix: "SpacerOverflowFollowUp")
        let controller = try fixture.controller(saved: order)
        let location = try #require(OrderWriteOrigin.ownLocation)
        let keys = names.map { ItemKey.status(location: location, name: $0).rawValue }
        let after = [keys[0]: 420.0, keys[1]: 440.0]
        let initial = Self.roomy.merging([keys[0]: 400, keys[1]: 430]) { _, next in next }
        let (store, _, directory) = make(initial, bar: Bar(apps: ["w": 1230, "p": 1260]))
        defer { try? FileManager.default.removeItem(at: directory) }
        let spy = WriteSpy(base: store)
        let edit = manager.prepareProfileEdit(itemSectionMap: [:], itemOrder: order, controller: controller, override: nil, input: .local)
        await RulesController.$override.withValue(RulesController.Box(controller: controller)) {
            await edit.apply(
                concealed: [.hidden],
                commit: { controller.commitProfileLayout(itemSectionMap: [:], itemOrder: order) },
                shouldApplyOrder: { SpacerOrderProtection.current?.onlyCorrection != true },
                applyVisible: {},
                writeConcealed: {
                    _ = await manager.writeConcealedOrderNow(in: $0, store: PermittedPositionStore(wrapping: spy))
                },
                rebalance: {
                    #expect(SpacerOrderProtection.current?.protectedIDs.isEmpty == true)
                    _ = try? store.patchPositions(after, hold: PositionWriteHold(label: "overflow Visible plan") { true })
                }
            )
        }
        #expect(spy.calls == ["respaceOrder 2"])
        #expect(store.readRawPositions().filter { keys.contains($0.key) } == after)
        withExtendedLifetime(fixture) {}
    }

    @Test("Rebuild writes the position of a stuck item alongside a withdrawn spacer")
    func rebuildRepairsItsNamedTarget() async throws {
        let spacer = try LayoutEditorWorld.spacer()
        let stuck = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.w"), title: "W"),
            windowID: 9601, ownerPID: 100, sourcePID: Self.pid("w"), bounds: .zero, title: "W", isOnScreen: false
        )
        let neighbor = app("p", "P", x: 1260)
        let saved = ["hidden": [stuck.uniqueIdentifier, neighbor.uniqueIdentifier, spacer.uniqueIdentifier]]
        let world = LayoutEditorWorld()
        world.seat([stuck, neighbor], in: .hidden)
        let manager = world.appState.itemManager
        manager.appState = world.appState
        manager.positionsDomainAccessCache = (true, .now)
        let fixture = ListingFixture(prefix: "RebuildStuckWithSpacer")
        let controller = try fixture.controller(saved: saved)
        world.appState.menuBarManager.sectionController = controller
        let (store, preferences, directory) = make(Self.roomy, bar: Bar(apps: ["p": 1260]))
        defer { try? FileManager.default.removeItem(at: directory) }
        let backupFolder = directory.appending(path: "backups", directoryHint: .isDirectory)
        let request = LayoutBackups.BackupRequests()
        request.seed = LayoutBackups.backup(
            itemSectionMap: [:], itemOrder: saved, pinnedHidden: [], pinnedAlwaysHidden: [],
            table: nil, reason: .beforeRebuild, build: "test"
        )
        let key = Self.key("w")
        let newValue: Double = 281
        let spy = WriteSpy(base: store)
        spy.overrideRespace = { order in
            #expect(order == [stuck.uniqueIdentifier, neighbor.uniqueIdentifier])
            #expect(EditScope.moved == [stuck.canonicalIdentifier])
            guard let hold = PositionWriteHold.current else { return [] }
            return (try? store.patchPositions([key: newValue], hold: hold)) ?? []
        }
        let result = try await MenuBarPositionStoreProvider.$testStore.withValue(spy) {
            try await LayoutBackups.$asked.withValue(request) {
                try await LayoutBackups.rebuild(appState: world.appState, folder: backupFolder, preflight: {}) { _ in [:] }
            }
        }
        #expect(result.spacersKeptVisible == nil && result.keysWritten == 1)
        #expect(value(key, in: preferences) == newValue)
        #expect(value(Self.key("p"), in: preferences) == Self.roomy[Self.key("p")])
        withExtendedLifetime(fixture) {}
    }

    @Test("A second drop commit keeps the withdrawn spacer’s slot while ordering the other items")
    func twoDropCommitsKeepTheOrderPass() async throws {
        let spacer = try LayoutEditorWorld.spacer()
        let a = app("w", "W", x: 1230), b = app("p", "P", x: 1260)
        let fixture = ListingFixture(prefix: "TwoDropCommits")
        let controller = try fixture.controller(saved: ["hidden": [a.uniqueIdentifier, b.uniqueIdentifier]])
        let manager = MenuBarItemManager()
        manager.positionsDomainAccessCache = (true, .now)
        manager.itemCache[.hidden] = [a, b, spacer]
        let (store, preferences, directory) = make(Self.roomy, bar: Bar(apps: ["w": 1230, "p": 1260]))
        defer { try? FileManager.default.removeItem(at: directory) }
        let spy = WriteSpy(base: store)
        let order = [b.uniqueIdentifier, a.uniqueIdentifier]
        await RulesController.$override.withValue(RulesController.Box(controller: controller)) {
            await ExplicitLayoutEdit.perform {
                controller.setSectionOrder(order, for: .hidden)
                controller.commit(reapply: false) { $0.setSection(.hidden, identifiers: [spacer.uniqueIdentifier], drawn: []) }
                controller.setSectionOrder(order, for: .hidden)
                #expect(controller.record.members(of: .hidden) == order + [spacer.uniqueIdentifier])
                #expect(SpacerOrderProtection.current?.onlyCorrection == false)
                let wrote = await manager.writeConcealedOrderNow(in: .hidden, store: PermittedPositionStore(wrapping: spy))
                #expect(wrote)
            }
        }
        #expect(preferences.writeCount > 0)
        let repaired = store.readRawPositions()
        #expect((repaired[Self.key("p")] ?? 0) > (repaired[Self.key("w")] ?? 0))
        withExtendedLifetime(fixture) {}
    }

    @Test("Reapplying the same spacer profile repairs drift without reporting a correction")
    func reapplyRepairsDriftAfterSpacerCorrection() async throws {
        let spacer = try LayoutEditorWorld.spacer()
        let a = app("w", "W", x: 1230), b = app("p", "P", x: 1260)
        let order = ["hidden": [a.uniqueIdentifier, b.uniqueIdentifier, spacer.uniqueIdentifier]]
        let fixture = ListingFixture(prefix: "ReapplySpacerProfile")
        let controller = try fixture.controller(saved: order)
        let manager = MenuBarItemManager()
        manager.positionsDomainAccessCache = (true, .now)
        manager.itemCache[.hidden] = [a, b, spacer]
        let (store, preferences, directory) = make(Self.roomy, bar: Bar(apps: ["w": 1230, "p": 1260]))
        defer { try? FileManager.default.removeItem(at: directory) }
        let spy = WriteSpy(base: store)
        let key = Self.key("w")
        let apply = {
            let edit = manager.prepareProfileEdit(itemSectionMap: [:], itemOrder: order, controller: controller, override: nil, input: .local)
            var correctedLive = Set<UUID>()
            let applied = await edit.apply(
                concealed: [.hidden],
                commit: { correctedLive = controller.commitProfileLayout(itemSectionMap: [:], itemOrder: order).correctedInLiveRecord },
                shouldApplyOrder: { SpacerOrderProtection.current?.onlyCorrection != true },
                applyVisible: {},
                writeConcealed: { section in
                    _ = await manager.writeConcealedOrderNow(in: section, store: PermittedPositionStore(wrapping: spy))
                }
            )
            return (applied, correctedLive)
        }

        await RulesController.$override.withValue(RulesController.Box(controller: controller)) {
            let (firstRan, firstCorrection) = await apply()
            #expect(firstRan && firstCorrection.isEmpty)
            #expect(spy.calls == ["respaceOrder 2"])
            Self.setValue(key, 230, in: preferences)
            let (secondRan, secondCorrection) = await apply()
            #expect(secondRan && secondCorrection.isEmpty)
            #expect(spy.calls == ["respaceOrder 2", "respaceOrder 2"])
            let restored = store.readRawPositions()
            #expect((restored[key] ?? 0) > (restored[Self.key("p")] ?? 0))
        }
        withExtendedLifetime(fixture) {}
    }

    @Test("The controller's concealed-order pass excludes a still-listed spacer before planning")
    func concealedWriterExcludesAStaleSpacerFromTargets() async throws {
        let spacer = try LayoutEditorWorld.spacer()
        let a = app("w", "W", x: 1230), b = app("p", "P", x: 1260)
        let fixture = ListingFixture(prefix: "StaleSpacerConcealedOrder")
        let controller = try fixture.controller(
            saved: ["hidden": [b.uniqueIdentifier, spacer.uniqueIdentifier, a.uniqueIdentifier]]
        )
        let manager = MenuBarItemManager()
        manager.positionsDomainAccessCache = (true, .now)
        manager.itemCache[.hidden] = [a, spacer, b]
        let (store, _, directory) = make(Self.roomy, bar: Bar(apps: ["w": 1230, "p": 1260]))
        defer { try? FileManager.default.removeItem(at: directory) }
        let spy = WriteSpy(base: store)
        await RulesController.$override.withValue(RulesController.Box(controller: controller)) {
            await ExplicitLayoutEdit.perform {
                _ = await manager.writeConcealedOrderNow(in: .hidden, store: PermittedPositionStore(wrapping: spy))
            }
        }
        #expect(spy.calls == ["respaceOrder 2"])
        withExtendedLifetime(fixture) {}
    }

    /// What a Hidden placement of N right of anchor did, through ArrivalPlacement.place and the real
    /// MenuBarItemManager.writeConcealedOrderNow against a fake table under spy, its record a real controller's.
    private struct HiddenRun {
        let posted: [LayoutBarFeedbackCenter.Refusal]
        let record: [String]
        let calls: [String]
        let tableWrites: Int
        let preferences: InMemoryPreferences
        let directory: URL
    }

    private func placeHidden(
        _ table: [String: Double], saved: [String], anchor: String = "com.example.w:W", revealed: MenuBarSectionName? = nil
    ) async throws -> HiddenRun {
        let (store, preferences, directory) = make(table, bar: Bar(apps: Self.drawnAt))
        let spy = WriteSpy(base: store)
        let controller = try ListingFixture(prefix: "OrderPassGuardTests").controller(saved: ["hidden": saved])
        controller.revealedSubject.send(revealed)
        let manager = MenuBarItemManager()
        // The fake table is MenuBarAgent's, which honours it (menuBarAgentIgnoresPreferredPositions reads the real domain).
        manager.positionsDomainAccessCache = (true, .now)
        manager.itemCache[.hidden] = ["n", "u1", "w", "p"].map { app($0, Self.titles[$0] ?? $0, x: Self.drawnAt[$0] ?? 0) }
        let marker = NewItemsPlacement(sectionKey: "hidden", anchorIdentifier: anchor, relation: .rightOfAnchor)
        let log = ArrivalPlacementTests.Log()
        var environment = ArrivalPlacementTests.environment(log)
        environment.markerIndex = { section, others in
            ArrivalPlacement.userSetMarkerIndex(marker, markerSection: .hidden, newItemsSection: .hidden, in: section, among: others)
        }
        environment.commit = { identifier, section, index in controller.commitArrival(identifier, in: section, markerIndex: index) }
        environment.uncommit = { controller.uncommitArrival($0) }
        let permitted = PermittedPositionStore(wrapping: spy)
        environment.writeConcealed = { await manager.writeConcealedOrderNow(in: $0, store: permitted) }
        let before = preferences.writeCount
        await RulesController.$override.withValue(RulesController.Box(controller: controller)) {
            await ArrivalPlacement.place(NewIconArrivals.Placement(identifier: "com.example.n:N", section: .hidden, isNewApp: true), in: environment)
        }
        return HiddenRun(
            posted: log.posted, record: controller.sectionItemOrder[.hidden] ?? [], calls: spy.calls,
            tableWrites: preferences.writeCount - before, preferences: preferences, directory: directory
        )
    }

    private static let hiddenSaved = ["com.example.n:N", "com.example.u1:U1", "com.example.w:W", "com.example.p:P"]

    @Test("A placement writes Defaults (a swap's memory of the user's moves), so this suite runs on a scratch store")
    func placementWritesOnAScratchStore() async throws {
        #expect(ScratchDefaults.isInstalled, "OrderPassGuardTests runs under .scratchDefaults")
        var memory = SwapMemory(sectionsBefore: [:], sectionsSwapped: [:], orderBefore: [:])
        memory.phase = .swapped
        memory.save()
        let run = try await placeHidden(Self.roomy, saved: Self.hiddenSaved)
        defer { try? FileManager.default.removeItem(at: run.directory) }
        #expect(SwapMemory.load()?.movedByUser == ["com.example.n:N"], "the placement is the user's move for a swap in flight")
    }

    @Test("MB-SEC-041 Hidden, through the real concealed write: the icon's key alone, one table write, the record at the marker")
    func hiddenArrivalWritesItsKeyAlone() async throws {
        let run = try await placeHidden(Self.roomy, saved: Self.hiddenSaved)
        defer { try? FileManager.default.removeItem(at: run.directory) }
        #expect(run.posted.isEmpty && run.tableWrites == 1 && run.calls == ["respaceOrder 4"])
        #expect(run.record == ["com.example.u1:U1", "com.example.w:W", "com.example.n:N", "com.example.p:P"])
        let placed = value(Self.key("n"), in: run.preferences) ?? 600
        #expect(placed < 242.5 && placed > 237, "N lands between W and P")
        for key in Self.roomy.keys where key != Self.key("n") {
            #expect(value(key, in: run.preferences) == Self.roomy[key], "\(key) is exactly as it was")
        }
    }

    @Test("MB-SEC-041 Hidden, through the real concealed write: each refusal says why once, the table is unchanged, the place comes out")
    func hiddenArrivalRefusals() async throws {
        var unkeyed = Self.roomy
        unkeyed[Self.key("n")] = nil
        let cases: [(name: String, table: [String: Double], saved: [String], anchor: String, revealed: MenuBarSectionName?, reason: String)] = [
            ("revealed", Self.roomy, Self.hiddenSaved, "com.example.w:W", .hidden, "the section is shown"),
            // X is in the record but not listed, so the order written names N alone.
            ("one item", Self.roomy, ["com.example.n:N", "com.example.x:X"], "com.example.x:X", nil, "its section has nothing else to order it against"),
            ("no key", unkeyed, Self.hiddenSaved, "com.example.w:W", nil, "macOS hasn’t given it a place in the order yet"),
        ]
        for item in cases {
            let run = try await placeHidden(item.table, saved: item.saved, anchor: item.anchor, revealed: item.revealed)
            defer { try? FileManager.default.removeItem(at: run.directory) }
            #expect(run.posted.map(\.message) == ["Rebrab left it where macOS put it, in its section: \(item.reason)."], "\(item.name)")
            #expect(run.tableWrites == 0, "\(item.name): nothing written")
            #expect(run.record == item.saved, "\(item.name): the place came out of the record again")
            for key in item.table.keys {
                #expect(value(key, in: run.preferences) == item.table[key], "\(item.name): \(key) is exactly as it was")
            }
        }
    }
}

/// The store's write calls, as "move <item> right of <anchor>" or "<kind> <count>", forwarded to the real store.
@MainActor
private final class WriteSpy: MenuBarPositionStoring {
    let base: MechanismPositionStore
    private(set) var calls: [String] = []
    var beforeRespace: (() -> Void)?
    var overrideRespace: (([String]) -> [String])?

    init(base: MechanismPositionStore) {
        self.base = base
    }

    func currentPositions() -> [String: Int] { base.currentPositions() }
    func readPositions() -> [String: Int] { base.readPositions() }
    func readRawPositions() -> [String: Double] { base.readRawPositions() }
    func positionsDomainIsAccessible() -> Bool { base.positionsDomainIsAccessible() }
    func parseStatusKey(_ key: String) -> PositionStatusKey? { base.parseStatusKey(key) }
    func isParkedWeight(_ weight: Int) -> Bool { base.isParkedWeight(weight) }
    /// Writes the store says an app's order hasn't stood after yet: each takes a deadline of now.
    var settles = 0

    func takeSettleDeadline() -> ContinuousClock.Instant? {
        guard settles > 0 else { return base.takeSettleDeadline() }
        settles -= 1
        return .now
    }
    /// The store asks for a fresh walk to pair from, whatever the items.
    var forcesFreshWalk = false

    func needsFreshWalk(for items: [MenuBarItem]) -> Bool { forcesFreshWalk || base.needsFreshWalk(for: items) }
    func endRetry() { base.endRetry() }
    func isProvenAbsent(_ key: String) -> Bool { base.isProvenAbsent(key) }
    func resetAbsenceEvidence() { base.resetAbsenceEvidence() }

    @discardableResult
    func recordAbsenceEvidence(seen: Set<String>, blank: Set<String>) -> Set<String> {
        base.recordAbsenceEvidence(seen: seen, blank: blank)
    }

    func resolveKey(for item: MenuBarItem, existingKeys: [String], positions: [String: Int], liveItems: [MenuBarItem]) -> String? {
        base.resolveKey(for: item, existingKeys: existingKeys, positions: positions, liveItems: liveItems)
    }

    @discardableResult
    func move(item: MenuBarItem, to destination: MoveDestination, liveItems: [MenuBarItem], experimentalSystemItemHiding: Bool) -> Bool {
        calls.append("move \(item.canonicalIdentifier) \(destination.isRightward ? "right" : "left") of \(destination.targetItem.canonicalIdentifier)")
        return base.move(item: item, to: destination, liveItems: liveItems, experimentalSystemItemHiding: experimentalSystemItemHiding)
    }

    func applyOrder(desiredOrder: [String], liveItems: [MenuBarItem], experimentalSystemItemHiding: Bool) -> [String] {
        calls.append("applyOrder \(desiredOrder.count)")
        return base.applyOrder(desiredOrder: desiredOrder, liveItems: liveItems, experimentalSystemItemHiding: experimentalSystemItemHiding)
    }

    func respaceOrder(desiredOrder: [String], liveItems: [MenuBarItem], experimentalSystemItemHiding: Bool) -> [String] {
        calls.append("respaceOrder \(desiredOrder.count)")
        beforeRespace?()
        if let overrideRespace { return overrideRespace(desiredOrder) }
        return base.respaceOrder(desiredOrder: desiredOrder, liveItems: liveItems, experimentalSystemItemHiding: experimentalSystemItemHiding)
    }

    func breakTiedSiblingWeights(liveItems: [MenuBarItem]) -> [String] {
        calls.append("breakTiedSiblingWeights")
        return base.breakTiedSiblingWeights(liveItems: liveItems)
    }

    func applyControlItemOrder(desiredOrder: [MenuBarItem], opaqueVisibleKeys: [String], liveItems: [MenuBarItem]) -> [String] {
        calls.append("applyControlItemOrder \(desiredOrder.count)")
        return base.applyControlItemOrder(desiredOrder: desiredOrder, opaqueVisibleKeys: opaqueVisibleKeys, liveItems: liveItems)
    }

    func patchPositions(_ values: [String: Double], hold: PositionWriteHold) throws -> [String] {
        calls.append("patch \(values.count)")
        return try base.patchPositions(values, hold: hold)
    }

    func removePositions(_ keys: Set<String>, hold: PositionWriteHold) throws -> [String] {
        calls.append("remove \(keys.count)")
        return try base.removePositions(keys, hold: hold)
    }
}

/// Counts down from a number, from whichever thread asks.
private final class CountDown: @unchecked Sendable {
    private let lock = NSLock()
    private var left: Int

    init(_ count: Int) {
        left = count
    }

    /// True while any of the count is left, taking one.
    func take() -> Bool {
        lock.withLock {
            guard left > 0 else { return false }
            left -= 1
            return true
        }
    }
}

/// Set once, from whichever thread asks first.
private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool {
        lock.withLock { value }
    }

    /// True the first time only.
    func set() -> Bool {
        lock.withLock {
            defer { value = true }
            return !value
        }
    }
}
