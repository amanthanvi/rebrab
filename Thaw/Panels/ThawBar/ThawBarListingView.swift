//
//  ThawBarListingView.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Algorithms
import MenuBarModel
import SwiftUI
import ThawUI

/// The measures of a Rebrab Bar's two parts, pure so the heights and the break are tested without drawing (MB-SB-011).
nonisolated enum ThawBarListingMetrics {
    /// The height of the divider's row in the vertical and grid arrangements.
    static let dividerExtent: CGFloat = 9

    /// Whether a divider is drawn: the Visible part has items, and Hidden has items or a message of its own before it.
    static func hasDivider(hidden: Int, visible: Int, hasMessage: Bool = false) -> Bool {
        visible > 0 && (hidden > 0 || hasMessage)
    }

    /// The flat index the second part starts at, or 0 when no tile comes before it (the keyboard's `breakAt`).
    static func breakIndex(hidden: Int, visible: Int) -> Int {
        hasDivider(hidden: hidden, visible: visible) ? hidden : 0
    }

    /// The rows of a grid: each part chunked into rows of its own.
    static func gridRowCount(hidden: Int, visible: Int, columns: Int) -> Int {
        let width = max(1, columns)
        return (hidden + width - 1) / width + (visible + width - 1) / width
    }

    /// The content height of the bar before the screen's cap. With one part and no message it is `ThawBarLayout.contentHeight`
    /// (#419), so its tests guard the live path and an empty bar keeps the status row. With two parts the vertical and grid bars
    /// add the divider's row, and Hidden's message counts as a row of its own.
    static func height(
        layout: ThawBarLayout,
        hidden: Int,
        visible: Int,
        columns: Int,
        rowHeight: CGFloat,
        contentHeight: CGFloat,
        hasMessage: Bool = false
    ) -> CGFloat {
        let count = hidden + visible
        guard hasDivider(hidden: hidden, visible: visible, hasMessage: hasMessage) else {
            return layout.contentHeight(itemCount: count, columns: max(1, columns), rowHeight: rowHeight, statusHeight: contentHeight)
        }
        let message = hasMessage ? contentHeight : 0
        switch layout {
        case .horizontal: return contentHeight
        case .vertical: return CGFloat(count) * rowHeight + dividerExtent + message
        case .grid: return CGFloat(gridRowCount(hidden: hidden, visible: visible, columns: columns)) * rowHeight + dividerExtent + message
        }
    }

    /// Whether Hidden's own message is drawn beside a Visible part: Hidden has no item, the Visible part has some, and the
    /// message says something (every one but the plain "Nothing in Hidden yet.", which the Visible part answers).
    static func showsHiddenMessage(hidden: Int, visible: Int, isPlain: Bool) -> Bool {
        hidden == 0 && visible > 0 && !isPlain
    }
}

/// When the horizontal bar scrolls to Hidden's last tile: once per presentation (`ThawBar.show` gives each show its own number),
/// as soon as the listing has both parts. Pure, so a Visible part that arrives after the first render, a reopen of the reused
/// panel and a refill after both parts went empty are tested without drawing. Its state lives above the listing view, which an
/// empty bar removes.
nonisolated struct ThawBarScrollAnchor: Equatable {
    private(set) var isAnchored = false
    private var presentation: Int?

    /// The tile to scroll to now, or nil: not yet two parts, or already anchored in this presentation. A new presentation
    /// anchors again.
    mutating func target(hasDivider: Bool, lastHidden: String?, presentation: Int) -> String? {
        if self.presentation != presentation {
            self.presentation = presentation
            isAnchored = false
        }
        guard hasDivider, !isAnchored, let lastHidden else { return nil }
        isAnchored = true
        return lastHidden
    }

    /// Where the bar scrolls once it is ready: to the keyboard's highlighted tile when a keyboard session has one, since a
    /// session decides where the bar looks (Hidden's last tile would put a highlight on the far side of a screen-wide bar off
    /// screen, with the focus scroll, which runs on a change of focus, never fired for a highlight already there), else to
    /// Hidden's last tile. Consumes the presentation's anchor either way.
    enum Scroll: Equatable {
        case focused(String)
        case lastHidden(String)
    }

    mutating func scroll(hasDivider: Bool, lastHidden: String?, presentation: Int, focusedID: String?) -> Scroll? {
        guard let id = target(hasDivider: hasDivider, lastHidden: lastHidden, presentation: presentation) else { return nil }
        if let focusedID { return .focused(focusedID) }
        return .lastHidden(id)
    }
}

