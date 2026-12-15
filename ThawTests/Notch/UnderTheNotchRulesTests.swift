//
//  UnderTheNotchRulesTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControlCore
import MenuBarModel
import NotchCoreUI
import Testing
@testable import Thaw

/// The "Under the notch" page's rules (NS-SURF-019), as pure
/// functions of injected inputs: each of the eight ordered states with the one before it failing, the evidence state 4
/// needs, the rows and their order, screening, the pictures, the move's offer and its check at the click, and the gate.
@MainActor
@Suite("Under the notch: rules")
struct UnderTheNotchRulesTests {
    static let main: CGDirectDisplayID = 1

    static func item(_ bundle: String, _ title: String) -> MenuBarItem {
        RevealGateTests.item("com.example.\(bundle)", title)
    }

    private let alpha = Self.item("alpha", "Alpha")
    private let beta = Self.item("beta", "Beta")
    private let gamma = Self.item("gamma", "Gamma")

    /// Inputs where every check before state 6 fails and alpha and beta are folded by key, beta first in the bar.
    private func folded(_ change: (inout UnderTheNotchRules.Inputs) -> Void = { _ in }) -> UnderTheNotchRules.Inputs {
        var inputs = UnderTheNotchRules.Inputs(
            hidingUnavailableReason: nil,
            displayID: Self.main,
            mainDisplayID: Self.main,
            isBarDrawn: true,
            answer: .active(controls: []),
            hasCurrentRead: true,
            hasFailedRead: false,
            isReadPending: false,
            isListingCurrent: true,
            matches: [
                alpha.canonicalIdentifier: .key(ItemKey("status:alpha")),
                beta.canonicalIdentifier: .processOnly,
            ],
            unnamed: 0,
            visibleOrder: [beta, gamma, alpha],
            isScreened: { _ in false }
        )
        change(&inputs)
        return inputs
    }

    private func state(_ inputs: UnderTheNotchRules.Inputs) -> Int {
        UnderTheNotchRules.content(inputs).state
    }

    private func rows(_ inputs: UnderTheNotchRules.Inputs) -> (ids: [String], keyed: [Bool], more: Int)? {
        guard case let .rows(rows, more) = UnderTheNotchRules.content(inputs) else { return nil }
        return (rows.map(\.id), rows.map(\.isKeyed), more)
    }

    // MARK: The states, in order (§1)

    @Test("1: a stand-down with folded items shows the reason, not rows")
    func hidingUnavailableComesFirst() {
        let inputs = folded { $0.hidingUnavailableReason = "Bartender is running"; $0.displayID = nil; $0.isBarDrawn = false }
        guard case let .hidingUnavailable(reason) = UnderTheNotchRules.content(inputs) else {
            Issue.record("not state 1")
            return
        }
        #expect(reason == "Bartender is running")
    }

    @Test("2: a nil display, or one that isn't the main display, shows state 2 before the bar's state")
    func notTheMainDisplay() {
        #expect(state(folded { $0.displayID = nil; $0.isBarDrawn = false }) == 2)
        #expect(state(folded { $0.displayID = 2; $0.isBarDrawn = false }) == 2)
    }

    @Test("3: the bar not drawn shows state 3, before any evidence; a bar that can't be told reads as drawn")
    func barHidden() {
        #expect(state(folded { $0.isBarDrawn = false; $0.answer = .inactive; $0.matches = [:] }) == 3)
        #expect(state(folded { $0.isBarDrawn = nil }) == 6)
    }

    @Test("4: inactive, the page's own read current, no failure and nothing to show is Everything fits")
    func everythingFits() {
        let fits = folded { $0.answer = .inactive; $0.matches = [:] }
        #expect(state(fits) == 4)
        // A fold the page can't name is still a fold: state 7, not "everything fits".
        #expect(state(folded { $0.answer = .inactive; $0.matches = [:]; $0.unnamed = 1 }) == 7)
        // Before state 5: a pending flag from a listing in flight doesn't hide current evidence.
        #expect(state(folded { $0.answer = .inactive; $0.matches = [:]; $0.isReadPending = true }) == 4)
    }

    @Test("4 needs current evidence: a cached inactive answer with the fresh read folding one item shows the rows")
    func inactiveWithAFoldShowsRows() {
        let inputs = folded { $0.answer = .inactive; $0.matches = [self.alpha.canonicalIdentifier: .key(ItemKey("status:alpha"))] }
        #expect(rows(inputs)?.ids == [alpha.canonicalIdentifier])
    }

