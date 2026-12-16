//
//  ThawBarKeyboardFocus+View.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarModel
import SwiftUI

/// Layout + renderable-ID tuple driving `ThawBarKeyboardFocus.update(itemIDs:arrangement:)`.
struct ThawBarKeyboardLayoutKey: Equatable {
    let itemIDs: [String]
    let layout: ThawBarLayout
    let columns: Int
    /// Where a two-part bar's second part starts in the flat list, or 0 (MB-SB-011).
    let breakAt: Int
    /// The number of this show of the Bar. A close ends the keyboard session and clears its items (`ThawBarKeyboardFocus.end`),
    /// and the hosting graph is reused, so a shortcut reopen on an unchanged listing would change no other field, call no
    /// `update`, and leave the session with nothing to highlight and arrows that do nothing.
    let presentation: Int
    var spacerIDs: Set<String> = []

    var arrangement: ThawBarKeyboardFocus.Arrangement {
        switch layout {
        case .horizontal: .row
        case .vertical: .column
        case .grid: .grid(columns: columns, breakAt: breakAt)
        }
    }
}

extension ThawBarKeyboardLayoutKey {
    init(renderable: ThawBarListing, layout: ThawBarLayout, columns: Int, presentation: Int) {
        self.init(
            itemIDs: renderable.all.map(\.uniqueIdentifier),
            layout: layout,
            columns: columns,
            breakAt: ThawBarListingMetrics.breakIndex(hidden: renderable.hidden.count, visible: renderable.visible.count),
            presentation: presentation,
            spacerIDs: Set(renderable.all.lazy.filter { MenuBarSpacerIdentity.matches($0.tag) }.map(\.uniqueIdentifier))
        )
    }
}

/// A folded item can return to Visible in the same position in the flat list, moving the divider
/// and changing its grid row. Scrolling and keyboard navigation must see the same layout changes.
struct ThawBarKeyboardScrollKey: Equatable {
    let focusedID: String?
    let layoutKey: ThawBarKeyboardLayoutKey

    var targetID: String? {
        guard let focusedID, layoutKey.itemIDs.contains(focusedID) else { return nil }
        return focusedID
    }
}

extension View {
    /// Connects a stable bar owner to `ThawBarKeyboardFocus` so list/layout updates reconcile
    /// by item ID and Return/Space activations are consumed once against the current renderable list.
    func thawBarKeyboardBridge(
        keyboardFocus: ThawBarKeyboardFocus,
        renderable: ThawBarListing,
        layout: ThawBarLayout,
        gridColumns: Int,
        presentation: Int,
        onActivate: @escaping @MainActor (MenuBarItem) -> Void
    ) -> some View {
        let layoutKey = ThawBarKeyboardLayoutKey(
            renderable: renderable,
            layout: layout,
            columns: gridColumns,
            presentation: presentation
        )
        return self
            .onChange(of: layoutKey, initial: true) { _, key in
                keyboardFocus.update(itemIDs: key.itemIDs, arrangement: key.arrangement, spacerIDs: key.spacerIDs)
            }
            .onChange(of: keyboardFocus.pendingActivation) { _, activation in
                guard let target = ThawBarKeyboardFocus.consumeAndResolve(
                    activation,
                    in: renderable.all,
                    focus: keyboardFocus
                ) else {
                    return
                }
                onActivate(target)
            }
    }

    /// Scrolls the focused tile into view on focus changes, reorders, and layout changes.
    func thawBarScrollToFocus(
        proxy: ScrollViewProxy,
        key: ThawBarKeyboardScrollKey
    ) -> some View {
        onChange(of: key) { _, newKey in
            if let targetID = newKey.targetID {
                proxy.scrollTo(targetID)
            }
        }
    }
}

extension ThawBarItemView {
    /// A tile's click, once the panel has closed (waitForClose). foldedOrigin says the tile was drawn as one of macOS's
    /// folded items, so a stale tile can never take the ordinary click path after the panel closes.
    @MainActor
    static func performClick(
        item: MenuBarItem,
        button: CGMouseButton,
        displayID: CGDirectDisplayID,
        foldedOrigin: Bool,
        itemManager: MenuBarItemManager,
        admission: RevealGate.PresentationClickAdmission? = nil,
        isConcealed: Bool = true,
        priorSiblings: MenuBarItemManager.SiblingIdentityContext? = nil,
        waitForClose: () async -> Void
    ) async -> MenuBarItemActivationOutcome {
        let preWaitSiblings = itemManager.siblingIdentityContext(for: item, merging: priorSiblings)
        await waitForClose()
        var authorization: PressAuthorization?
        var mintedItemGrantID: UInt64?
        if let admission {
            switch admission {
            case let .authorized(auth, grantID):
                guard auth.isStillAuthorized else {
                    if let grantID {
                        itemManager.appState?.menuBarManager.revealGate.endItemGrant(
                            SectionLayoutRecord.key(item.uniqueIdentifier),
                            id: grantID
                        )
                    }
                    return .activationFailed
                }
                authorization = auth
                mintedItemGrantID = grantID
            case let .needsPrompt(preGen, preZen):
                if let gate = itemManager.appState?.menuBarManager.revealGate,
                   gate.securityGeneration != preGen || gate.zenStarts != preZen || gate.isTerminating
                {
                    return .activationFailed
                }
            }
        }
        return await itemManager.clickConcealedItem(
            item: item,
            with: button,
            on: displayID,
            foldedOrigin: foldedOrigin,
            authorization: authorization,
            mintedItemGrantID: mintedItemGrantID,
            priorSiblings: preWaitSiblings,
            trigger: .interactive
        )
    }