/// Draws a listing's two parts in the display's arrangement, with a divider between them when both have items. The keyboard sees
/// one run, Hidden's tiles then the Visible part's, by tile identity (`ThawBarKeyboardFocus`), and every layout keeps the focused
/// tile in view as it moves, is reordered or changes layout (`scrollKey`).
struct ThawBarListingView<ItemView: View>: View {
    let listing: ThawBarListing
    let layout: ThawBarLayout
    let gridColumns: Int
    let itemSpacing: CGFloat
    let contentHeight: CGFloat
    let rowHeight: CGFloat
    let columnWidths: [CGFloat]
    let isHorizontalScrollEnabled: Bool
    /// Hidden's own message, drawn before the divider when Hidden is empty and the Visible part isn't; nil draws none.
    let hiddenMessage: LocalizedStringResource?
    /// The number of this show of the Bar; the horizontal anchor starts again with it.
    let presentationID: Int
    /// Owned by the content view, which outlives an empty listing.
    @Binding var anchor: ThawBarScrollAnchor
    let scrollKey: ThawBarKeyboardScrollKey
    @ViewBuilder let tile: (MenuBarItem) -> ItemView

    private var hasDivider: Bool {
        ThawBarListingMetrics.hasDivider(hidden: listing.hidden.count, visible: listing.visible.count, hasMessage: hiddenMessage != nil)
    }

    private var hasVisiblePart: Bool {
        !listing.visible.isEmpty
    }

    var body: some View {
        ScrollViewReader { proxy in
            Group {
                switch layout {
                case .horizontal: horizontal(proxy)
                case .vertical: vertical
                case .grid: grid
                }
            }
            .thawBarScrollToFocus(proxy: proxy, key: scrollKey)
        }
    }

    // MARK: Horizontal

    private func horizontal(_ proxy: ScrollViewProxy) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: itemSpacing) {
                if let hiddenMessage { message(hiddenMessage) }
                run(listing.hidden, label: "Hidden")
                if hasDivider { divider(isVertical: true) }
                run(listing.visible, label: "Visible")
            }
            .frame(height: contentHeight)
        }
        .environment(\.isScrollEnabled, isHorizontalScrollEnabled)
        .defaultScrollAnchor(.trailing)
        // With both parts the bar opens on Hidden's last tile, so Hidden reads as it does without the Visible part. Once per
        // presentation, when the first two-part listing is ready: the Visible part can arrive after the first render, and the
        // hosting graph is reused, so a reopen starts again (`presentationID`).
        .onAppear { anchorIfReady(proxy) }
        .onChange(of: AnchorKey(hasDivider: hasDivider, lastHidden: listing.hidden.last?.uniqueIdentifier, presentation: presentationID)) {
            anchorIfReady(proxy)
        }
    }

    private struct AnchorKey: Equatable {
        let hasDivider: Bool
        let lastHidden: String?
        let presentation: Int
    }

    private func anchorIfReady(_ proxy: ScrollViewProxy) {
        let scroll = anchor.scroll(
            hasDivider: hasDivider,
            lastHidden: listing.hidden.last?.uniqueIdentifier,
            presentation: presentationID,
            focusedID: scrollKey.targetID
        )
        switch scroll {
        case let .focused(id): proxy.scrollTo(id)
        case let .lastHidden(id): proxy.scrollTo(id, anchor: .trailing)
        case nil: break
        }
    }

    // MARK: Vertical

    private var vertical: some View {
        ScrollView(.vertical) {
            VStack(spacing: itemSpacing) {
                if let hiddenMessage { message(hiddenMessage) }
                run(listing.hidden, label: "Hidden")
                if hasDivider { divider(isVertical: false).frame(height: ThawBarListingMetrics.dividerExtent) }
                run(listing.visible, label: "Visible")
            }
        }
    }

    // MARK: Grid

    private var grid: some View {
        ScrollView(.vertical) {
            VStack(spacing: 0) {
                if let hiddenMessage { message(hiddenMessage) }
                gridBlock(listing.hidden, label: "Hidden")
                if hasDivider { divider(isVertical: false).frame(height: ThawBarListingMetrics.dividerExtent) }
                gridBlock(listing.visible, label: "Visible")
            }
        }
    }

    /// One part as rows of `gridColumns`, columns aligned with the other part's when the grid has more than one row.
    private func gridBlock(_ items: [MenuBarItem], label: LocalizedStringKey) -> some View {
        let rows = Array(items.chunks(ofCount: max(1, gridColumns)))
        let isMultiRow = ThawBarListingMetrics.gridRowCount(hidden: listing.hidden.count, visible: listing.visible.count, columns: gridColumns) > 1
        return VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.first?.uniqueIdentifier) { _, rowItems in
                HStack(spacing: itemSpacing) {
                    ForEach(Array(rowItems.enumerated()), id: \.element.uniqueIdentifier) { colIndex, item in
                        if isMultiRow, columnWidths.indices.contains(colIndex) {
                            tile(item)
                                .frame(width: columnWidths[colIndex], alignment: .center)
                        } else {
                            tile(item)
                        }
                    }
                    // Pad partial rows only in multi-row grids to align with the columns above.
                    if isMultiRow, rowItems.count < gridColumns {
                        ForEach(rowItems.count ..< gridColumns, id: \.self) { colIndex in
                            Color.clear.frame(width: columnWidths.indices.contains(colIndex) ? columnWidths[colIndex] : 0, height: rowHeight)
                        }
                    }
                }
                .frame(height: rowHeight)
            }
        }
        .modifier(PartGrouping(label: label, isGrouped: hasVisiblePart && !items.isEmpty))
    }

    // MARK: Parts

    /// One part's tiles in a run, labelled for VoiceOver while there are two parts.
    @ViewBuilder
    private func run(_ items: [MenuBarItem], label: LocalizedStringKey) -> some View {
        if !items.isEmpty {
            switch layout {
            case .vertical:
                VStack(spacing: itemSpacing) { tiles(items) }
                    .modifier(PartGrouping(label: label, isGrouped: hasVisiblePart))
            default:
                HStack(spacing: itemSpacing) { tiles(items) }
                    .modifier(PartGrouping(label: label, isGrouped: hasVisiblePart))
            }
        }
    }

    private func tiles(_ items: [MenuBarItem]) -> some View {
        ForEach(items, id: \.uniqueIdentifier) { item in
            tile(item)
        }
    }

    private func message(_ text: LocalizedStringResource) -> some View {
        Text(text)
            .padding(.horizontal, ThawSpacing.row)
    }

    /// The break between the parts: the bar's ink at low emphasis, out of the keyboard's and VoiceOver's reach.
    private func divider(isVertical: Bool) -> some View {
        Capsule()
            .fill(Color.primary.opacity(0.3))
            .frame(width: isVertical ? 1 : nil, height: isVertical ? max(12, contentHeight * 0.5) : 1)
            .padding(.horizontal, isVertical ? 0 : ThawSpacing.row)
            .accessibilityHidden(true)
    }

    /// Groups a part's tiles under one VoiceOver label, only while the bar has both parts, so a Hidden-only bar reads as it did.
    private struct PartGrouping: ViewModifier {
        let label: LocalizedStringKey
        let isGrouped: Bool

        func body(content: Content) -> some View {
            if isGrouped {
                content.accessibilityElement(children: .contain).accessibilityLabel(Text(label))
            } else {
                content
            }
        }
    }
}

