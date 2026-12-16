//
//  ThawBarListing.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControlCore
import MenuBarModel

/// What the Rebrab Bar lists (MB-SB-011): Hidden's items, and after them, while the display's contents say so, the Visible
/// items a click on the bar reaches now. The view draws a divider between the two; `all` is the one run the keyboard walks.
nonisolated struct ThawBarListing {
    let hidden: [MenuBarItem]
    let visible: [MenuBarItem]

    static let empty = ThawBarListing(hidden: [], visible: [])

    var all: [MenuBarItem] {
        hidden + visible
    }

    /// The parts with only the tiles `isIncluded` keeps (those with a picture to draw), each part in its order.
    func filtering(_ isIncluded: (MenuBarItem) -> Bool) -> ThawBarListing {
        ThawBarListing(hidden: hidden.filter(isIncluded), visible: visible.filter(isIncluded))
    }
}

/// The Visible part of a Rebrab Bar's listing: the Visible items a click on the bar reaches now (`opensAtItsFrame`'s case: in
/// Visible, not concealed, drawn, and not folded behind macOS's »). Pure, with every set and geometry passed in, so each
/// exclusion is tested without a menu bar.
nonisolated enum ThawBarVisiblePart {
    /// The facts the part is decided by.
    struct Inputs {
        /// `effectivelyConcealedIdentifiers`: a section, notch ejection, reveal room or a hidden app conceals the item.
        var concealed: Set<String>
        /// The folded set a press checks, `ConcealedPress.folded ?? presence.allFolded` (`isFoldedTile`), not one display's: an
        /// item folded on another display would be a tile whose click is refused.
        var folded: Set<String>
        /// Visible items macOS has been seen not drawing for several passes in a row (`itemsNotShownOnBarTags`).
        var notShown: Set<MenuBarItemTag>
        /// The native overflow controls' frames on the bar's display; an item lying on one is behind the ».
        var overflowBounds: [CGRect]
        /// The displays' bounds in the items' coordinates; an item off every bar isn't drawn.
        var screens: [CGRect]
        /// Autosave names of groups that are still folders.
        var folderNames: Set<String> = []
    }

    /// The Visible items to list, in the order they are given (the order the bar draws them):
    /// 1. one a person can act on, a current folder, or a known spacer drawn without any action;
    /// 2. not concealed;
    /// 3. not in the folded set a press checks, matched canonically, so an item whose title ticks is still found;
    /// 4. not undrawn: not in the not-shown set, not left off the bar (x = -1, a phantom frame, off every bar), and not lying
    ///    on a native overflow control.
    /// Geometry is all this can use: a read of MenuBarAgent's bar is asynchronous, and a listing is read as the view draws.
    static func items(from visible: [MenuBarItem], inputs: Inputs) -> [MenuBarItem] {
        visible.filter { item in
            let folder = item.tag.isThawOwnedNamespace && item.tag.instanceIndex == 0 && inputs.folderNames.contains(item.tag.title)
            return (item.isUserActionable || folder || MenuBarSpacerIdentity.matches(item.tag))
                && !ItemConcealment.isConcealed(item.uniqueIdentifier, in: inputs.concealed)
                && !ItemConcealment.isConcealed(item.uniqueIdentifier, in: inputs.folded)
                && !inputs.notShown.contains(item.tag)
                && !NotShownOnBar.isLeftOffTheBar(item, among: visible, screens: inputs.screens)
                && !AXCropRules.isContaminatedByNativeOverflow(item.bounds, overflowBounds: inputs.overflowBounds)
        }
    }

    /// Whether the Visible part is withheld because an overflow answer can't be trusted yet, so a Visible item might be one macOS
    /// folded. One rule for every display a press can land on: the Bar's display, the display the item frames come from (the
    /// cache's, where a press clicks), and every connected display. In the app a missing or `.unknown` answer withholds
    /// (`.unknown` is the first answer after launch, a display change, an agent restart, and while hiding stands down), as does
    /// any display where the overflow shows whose fold listing is pending, failed or names only some of what is folded.
    /// Only the settings process, which never refreshes the presence, lists without answers: it is told so by its role,
    /// never by the answers being empty.
    @MainActor
    static func isWithheld(
        presence: NativeOverflowPresence?,
        on barDisplay: CGDirectDisplayID?,
        cache cacheDisplay: CGDirectDisplayID? = nil,
        isSettingsProcess: Bool
    ) -> Bool {
        guard let presence else { return true }
        let named = [barDisplay, cacheDisplay].compactMap { $0 }
        if named.contains(where: { isWithheld(answer: presence.answers[$0], missingIsUnknown: !isSettingsProcess) }) { return true }
        if presence.answers.values.contains(.unknown) { return true }
        return presence.displayIDs.contains { display in
            isWithheld(
                pending: presence.isListingPending(on: display),
                unknown: presence.isListingUnknown(on: display),
                unnamed: presence.hasUnnamedFolds(on: display)
            )
        }
    }

    /// One display's engine answer: `.unknown` ("nothing could tell") withholds, and so does no answer at all unless the process
    /// is the settings process. "No overflow" is an answer.
    nonisolated static func isWithheld(answer: NativeOverflow.State?, missingIsUnknown: Bool) -> Bool {
        answer.map { $0 == .unknown } ?? missingIsUnknown
    }

    /// The rule on its own: any one of the three listing answers withholds the part.
    nonisolated static func isWithheld(pending: Bool, unknown: Bool, unnamed: Bool) -> Bool {
        pending || unknown || unnamed
    }
}