    @Test("4 needs current evidence: a cached inactive answer with a failed read shows state 8")
    func inactiveWithAFailedReadIsCantRead() {
        let inputs = folded { $0.answer = .inactive; $0.matches = [:]; $0.hasFailedRead = true; $0.isListingCurrent = false }
        #expect(state(inputs) == 8)
    }

    @Test("4 needs current evidence: inactive without the page's own read is still loading")
    func inactiveWithoutTheReadIsLoading() {
        let inputs = folded { $0.answer = .inactive; $0.matches = [:]; $0.hasCurrentRead = false; $0.isReadPending = true }
        #expect(state(inputs) == 5)
    }

    @Test("8 before loading: a page that can't make its own read (no position store) never loads forever")
    func noReadIsCantRead() {
        #expect(state(folded { $0.isReadUnavailable = true; $0.isReadPending = true; $0.answer = nil }) == 8)
        #expect(state(folded { $0.isReadUnavailable = true; $0.isBarDrawn = false }) == 3, "after the bar's state")
        #expect(UnderTheNotchRules.PageRead.asked(4).askedAt == 4)
        #expect(UnderTheNotchRules.PageRead.unavailable.askedAt == nil)
        #expect(UnderTheNotchRules.PageRead.notAsked.askedAt == nil)
    }

    @Test("5: a pending read, or an unknown or missing answer, shows loading before the rows")
    func loading() {
        #expect(state(folded { $0.isReadPending = true }) == 5)
        #expect(state(folded { $0.answer = .unknown }) == 5)
        #expect(state(folded { $0.answer = nil }) == 5)
    }

    @Test("Unknown then inactive shows state 4, and unknown then active the rows, from the same inputs recomputed")
    func unknownSettles() {
        var inputs = folded { $0.answer = .unknown; $0.matches = [:] }
        #expect(state(inputs) == 5)
        inputs.answer = .inactive
        #expect(state(inputs) == 4, "no reopen: the next recompute")
        var active = folded { $0.answer = .unknown }
        #expect(state(active) == 5)
        active.answer = .active(controls: [])
        #expect(state(active) == 6)
    }

    @Test("6: rows in the bar's order, keyed and process-only, then the unnamed count")
    func rowsInTheBarsOrder() {
        let shown = rows(folded { $0.unnamed = 2 })
        #expect(shown?.ids == [beta.canonicalIdentifier, alpha.canonicalIdentifier], "layoutListing()'s order")
        #expect(shown?.keyed == [false, true])
        #expect(shown?.more == 2)
    }

    @Test("Screening: a screened row is dropped and counted in N more; all screened is state 7")
    func screening() {
        let screenedBeta = rows(folded { $0.isScreened = { $0.canonicalIdentifier == self.beta.canonicalIdentifier } })
        #expect(screenedBeta?.ids == [alpha.canonicalIdentifier])
        #expect(screenedBeta?.more == 1)
        #expect(state(folded { $0.isScreened = { _ in true } }) == 7)
        // Screened folds are never evidence that everything fits.
        #expect(state(folded { $0.answer = .inactive; $0.isScreened = { _ in true } }) == 7)
    }

    @Test("7: a current listing with nothing to show; 8: a listing that isn't current")
    func unnamedAndCantRead() {
        #expect(state(folded { $0.matches = [:]; $0.unnamed = 3 }) == 7)
        #expect(state(folded { $0.matches = [:]; $0.isListingCurrent = false }) == 8)
    }

    @Test("Stale matches show as rows until they age out, then state 8")
    func staleRows() {
        // A kept set (matches(on:) under the stale limit) with the listing not current still shows.
        #expect(rows(folded { $0.isListingCurrent = false }) != nil)
        // Aged out: matches(on:) is empty.
        #expect(state(folded { $0.isListingCurrent = false; $0.matches = [:] }) == 8)
    }

    @Test("The log line carries the state and counts only")
    func logLine() {
        let line = UnderTheNotchRules.content(folded { $0.unnamed = 1 }).logLine
        #expect(line == "state 6: 2 row(s), 1 keyed, 1 more")
        for item in [alpha, beta] {
            #expect(!line.contains(item.title ?? "-"))
            #expect(!line.contains(item.canonicalIdentifier))
        }
        #expect(UnderTheNotchRules.Content.loading.logLine == "state 5")
    }

    // MARK: Pictures (§2)