    /// Shared click trigger used by pointer clicks, accessibility actions, and stable-owner
    /// keyboard activation. Captures presentation-click authorization BEFORE hiding the bar
    /// so closing the panel preserves the per-item grant while a real relock stops the open.
    @MainActor
    static func triggerClick(
        item: MenuBarItem,
        section: MenuBarSection.Name,
        displayID: CGDirectDisplayID,
        foldedOrigin: Bool,
        button: CGMouseButton,
        itemManager: MenuBarItemManager,
        menuBarManager: MenuBarManager
    ) {
        guard !MenuBarSpacerIdentity.matches(item.tag) else { return }
        if GroupFolders.folderID(of: item.tag) != nil {
            guard let appState = itemManager.appState, let screen = NSScreen.screen(for: displayID) else { return }
            _ = ThawBarItems.openFolder(item, appState: appState, on: screen)
            return
        }
        let clickStartTime = ContinuousClock.now
        let panel = menuBarManager.thawBarPanelIfCreated
        let controller = menuBarManager.sectionController
        let isConcealed = !itemManager.isOpenableAtFrame(item, foldedOrigin: foldedOrigin, on: displayID, controller: controller)
        let admission = menuBarManager.revealGate.beginPresentationClick(
            item.uniqueIdentifier,
            isConcealed: isConcealed
        )
        let preHideSiblings = itemManager.siblingIdentityContext(for: item)
        closeBeforePress(panel: panel, section: menuBarManager.section(withName: section))
        Task {
            let outcome = await Self.performClick(
                item: item,
                button: button,
                displayID: displayID,
                foldedOrigin: foldedOrigin,
                itemManager: itemManager,
                admission: admission,
                isConcealed: isConcealed,
                priorSiblings: preHideSiblings
            ) {
                await panel?.waitUntilClosed(timeout: .milliseconds(200))
            }
            if case .completed = outcome {
                itemManager.appState?.imageCache.retakePictureAfterOpening(item)
            }
            let duration = clickStartTime.duration(to: .now)
            ThawBarItemView.logClickCompleted(button: button, item: item, duration: duration)
        }
    }
}

extension ThawBarItemView {
    /// What a press in the Rebrab Bar closes first. An open folder panel closes by itself: it isn't its section's
    /// presentation, so hiding the section would leave it up and end that section's grant, which the folder never took
    /// (MB-SEC-056, 06#10). Otherwise the section hides, as before.
    static func closeBeforePress(panel: ThawBarPanel?, section: MenuBarSection?) {
        if let panel, pressClosesFolder(panel.presentation, isVisible: panel.isVisible) {
            panel.close()
        } else {
            section?.hide()
        }
    }

    /// Whether a press, by pointer, keyboard or Accessibility, closes the panel as a folder rather than hiding a section.
    static func pressClosesFolder(_ presentation: ThawBarPanel.Presentation, isVisible: Bool) -> Bool {
        presentation == .folder && isVisible
    }
}

extension ThawBarContentView {
    /// Concealed sections can still render from app icons when captures fail.
    var canShowItemsWithoutCaptures: Bool {
        OverflowFallbackIcon.supportsMissingCaptureFallback(for: section)
    }

    /// Activates the focused tile via `ThawBarItemView.triggerClick`, capturing folded origin
    /// and reveal-lock presentation authorization before closing the panel.
    func activateKeyboardTarget(_ target: MenuBarItem, foldedOnDisplay: Set<String>) {
        ThawBarItemView.triggerClick(
            item: target,
            section: section,
            displayID: screen.displayID,
            foldedOrigin: foldedOnDisplay.contains(target.canonicalIdentifier),
            button: .left,
            itemManager: itemManager,
            menuBarManager: menuBarManager
        )
    }
}
