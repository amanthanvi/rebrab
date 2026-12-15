//
//  IslandStateTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import NotchCore
import Testing

@Suite("Island visibility and state")
struct IslandStateTests {
    @Test("Visibility: a full-screen Space hides, an auto-hiding bar gates, else the bar decides")
    func visibilityTruthTable() {
        for isBarVisible in [false, true] {
            for isAutoHideOn in [false, true] {
                for isFullscreenSpace in [false, true] {
                    let expected: IslandVisibility = if isFullscreenSpace {
                        .hidden
                    } else if isAutoHideOn {
                        .pointerGated
                    } else if isBarVisible {
                        .shown
                    } else {
                        .hidden
                    }
                    let decided = IslandVisibility.decide(
                        isBarVisible: isBarVisible,
                        isAutoHideOn: isAutoHideOn,
                        isFullscreenSpace: isFullscreenSpace
                    )
                    #expect(
                        decided == expected,
                        "bar \(isBarVisible), auto-hide \(isAutoHideOn), full screen \(isFullscreenSpace)"
                    )
                }
            }
        }
    }

    @Test("Visibility, spelled out for the cases that matter")
    func visibilityNamedCases() {
        #expect(IslandVisibility.decide(isBarVisible: true, isAutoHideOn: false, isFullscreenSpace: false) == .shown)
        #expect(IslandVisibility.decide(isBarVisible: false, isAutoHideOn: false, isFullscreenSpace: false) == .hidden)
        #expect(IslandVisibility.decide(isBarVisible: false, isAutoHideOn: true, isFullscreenSpace: false) == .pointerGated)
        #expect(IslandVisibility.decide(isBarVisible: true, isAutoHideOn: true, isFullscreenSpace: true) == .hidden)
        // An auto-hiding bar that happens to be showing still gates the Island, so it hides
        // again with the bar.
        #expect(IslandVisibility.decide(isBarVisible: true, isAutoHideOn: true, isFullscreenSpace: false) == .pointerGated)
    }

    @Test(
        "Visibility, every reading",
        arguments: [
            (bar: false, autoHide: false, fullScreen: false, expected: IslandVisibility.hidden),
            (bar: false, autoHide: false, fullScreen: true, expected: .hidden),
            (bar: false, autoHide: true, fullScreen: false, expected: .pointerGated),
            (bar: false, autoHide: true, fullScreen: true, expected: .hidden),
            (bar: true, autoHide: false, fullScreen: false, expected: .shown),
            (bar: true, autoHide: false, fullScreen: true, expected: .hidden),
            (bar: true, autoHide: true, fullScreen: false, expected: .pointerGated),
            (bar: true, autoHide: true, fullScreen: true, expected: .hidden),
        ]
    )
    func visibilityMatrix(row: (bar: Bool, autoHide: Bool, fullScreen: Bool, expected: IslandVisibility)) {
        #expect(IslandVisibility.decide(isBarVisible: row.bar, isAutoHideOn: row.autoHide, isFullscreenSpace: row.fullScreen) == row.expected)
    }

    @Test("A hidden bar hides the Island whatever else is true")
    func hiddenAlwaysHidden() {
        for facts in Self.allFacts(visibility: .hidden) {
            #expect(facts.state == .hidden)
        }
    }

    @Test("Pointer-gated: hidden while the pointer is out and the tray is shut")
    func pointerGatedWithoutPointer() {
        let outside = IslandFacts(visibility: .pointerGated, hasCompactActivity: true, hasBanner: true)
        #expect(outside.state == .hidden)
        #expect(IslandFacts(visibility: .pointerGated).state == .hidden)
    }

    @Test("Pointer-gated: draws normally while the pointer is in")
    func pointerGatedWithPointer() {
        #expect(IslandFacts(visibility: .pointerGated, pointerInside: true).state == .collapsed)
        #expect(IslandFacts(visibility: .pointerGated, pointerInside: true, hasCompactActivity: true).state == .compact)
        #expect(IslandFacts(visibility: .pointerGated, pointerInside: true, hasBanner: true).state == .banner)
    }

    @Test("Pointer-gated: an open tray stays expanded after the pointer leaves")
    func pointerGatedWithTray() {
        #expect(IslandFacts(visibility: .pointerGated, isTrayOpen: true).state == .expanded)
        #expect(IslandFacts(visibility: .pointerGated, isTrayOpen: true, pointerInside: true).state == .expanded)
    }

    @Test(
        "Expanded beats banner beats compact beats collapsed",
        arguments: [IslandVisibility.shown, .pointerGated]
    )
    func statePrecedence(visibility: IslandVisibility) {
        for facts in Self.allFacts(visibility: visibility) where facts.pointerInside {
            let expected: IslandState = if facts.isTrayOpen {
                .expanded
            } else if facts.hasBanner {
                .banner
            } else if facts.hasCompactActivity {
                .compact
            } else {
                .collapsed
            }
            #expect(facts.state == expected, "\(facts)")
        }
    }

    @Test("Shown ignores the pointer")
    func shownIgnoresPointer() {
        for facts in Self.allFacts(visibility: .shown) {
            var moved = facts
            moved.pointerInside.toggle()
            #expect(moved.state == facts.state)
            #expect(facts.state != .hidden)
        }
    }

    @Test("Only hidden and collapsed leave the panel off screen")
    func drawsPanel() {
        #expect(!IslandState.hidden.drawsPanel)
        #expect(!IslandState.collapsed.drawsPanel)
        #expect(IslandState.compact.drawsPanel)
        #expect(IslandState.banner.drawsPanel)
        #expect(IslandState.expanded.drawsPanel)
        #expect(IslandState.preview.drawsPanel)
        #expect(IslandState.allCases.count == 6)
    }

    @Test("A preview shows with the bar shown and a live activity, and never over an auto-hidden bar or the open tray")
    func previewAdmission() {
        let previewing = IslandFacts(visibility: .shown, pointerInside: true, hasCompactActivity: true, hasBanner: true, isPreviewing: true)
        #expect(previewing.state == .preview, "it takes the place of a banner while the pointer rests")
        var facts = previewing
        facts.visibility = .pointerGated
        #expect(facts.state != .preview, "an auto-hidden bar")
        facts.visibility = .hidden
        #expect(facts.state == .hidden, "full screen")
        facts = previewing
        facts.isTrayOpen = true
        #expect(facts.state == .expanded)
        facts = previewing
        facts.hasCompactActivity = false
        #expect(facts.state == .banner, "nothing live to preview")
    }

    private static func allFacts(visibility: IslandVisibility) -> [IslandFacts] {
        var all: [IslandFacts] = []
        for bits in 0 ..< 16 {
            all.append(IslandFacts(
                visibility: visibility,
                isTrayOpen: bits & 1 != 0,
                pointerInside: bits & 2 != 0,
                hasCompactActivity: bits & 4 != 0,
                hasBanner: bits & 8 != 0
            ))
        }
        return all
    }
}
