//
//  IslandGeometryTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import NotchCore
import Testing

@Suite("Island geometry")
struct IslandGeometryTests {
    /// A 1512×982 main screen with a 152×32 notch centred at the top.
    private static let main = NotchScreenMetrics(
        screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
        notch: CGRect(x: 680, y: 950, width: 152, height: 32)
    )

    /// A notched screen to the right of the main one, raised by 100 pt, notch near its right edge.
    private static let offset = NotchScreenMetrics(
        screenFrame: CGRect(x: 1512, y: 100, width: 1000, height: 800),
        notch: CGRect(x: 2400, y: 868, width: 100, height: 32)
    )

    @Test("The tracking frame is the notch rect only")
    func trackingFrameIsNotch() {
        #expect(IslandGeometry.trackingFrame(Self.main) == Self.main.notch)
        #expect(IslandGeometry.trackingFrame(Self.offset) == Self.offset.notch)
    }

    @Test("Compact without the left ear adds only the right ear")
    func compactWithoutLeftEar() {
        let frame = IslandGeometry.compactFrame(Self.main, earWidth: 40, showsLeftEar: false)
        #expect(frame == CGRect(x: 680, y: 950, width: 192, height: 32))
    }

    @Test("Compact with the left ear adds both ears")
    func compactWithLeftEar() {
        let frame = IslandGeometry.compactFrame(Self.main, earWidth: 40, showsLeftEar: true)
        #expect(frame == CGRect(x: 640, y: 950, width: 232, height: 32))
    }

    @Test("A negative ear width is treated as zero")
    func compactNegativeEar() {
        let frame = IslandGeometry.compactFrame(Self.main, earWidth: -20, showsLeftEar: true)
        #expect(frame == Self.main.notch)
    }

    @Test("The drop frame is centred on the notch and hangs from the screen top")
    func dropFrameCentred() {
        let frame = IslandGeometry.dropFrame(Self.main, contentSize: CGSize(width: 400, height: 200))
        #expect(frame == CGRect(x: 556, y: 750, width: 400, height: 232))
        #expect(frame.midX == Self.main.notch.midX)
        #expect(frame.maxY == Self.main.screenFrame.maxY)
    }

    @Test("The drop frame is at least as wide as the notch")
    func dropFrameAtLeastNotchWide() {
        let frame = IslandGeometry.dropFrame(Self.main, contentSize: CGSize(width: 50, height: 10))
        #expect(frame == CGRect(x: 680, y: 940, width: 152, height: 42))

        let empty = IslandGeometry.dropFrame(Self.main, contentSize: CGSize(width: -10, height: -10))
        #expect(empty == Self.main.notch)
    }

    @Test("The drop frame is clamped on screen, on a screen that isn't at the origin")
    func dropFrameClampedOnScreen() {
        let nearEdge = IslandGeometry.dropFrame(Self.offset, contentSize: CGSize(width: 400, height: 100))
        #expect(nearEdge == CGRect(x: 2112, y: 768, width: 400, height: 132))
        #expect(nearEdge.maxX == Self.offset.screenFrame.maxX)
        #expect(nearEdge.maxY == Self.offset.screenFrame.maxY)

        let leftNotch = NotchScreenMetrics(
            screenFrame: CGRect(x: -800, y: 0, width: 800, height: 600),
            notch: CGRect(x: -790, y: 570, width: 100, height: 30)
        )
        let nearLeft = IslandGeometry.dropFrame(leftNotch, contentSize: CGSize(width: 300, height: 50))
        #expect(nearLeft == CGRect(x: -800, y: 520, width: 300, height: 80))
    }

    @Test("The drop frame never exceeds the screen")
    func dropFrameNeverExceedsScreen() {
        let huge = IslandGeometry.dropFrame(Self.offset, contentSize: CGSize(width: 5000, height: 5000))
        #expect(huge == Self.offset.screenFrame)
    }

    @Test("leftEarFits is false without a menu frame")
    func leftEarNilFrame() {
        #expect(!IslandGeometry.leftEarFits(applicationMenuFrame: nil, metrics: Self.main, earWidth: 40))
        #expect(!IslandGeometry.leftEarFits(applicationMenuFrame: .null, metrics: Self.main, earWidth: 40))
    }

