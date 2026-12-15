//
//  ParkedOwnIconTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// Rebrab's icon registered and in the walk, with its frame parked off the bar (x = -1): macOS chooses not to draw it, as while
/// Standard hiding hides anything and Rebrab runs from outside /Applications (seen live on 27.2.1, 2026-11-29). A read-only state
/// of its own: never the missing-icon flag, so the icon placement never runs; Layout says why, and the log says it once.
@MainActor
@Suite("Rebrab's own icon parked off the bar")
struct ParkedOwnIconTests {
    /// A store of each test's own for its manager, so what it saves never reaches Rebrab's defaults or another
    /// test's (#217).
    private let suites = ScratchSuites(prefix: "ParkedOwnIcon")

    private let pid = ProcessInfo.processInfo.processIdentifier

    /// Rebrab's icon in a walk, at `frame`, beside one other app's item.
    private func walk(iconFrame: CGRect) -> [MenuBarItem] {
        [
            MenuBarItem(
                tag: MenuBarItemTag(namespace: .string("com.example.app"), title: "Item", instanceIndex: 0),
                windowID: 1000, ownerPID: 100, sourcePID: 200,
                bounds: CGRect(x: 1000, y: 0, width: 24, height: 24), title: "Item", isOnScreen: true
            ),
            MenuBarItem(
                tag: .visibleControlItem, windowID: 2000, ownerPID: pid, sourcePID: pid,
                bounds: iconFrame, title: "Rebrab", isOnScreen: true
            ),
        ]
    }

    /// What retentionVerdict resolves for a walk: the icon found by its tag, parked by its frame alone.
    private func resolve(_ items: [MenuBarItem], settling: Bool = false) -> ControlRegistration {
        let icon = items.first { $0.tag.matchesVisibleControlItem }
        return ControlRegistration.resolve(
            iconListed: icon != nil,
            iconParked: icon.map { ControlRegistration.isParked(iconFrame: $0.bounds) } ?? false,
            folded: false,
            isSettling: settling,
            hasPublishedCache: true,
            wasAbsent: false
        )
    }

    private let parkedFrame = CGRect(x: -1, y: 1121.5, width: 35, height: 24)
    private let drawnFrame = CGRect(x: 1103.5, y: 0, width: 35, height: 24)

    @Test("A parked frame gives the parked state, and never the missing-icon flag")
    func parkedFrameIsItsOwnState() {
        #expect(resolve(walk(iconFrame: parkedFrame)) == .parked)
        #expect(resolve(walk(iconFrame: parkedFrame), settling: true) == .parked)
        #expect(resolve(walk(iconFrame: CGRect(x: 1103.5, y: 0, width: 0, height: 0))) == .parked, "no size is parked too")
        #expect(!ControlRegistration.parked.controlsMissing(isSettling: false))
        #expect(!ControlRegistration.parked.controlsMissing(isSettling: true))
        #expect(!ControlRegistration.parked.publishesWithoutIcon, "the icon is in the walk: the scan is a whole one")
        let manager = MenuBarItemManager(defaultsStore: suites.store())
        manager.noteControlRegistration(.parked)
        #expect(manager.controlRegistration == .parked && !manager.areControlItemsMissing)
    }

    @Test("A drawn icon clears it, and a bar that slid away (auto-hide, full screen) isn't parked")
    func drawnIconClearsIt() {
        #expect(resolve(walk(iconFrame: drawnFrame)) == .listed)
        #expect(resolve(walk(iconFrame: CGRect(x: 1103.5, y: -24, width: 35, height: 24))) == .listed, "keeps its x and size")
        let manager = MenuBarItemManager(defaultsStore: suites.store())
        manager.noteControlRegistration(.parked)
        manager.noteControlRegistration(resolve(walk(iconFrame: drawnFrame)))
        #expect(manager.controlRegistration == .listed && !manager.areControlItemsMissing)
        #expect(!OutOfRoomWarning.isIconParked(registration: manager.controlRegistration))
        #expect(OutOfRoomWarning.isIconParked(registration: .parked))
        #expect(!OutOfRoomWarning.isIconParked(registration: .folded) && !OutOfRoomWarning.isIconParked(registration: nil))
    }

