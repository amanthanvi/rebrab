//
//  UnderTheNotchRules.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarControlCore
import MenuBarModel
import NotchCoreUI

/// The rules of the notch's "Under the notch" page (NS-SURF-019):
/// pure functions of injected inputs, so each is tested without the app. The page lists the Visible items macOS has
/// folded behind its » for lack of room beside the notch. It asks for no permission, takes no picture and presses
/// nothing.
enum UnderTheNotchRules {
    /// The page's ID. No module has it.
    static let pageID: ModuleID = "underTheNotch"

    #if DEBUG
        nonisolated static let isDebugBuild = true
    #else
        nonisolated static let isDebugBuild = false
    #endif

    /// Whether the page has landed. Until it has, Release builds offer neither the page nor its switch.
    nonisolated static let pageHasLanded = false

    /// Whether this build offers the page and its switch: Debug always, Release once it has landed.
    nonisolated static func pageOffered(debug: Bool, landed: Bool) -> Bool {
        debug || landed
    }

    /// Whether an Island offers the page: only the main display's notch, whose bar the bar read covers. Never the
    /// Floating Capsule's pill, never another display.
    static func isAvailable(surface: NotchSurfaceKind, displayID: CGDirectDisplayID?, mainDisplayID: CGDirectDisplayID) -> Bool {
        surface == .notch && displayID == mainDisplayID
    }

    // MARK: The states (plan §1)

    /// The page's own read as it opens: not asked yet, asked at a presence revision, or impossible here (no app, or no
    /// position store to list through).
    enum PageRead: Equatable {
        case notAsked
        case asked(Int)
        case unavailable

        /// The revision the page's evidence must start at, once it has asked.
        var askedAt: Int? {
            if case let .asked(revision) = self { revision } else { nil }
        }
    }

    /// What the page knows, read from the app as it draws.
    struct Inputs {
        /// Why hiding is unavailable (a stand-down, Per-app without its grant, hiding unsupported), or nil.
        var hidingUnavailableReason: String?
        /// The display of the Island drawing the page (`\.notchDisplayID`).
        var displayID: CGDirectDisplayID?
        var mainDisplayID: CGDirectDisplayID
        /// Whether the system menu bar is drawn on the main display; nil when it can't be told, read as drawn.
        var isBarDrawn: Bool?
        /// The engine's three-valued answer for the main display (NativeOverflowPresence.answer(on:)).
        var answer: NativeOverflow.State?
        /// Whether a listing that started after the page asked has read and covered the main display.
        var hasCurrentRead: Bool
        /// Whether a listing that started after the page asked couldn't read.
        var hasFailedRead: Bool
        /// Whether the page's own read is still to come.
        var isReadPending: Bool
        /// Whether the page can't make its own read at all (PageRead.unavailable): state 8, never loading.
        var isReadUnavailable = false
        /// Whether the main display's listing is current.
        var isListingCurrent: Bool
        /// The main display's matches, a kept set's included until it ages out.
        var matches: [String: FoldedMatch]
        /// How many folded entries the main display's last current listing couldn't name, kept while it's unavailable.
        var unnamed: Int
        /// Visible's items in the bar's order (`layoutListing()[.visible]`).
        var visibleOrder: [MenuBarItem]
        /// Whether a reveal lock screens the item now (RevealGate.isScreened).
        var isScreened: (MenuBarItem) -> Bool
    }

    /// One folded item the page lists.
    struct Row: Identifiable {
        let item: MenuBarItem
        /// Matched by key, not by process alone.
        let isKeyed: Bool
        var id: String { item.canonicalIdentifier }
    }

    /// What the page shows: the first of the plan's ordered checks that holds.
    enum Content {
        /// 1: the reason hiding is unavailable.
        case hidingUnavailable(String)
        /// 2: the display isn't the main one, or isn't known.
        case notMainDisplay
        /// 3: the bar is auto-hidden or slid away.
        case barHidden
        /// 4: macOS has folded nothing, on current evidence.
        case everythingFits
        /// 5: the page's read, or the answer, is still to come.
        case loading
        /// 6: the folded items, then how many more Rebrab can't name or show here.
        case rows([Row], more: Int)
        /// 7: a current listing with nothing the page may show.
        case foldedButUnnamed
        /// 8: the listing is unavailable or unknown, or the page can't read at all.
        case cantRead