    @Test("leftEarFits is true when the menus end at least the margin left of the ear")
    func leftEarFitsAtMargin() {
        // The ear starts at 680 - 40 = 640, so the menus may end at 640 - 8 = 632.
        let edge = 640 - IslandGeometry.leftEarMargin
        let justFits = CGRect(x: 0, y: 950, width: edge, height: 32)
        #expect(IslandGeometry.leftEarFits(applicationMenuFrame: justFits, metrics: Self.main, earWidth: 40))

        let wellClear = CGRect(x: 0, y: 950, width: 300, height: 32)
        #expect(IslandGeometry.leftEarFits(applicationMenuFrame: wellClear, metrics: Self.main, earWidth: 40))
    }

    @Test("leftEarFits is false when the menus reach into the margin or the ear")
    func leftEarOverlapping() {
        let edge = 640 - IslandGeometry.leftEarMargin
        let intoMargin = CGRect(x: 0, y: 950, width: edge + 1, height: 32)
        #expect(!IslandGeometry.leftEarFits(applicationMenuFrame: intoMargin, metrics: Self.main, earWidth: 40))

        let intoEar = CGRect(x: 0, y: 950, width: 660, height: 32)
        #expect(!IslandGeometry.leftEarFits(applicationMenuFrame: intoEar, metrics: Self.main, earWidth: 40))

        let pastNotch = CGRect(x: 0, y: 950, width: 1000, height: 32)
        #expect(!IslandGeometry.leftEarFits(applicationMenuFrame: pastNotch, metrics: Self.main, earWidth: 40))
    }

    @Test("leftEarFits is false with no ear width", arguments: [CGFloat(0), -5])
    func leftEarZeroWidth(earWidth: CGFloat) {
        let tiny = CGRect(x: 0, y: 950, width: 10, height: 32)
        #expect(!IslandGeometry.leftEarFits(applicationMenuFrame: tiny, metrics: Self.main, earWidth: earWidth))
    }

    @Test("coreGraphicsRect flips the y axis about the main screen's height")
    func coreGraphicsFlip() {
        let notch = IslandGeometry.coreGraphicsRect(Self.main.notch, mainScreenHeight: 982)
        #expect(notch == CGRect(x: 680, y: 0, width: 152, height: 32))

        let below = IslandGeometry.coreGraphicsRect(CGRect(x: -100, y: -300, width: 50, height: 100), mainScreenHeight: 982)
        #expect(below == CGRect(x: -100, y: 1182, width: 50, height: 100))

        let raised = IslandGeometry.coreGraphicsRect(Self.offset.notch, mainScreenHeight: 982)
        #expect(raised == CGRect(x: 2400, y: 82, width: 100, height: 32))
    }

    // MARK: S2

    @Test("The reserved right ear is the ear beside the notch, whatever is live")
    func reservedRightEar() {
        #expect(IslandGeometry.reservedRightEar(Self.main, earWidth: 34) == CGRect(x: 832, y: 950, width: 34, height: 32))
        #expect(IslandGeometry.reservedRightEar(Self.main, earWidth: -5).width == 0)
    }

    @Test("The drawn right ear narrows to stop short of the first item; unknown items leave it whole")
    func drawnRightEar() {
        // The notch ends at 832.
        #expect(IslandGeometry.drawnRightEarWidth(Self.main, earWidth: 34, firstItemMinX: nil) == 34)
        #expect(IslandGeometry.drawnRightEarWidth(Self.main, earWidth: 34, firstItemMinX: 900) == 34)
        #expect(IslandGeometry.drawnRightEarWidth(Self.main, earWidth: 80, firstItemMinX: 860) == 24)
        #expect(IslandGeometry.drawnRightEarWidth(Self.main, earWidth: 34, firstItemMinX: 833) == 0)
        #expect(IslandGeometry.drawnRightEarWidth(Self.main, earWidth: 34, firstItemMinX: 100) == 34, "An item left of the notch isn't beside it")
    }