    @Test("A picture only with the grant and only of a stable item")
    func pictures() {
        let cached = "picture"
        #expect(UnderTheNotchRules.picture(granted: false, cached: cached, volatility: .stable) == nil, "no grant")
        #expect(UnderTheNotchRules.picture(granted: true, cached: cached, volatility: .stable) == cached)
        for volatility: MenuBarItemVolatilityIndex.Volatility in [.occasional, .live, .unknown] {
            #expect(UnderTheNotchRules.picture(granted: true, cached: cached, volatility: volatility) == nil, "\(volatility)")
        }
        #expect(UnderTheNotchRules.picture(granted: true, cached: String?.none, volatility: .stable) == nil, "none cached")
    }

    // MARK: Move to Hidden (§3)

    private let offered = UnderTheNotchRules.MoveFacts(isCurrentKeyedMatch: true, isGrouped: false, canAssign: true, isBarDrawn: true, concealsAlone: true)

    @Test("Move is offered only when every condition holds")
    func offersMove() {
        #expect(UnderTheNotchRules.offersMove(offered))
        let failing: [WritableKeyPath<UnderTheNotchRules.MoveFacts, Bool>: Bool] = [
            \.isCurrentKeyedMatch: false, \.isGrouped: true, \.canAssign: false, \.isBarDrawn: false, \.concealsAlone: false,
        ]
        for (path, value) in failing {
            var facts = offered
            facts[keyPath: path] = value
            #expect(!UnderTheNotchRules.offersMove(facts), "\(path)")
        }
    }

    @Test("At the click: the offer again, still folded, not screened, and nothing taken from a locked section")
    func mayMove() {
        #expect(UnderTheNotchRules.mayMove(offered, stillFolded: true, isScreened: false, lockedSources: []))
        #expect(!UnderTheNotchRules.mayMove(offered, stillFolded: false, isScreened: false, lockedSources: []))
        #expect(!UnderTheNotchRules.mayMove(offered, stillFolded: true, isScreened: true, lockedSources: []))
        #expect(!UnderTheNotchRules.mayMove(offered, stillFolded: true, isScreened: false, lockedSources: [.hidden]))
        var grouped = offered
        grouped.isGrouped = true
        #expect(!UnderTheNotchRules.mayMove(grouped, stillFolded: true, isScreened: false, lockedSources: []))
    }

    // MARK: The gate and where it's offered (§6)

    @Test("pageOffered is false only when both are false")
    func pageOffered() {
        #expect(UnderTheNotchRules.pageOffered(debug: true, landed: false))
        #expect(UnderTheNotchRules.pageOffered(debug: false, landed: true))
        #expect(UnderTheNotchRules.pageOffered(debug: true, landed: true))
        #expect(!UnderTheNotchRules.pageOffered(debug: false, landed: false))
        #expect(!UnderTheNotchRules.pageHasLanded, "not landed yet: Release offers neither the page nor its switch")
    }

    @Test("Only the main display's notch offers the page: never the Capsule, never another display")
    func availability() {
        #expect(UnderTheNotchRules.isAvailable(surface: .notch, displayID: Self.main, mainDisplayID: Self.main))
        #expect(!UnderTheNotchRules.isAvailable(surface: .capsule, displayID: Self.main, mainDisplayID: Self.main))
        #expect(!UnderTheNotchRules.isAvailable(surface: .notch, displayID: 2, mainDisplayID: Self.main))
        #expect(!UnderTheNotchRules.isAvailable(surface: .notch, displayID: nil, mainDisplayID: Self.main))
    }

    @Test("The count below the rows: one item, or more than one")
    func moreTextIsPlural() {
        #expect(UnderTheNotchPageView.moreText(1).hasPrefix("1 more item macOS folded that "))
        #expect(UnderTheNotchPageView.moreText(2).hasPrefix("2 more items macOS folded that "))
        #expect(UnderTheNotchPageView.moreText(1).hasSuffix(" can’t name or show here."))
        #expect(UnderTheNotchPageView.moreText(1).contains(Constants.displayName))
    }

    @Test("VoiceOver's row label names the item, its app and that macOS folded it")
    func accessibilityLabel() {
        #expect(UnderTheNotchPageView.accessibilityLabel(name: "Alpha", app: "Alpha App") == "Alpha, Alpha App, folded by macOS")
        #expect(UnderTheNotchPageView.accessibilityLabel(name: "Alpha", app: nil) == "Alpha, folded by macOS")
        #expect(UnderTheNotchPageView.accessibilityLabel(name: "Alpha", app: "") == "Alpha, folded by macOS")
    }
}
