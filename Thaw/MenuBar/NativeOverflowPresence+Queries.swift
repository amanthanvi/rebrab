//
//  NativeOverflowPresence+Queries.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarControlCore
import MenuBarModel

/// What the presence says about the folded sets and the listings. Read-only, so these live apart from the state they read.
extension NativeOverflowPresence {
    /// The matches the Rebrab Bar lists on displayID: a current listing's, or a kept one's until it ages out.
    func matches(on displayID: CGDirectDisplayID?) -> [String: FoldedMatch] {
        guard let displayID else { return [:] }
        switch listings[displayID] {
        case let .current(matches, _)?: return matches
        case let .unavailable(stale, failures, _)? where failures < Self.staleLimit: return stale
        default: return [:]
        }
    }

    /// The folded set of displayID, by canonical identifier; empty when it has none, or isn't known.
    func folded(on displayID: CGDirectDisplayID?) -> Set<String> {
        Set(matches(on: displayID).keys)
    }

    /// Every folded identifier, on any display.
    var allFolded: Set<String> {
        Set(displayIDs.flatMap { folded(on: $0) })
    }

    /// The fresh, keyed matches of displayID: what Layout's warning may name and move. Never a kept set, never a
    /// process-only match.
    func keyedMatches(on displayID: CGDirectDisplayID?) -> [String: ItemKey] {
        guard let displayID, case let .current(matches, _)? = listings[displayID] else { return [:] }
        return matches.compactMapValues { if case let .key(key) = $0 { key } else { nil } }
    }

    /// How item was matched on any display's current or kept listing, if it was.
    func match(of item: MenuBarItem) -> FoldedMatch? {
        displayIDs.lazy.compactMap { self.matches(on: $0)[item.canonicalIdentifier] }.first
    }

    /// Whether macOS's overflow shows on displayID but its folded set can't be told: a listing failed, the read didn't
    /// cover the display, or none has run and none is running.
    func isListingUnknown(on displayID: CGDirectDisplayID?) -> Bool {
        guard let displayID, displayIDs.contains(displayID) else { return false }
        switch listings[displayID] {
        case .current?: return false
        case .unavailable?: return true
        case nil: return !isListing
        }
    }

    /// Whether the first listing of displayID, where macOS's overflow shows, is still running.
    func isListingPending(on displayID: CGDirectDisplayID?) -> Bool {
        guard let displayID, displayIDs.contains(displayID) else { return false }
        return listings[displayID] == nil && isListing
    }

    /// Whether macOS's overflow shows on displayID and its current listing named none or only some of what is folded
    /// there: an empty Hidden then directs to macOS's », and never says Hidden is empty.
    func hasUnnamedFolds(on displayID: CGDirectDisplayID?) -> Bool {
        guard let displayID, displayIDs.contains(displayID), case let .current(matches, unnamed)? = listings[displayID] else { return false }
        return unnamed > 0 || matches.isEmpty
    }

    /// Whether macOS's overflow is showing on displayID. False when there is no display.
    func isPresent(on displayID: CGDirectDisplayID?) -> Bool {
        displayID.map(displayIDs.contains) ?? false
    }
}