        /// The page's log line: the state and counts only, never an item.
        var logLine: String {
            if case let .rows(rows, more) = self {
                return "state 6: \(rows.count) row(s), \(rows.filter(\.isKeyed).count) keyed, \(more) more"
            }
            return "state \(state)"
        }

        /// Its number in the plan's table, for the page's log and tests.
        var state: Int {
            switch self {
            case .hidingUnavailable: 1
            case .notMainDisplay: 2
            case .barHidden: 3
            case .everythingFits: 4
            case .loading: 5
            case .rows: 6
            case .foldedButUnnamed: 7
            case .cantRead: 8
            }
        }
    }

    /// The plan's eight ordered checks. Nothing is dimmed: each state is drawn as it is.
    static func content(_ inputs: Inputs) -> Content {
        if let reason = inputs.hidingUnavailableReason { return .hidingUnavailable(reason) }
        guard let displayID = inputs.displayID, displayID == inputs.mainDisplayID else { return .notMainDisplay }
        if inputs.isBarDrawn == false { return .barHidden }
        if inputs.isReadUnavailable { return .cantRead }
        let folded = inputs.visibleOrder.filter { inputs.matches[$0.canonicalIdentifier] != nil }
        let shown = folded.filter { !inputs.isScreened($0) }
        // Nothing folded at all: a screened or unnamed fold is still a fold, counted in "N more", never "everything fits".
        if inputs.answer == .inactive, inputs.hasCurrentRead, !inputs.hasFailedRead, folded.isEmpty, inputs.unnamed == 0 {
            return .everythingFits
        }
        if inputs.isReadPending || inputs.answer == nil || inputs.answer == .unknown { return .loading }
        if !shown.isEmpty {
            let rows = shown.map { Row(item: $0, isKeyed: inputs.matches[$0.canonicalIdentifier].map(isKey) ?? false) }
            return .rows(rows, more: inputs.unnamed + (folded.count - shown.count))
        }
        if inputs.isListingCurrent { return .foldedButUnnamed }
        return .cantRead
    }

    private static func isKey(_ match: FoldedMatch) -> Bool {
        if case .key = match { true } else { false }
    }

    // MARK: Pictures (plan §2)

    /// The in-memory picture a row may show: only with Screen Recording already granted, and only of an item whose
    /// look is classified stable. Otherwise nil, and the row shows the app's icon, the item's symbol or a placeholder.
    static func picture<Capture>(
        granted: Bool,
        cached: Capture?,
        volatility: MenuBarItemVolatilityIndex.Volatility
    ) -> Capture? {
        guard granted, volatility == .stable else { return nil }
        return cached
    }

    // MARK: Move to Hidden (plan §3)

    /// What decides whether a row offers Move to Hidden.
    struct MoveFacts {
        /// A current keyed match for the main display (NativeOverflowPresence.keyedMatches(on:)).
        var isCurrentKeyedMatch: Bool
        /// The item is in a group (MenuBarSearchItemActions.crossSectionGroupMembers isn't nil).
        var isGrouped: Bool
        /// `canAssign(item, to: .hidden, experimentalSystemItemHiding: false)`.
        var canAssign: Bool
        /// The bar is drawn: state 3 doesn't hold.
        var isBarDrawn: Bool
        /// `HidingPlan.concealsAlone`: the move would conceal this item and no other live item.
        var concealsAlone: Bool
    }

    /// Whether a row offers Move to Hidden: only when the move would hide this item alone.
    static func offersMove(_ facts: MoveFacts) -> Bool {
        facts.isCurrentKeyedMatch && !facts.isGrouped && facts.canAssign && facts.isBarDrawn && facts.concealsAlone
    }

    /// Whether the move may run at the click, in the same main-actor turn as it: every offer condition again, still
    /// folded under the same key on the fresh read, not screened, and nothing taken out of a locked section, so no
    /// dialog can be raised.
    static func mayMove(_ facts: MoveFacts, stillFolded: Bool, isScreened: Bool, lockedSources: [MenuBarSectionName]) -> Bool {
        offersMove(facts) && stillFolded && !isScreened && lockedSources.isEmpty
    }
}