extension ThawBarContentView {
    /// Hidden's own message for a bar whose Hidden part is empty and whose Visible part isn't: what Hidden has to say (it can't
    /// be read, its apps aren't running, items wait behind macOS's », ...), drawn before the divider. The plain "Nothing in
    /// Hidden yet." is left out, since the Visible part answers it. Kept out of ThawBarContentView.swift, which is at its
    /// SwiftLint baseline length.
    func hiddenMessageBesideVisible(_ listing: ThawBarListing) -> LocalizedStringResource? {
        guard section == .hidden, listing.hidden.isEmpty, !listing.visible.isEmpty else { return nil }
        let message = ThawBarItems.emptyMessage(
            for: section, folderMembers: folderMembers, itemManager: itemManager, menuBarManager: menuBarManager, on: screen.displayID
        )
        let isPlain = ThawBarItems.isPlainEmptyMessage(message)
        return ThawBarListingMetrics.showsHiddenMessage(hidden: 0, visible: listing.visible.count, isPlain: isPlain) ? message : nil
    }

    /// The listing's parts in the display's arrangement, with their pictures resolved once.
    func renderableItemsView(
        renderable: ThawBarListing,
        images: [MenuBarItemTag: MenuBarItemDisplayImage]
    ) -> some View {
        let layoutKey = ThawBarKeyboardLayoutKey(
            renderable: renderable,
            layout: layout,
            columns: gridColumns,
            presentation: appState.navigationState.thawBarPresentationID
        )
        return ThawBarListingView(
            listing: renderable,
            layout: layout,
            gridColumns: gridColumns,
            itemSpacing: itemSpacing,
            contentHeight: contentHeight,
            rowHeight: itemRowHeight,
            columnWidths: layout == .grid ? columnWidths(listing: renderable, using: images) : [],
            isHorizontalScrollEnabled: frame.width == screen.frame.width,
            hiddenMessage: hiddenMessageBesideVisible(renderable),
            presentationID: layoutKey.presentation,
            anchor: $scrollAnchor,
            scrollKey: ThawBarKeyboardScrollKey(focusedID: keyboardFocus.focusedID, layoutKey: layoutKey)
        ) { item in
            if layoutKey.spacerIDs.contains(item.uniqueIdentifier), let image = images[item.tag] {
                MenuBarItemGlyph(image: image, fittingHeight: itemSizing.fittingHeight, drawnSize: itemSizing.glyphSize(for: image))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .id(item.uniqueIdentifier)
            } else {
                itemView(for: item, image: images[item.tag])
                    .id(item.uniqueIdentifier)
            }
        }
        .scrollIndicatorsFlash(trigger: scrollIndicatorsFlashTrigger)
        .task {
            scrollIndicatorsFlashTrigger += 1
        }
    }

    /// The height the listing's parts need in the display's arrangement, before the screen's cap.
    func contentExtent(of listing: ThawBarListing) -> CGFloat {
        ThawBarListingMetrics.height(
            layout: layout,
            hidden: listing.hidden.count,
            visible: listing.visible.count,
            columns: gridColumns,
            rowHeight: itemRowHeight,
            contentHeight: contentHeight,
            hasMessage: hiddenMessageBesideVisible(listing) != nil
        )
    }
}