    @Test("The icon placement isn't called: a parked run never gives it a missing icon")
    func placerNotCalled() {
        // A launch that settles, then a long parked stay, a drawn scan and a second parked stay: the flag each scan sets, fed to
        // the placement's own decision as its observation does.
        let scans: [(CGRect, Bool)] = Array(repeating: (parkedFrame, true), count: 20) + Array(repeating: (parkedFrame, false), count: 100)
            + [(drawnFrame, false)] + Array(repeating: (parkedFrame, false), count: 50)
        var armed = true
        var placements = 0
        for (frame, settling) in scans {
            let missing = resolve(walk(iconFrame: frame), settling: settling).controlsMissing(isSettling: settling)
            if OwnIconPlacer.shouldPlace(missing: missing, armed: &armed) { placements += 1 }
        }
        #expect(placements == 0)
        // The folded icon, by contrast, does reach it once settling ends.
        var foldedArmed = true
        #expect(OwnIconPlacer.shouldPlace(missing: ControlRegistration.folded.controlsMissing(isSettling: false), armed: &foldedArmed))
    }

    @Test("The log says it once per change, not per scan, and says when macOS draws the icon again")
    func loggedOncePerChange() {
        var previous: String?
        var lines: [String] = []
        let states: [(ControlRegistration, Bool)] = [(.listed, true)] + Array(repeating: (.parked, true), count: 50)
            + Array(repeating: (.parked, false), count: 100) + Array(repeating: (.listed, false), count: 50) + [(.parked, false)]
        for (state, settling) in states {
            let change = ControlRegistration.logChange(previous: previous, state: state, isSettling: settling)
            previous = change.key
            if let line = change.line { lines.append(line.text) }
        }
        #expect(lines.count == 3, "parked once, drawn again once, parked again once: \(lines)")
        #expect(lines[0].contains("isn't drawing it") && lines[1].contains("drawing Rebrab's icon again"))
    }

    @Test("Layout names the cause under Standard hiding outside /Applications, in #193's words; otherwise the hotkey and Settings")
    func captionNamesTheCause() {
        let named = OutOfRoomWarning.parkedIconNotice(standardHiding: true, rebrabOutsideApplications: true)
        #expect(String(localized: named.message).contains("itself runs from outside /Applications") && !named.offersHotkeys)
        for (standard, outside) in [(true, false), (false, true), (false, false)] {
            let notice = OutOfRoomWarning.parkedIconNotice(standardHiding: standard, rebrabOutsideApplications: outside)
            let text = String(localized: notice.message)
            #expect(text.contains("isn’t drawing") && text.contains("Hotkeys") && text.contains("open"), "\(standard) \(outside)")
            #expect(notice.offersHotkeys)
        }
        // Its own banner, below the warnings about other items, and the reopen lands on it.
        #expect(LayoutBanner.mostSerious(isDeniedBySystem: false, hasItemsOutOfReach: false, isOutOfRoom: false, isIconNotDrawn: true, hasScreenRecording: true) == .iconNotDrawn)
        #expect(LayoutBanner.mostSerious(isDeniedBySystem: false, hasItemsOutOfReach: false, isOutOfRoom: true, isIconNotDrawn: true, hasScreenRecording: true) == .outOfRoom)
        #expect(!LayoutBanner.allowsTips(beside: .iconNotDrawn))
        #expect(AppDelegate.reopensOnLayout(registration: .parked, simpleMode: false))
        #expect(!AppDelegate.reopensOnLayout(registration: .parked, simpleMode: true), "Simple Mode's page carries the notice")
    }
}