    @Test("The capsule's room runs from the last menu to the first item, and nil menus leave none")
    func capsuleRoom() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        #expect(IslandGeometry.capsuleRoom(menuMaxX: 400, firstItemMinX: 1000, screenFrame: screen) == 400 ... 1000)
        #expect(IslandGeometry.capsuleRoom(menuMaxX: 400, firstItemMinX: nil, screenFrame: screen) == 400 ... 1440)
        #expect(IslandGeometry.capsuleRoom(menuMaxX: nil, firstItemMinX: 1000, screenFrame: screen) == nil)
        #expect(IslandGeometry.capsuleRoom(menuMaxX: 1100, firstItemMinX: 1000, screenFrame: screen) == nil)
    }

    @Test("Standing in for a notchless display, the room is the wider side of the notch")
    func capsuleRoomAvoidsNotch() {
        let room = IslandGeometry.capsuleRoom(
            menuMaxX: 300,
            firstItemMinX: 900,
            screenFrame: Self.main.screenFrame,
            avoiding: Self.main.notch
        )
        #expect(room == 300 ... 680)
    }

    @Test("The pill sits centred inside the bar, and a narrow room draws nothing")
    func capsulePill() throws {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let pill = try #require(IslandGeometry.capsulePill(room: 400 ... 1000, screenFrame: screen, barHeight: 24))
        #expect(pill.midX == 700)
        #expect(pill.maxY == 897)
        #expect(pill.height == 18)
        #expect(pill.width == IslandGeometry.capsuleIdleWidth)
        let tooNarrow = 400 ... 400 + IslandGeometry.capsuleIdleWidth + 2 * IslandGeometry.capsuleMargin - 1
        #expect(IslandGeometry.capsulePill(room: tooNarrow, screenFrame: screen, barHeight: 24) == nil)
        #expect(IslandGeometry.capsulePill(room: nil, screenFrame: screen, barHeight: 24) == nil)
    }

    @Test("The compact pill grows by an ear on each side, only as far as the room allows")
    func capsuleCompact() {
        let pill = CGRect(x: 664, y: 879, width: 72, height: 18)
        #expect(IslandGeometry.capsuleCompact(pill: pill, room: 400 ... 1000, earWidth: 34) == pill.insetBy(dx: -34, dy: 0))
        #expect(IslandGeometry.capsuleCompact(pill: pill, room: 646 ... 754, earWidth: 34) == pill.insetBy(dx: -10, dy: 0))
    }
}

@Suite("Display choice (NS-SURF-011)")
struct DisplayChoiceTests {
    private let builtIn = DisplayCandidate(identity: "built-in", hasNotch: true, isMain: false)
    private let external = DisplayCandidate(identity: "external", hasNotch: false, isMain: true)
    private let second = DisplayCandidate(identity: "second", hasNotch: false, isMain: false)

    private func pick(_ choice: NotchDisplayChoice, _ candidates: [DisplayCandidate], active: String? = nil, capsule: Bool = true) -> [String] {
        choice.displays(among: candidates, active: active, showsWithoutNotch: capsule)
    }

    @Test("The notch display only never draws a capsule")
    func notchOnly() {
        #expect(pick(.notchOnly, [builtIn, external]) == ["built-in"])
        #expect(pick(.notchOnly, [external]).isEmpty)
    }

    @Test("Preferring the notch falls back to the main display's capsule, if capsules are on")
    func preferNotch() {
        #expect(pick(.preferNotch, [builtIn, external]) == ["built-in"])
        #expect(pick(.preferNotch, [external, second]) == ["external"])
        #expect(pick(.preferNotch, [external, second], capsule: false).isEmpty)
    }

    @Test("Every notch display, and every display")
    func everyDisplay() {
        #expect(pick(.everyNotch, [builtIn, external]) == ["built-in"])
        #expect(pick(.every, [builtIn, external, second]) == ["built-in", "external", "second"])
        #expect(pick(.every, [builtIn, external], capsule: false) == ["built-in"])
    }

    @Test("Following the display in use picks the active one, else the main one")
    func followActive() {
        #expect(pick(.followActive, [builtIn, external], active: "built-in") == ["built-in"])
        #expect(pick(.followActive, [builtIn, external], active: "external") == ["external"])
        #expect(pick(.followActive, [builtIn, external], active: "gone") == ["external"])
        #expect(pick(.followActive, [builtIn, external], active: "external", capsule: false).isEmpty)
    }

    @Test("Raw values are the stored format")
    func rawValues() {
        #expect(NotchDisplayChoice.allCases.map(\.rawValue) == ["notchOnly", "preferNotch", "everyNotch", "every", "followActive"])
        #expect(NotchDisplayChoice.default == .preferNotch)
    }
}
