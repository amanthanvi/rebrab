//
//  ThawBarContentView.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Algorithms
import Combine
import MenuBarModel
import SwiftUI
import ThawCapture
import ThawUI

struct ThawBarContentView: View {
    let appState: AppState
    let colorManager: ThawBarColorManager
    let keyboardFocus: ThawBarKeyboardFocus
    let itemManager: MenuBarItemManager
    let imageCache: MenuBarItemImageCache
    /// Only items with a resolved picture take a cell or a keyboard stop.
    var imageResolver = OverflowFallbackIcon.resolvedImages
    let menuBarManager: MenuBarManager
    @State var frame = CGRect.zero
    @State var scrollIndicatorsFlashTrigger = 0
    @State private var cacheGracePeriodActive = true
    @State private var loadingTimedOut = false
    @State var scrollAnchor = ThawBarScrollAnchor()
    @State private var visibleControlItemState: ControlItem.HidingState

    let visibleControlItem: ControlItem?
    let screen: NSScreen
    let section: MenuBarSection.Name
    /// A folder's members, when the panel shows one folder.
    let folderMembers: [String]?

    init(
        appState: AppState,
        colorManager: ThawBarColorManager,
        keyboardFocus: ThawBarKeyboardFocus,
        itemManager: MenuBarItemManager,
        imageCache: MenuBarItemImageCache,
        menuBarManager: MenuBarManager,
        visibleControlItem: ControlItem?,
        screen: NSScreen,
        section: MenuBarSection.Name,
        folderMembers: [String]?
    ) {
        self.appState = appState
        self.colorManager = colorManager
        self.keyboardFocus = keyboardFocus
        self.itemManager = itemManager
        self.imageCache = imageCache
        self.menuBarManager = menuBarManager
        self.visibleControlItem = visibleControlItem
        self.screen = screen
        self.section = section
        self.folderMembers = folderMembers
        self._visibleControlItemState = State(initialValue: visibleControlItem?.state ?? .hideSection)
    }

    private var visibleControlItemStatePublisher: AnyPublisher<ControlItem.HidingState, Never> {
        guard let visibleControlItem else {
            return Empty().eraseToAnyPublisher()
        }
        return visibleControlItem.$state.eraseToAnyPublisher()
    }

    private var configuration: MenuBarAppearanceConfigurationV2 {
        appState.appearanceManager.effectiveConfiguration(on: screen)
    }

    private var thawBarAppearance: ResolvedThawBarAppearance {
        configuration.resolvedThawBarAppearance
    }

    private var displaySettings: DisplaySettingsManager {
        appState.settings.displaySettings
    }

    var layout: ThawBarLayout {
        displaySettings.configuration(for: screen.displayID).thawBarLayout
    }

    var gridColumns: Int {
        displaySettings.configuration(for: screen.displayID).gridColumns
    }

    var itemSpacing: CGFloat {
        let offset = CGFloat(displaySettings.configuration(for: screen.displayID).itemSpacingOffset).rounded()
        return itemSizing.spacing(max(0, ThawSpacing.base + offset))
    }

    private var horizontalPadding: CGFloat {
        ThawSpacing.base
    }

    private var verticalPadding: CGFloat {
        screen.hasNotch && thawBarAppearance.hasRoundedShape ? 2 : 0
    }

    var contentHeight: CGFloat {
        let menuBarHeight = screen.getMenuBarHeightEstimate()
        if configuration.shapeKind != .noShape, configuration.isInset, screen.hasNotch {
            return menuBarHeight - appState.appearanceManager.menuBarInsetAmount * 2
        }
        return menuBarHeight
    }

    var itemMaxHeight: CGFloat? {
        // Preserve native icon height regardless of shape insets; the clip trims overflow.
        let menuBarHeight = screen.getMenuBarHeightEstimate()
        return menuBarHeight > 0 ? menuBarHeight : nil
    }

    /// Reuse resolved images for grid column widths instead of resolving twice. Both parts' rows count, so their columns line up.
    func columnWidths(
        listing: ThawBarListing,
        using images: [MenuBarItemTag: MenuBarItemDisplayImage]
    ) -> [CGFloat] {
        guard let maxHeight = itemMaxHeight, maxHeight > 0 else { return [] }
        let rows = Array(listing.hidden.chunks(ofCount: gridColumns)) + Array(listing.visible.chunks(ofCount: gridColumns))
        return (0 ..< gridColumns).map { col in
            rows.compactMap { row in
                guard let item = row.dropFirst(col).first, let image = images[item.tag] else { return nil }
                return itemSizing.glyphSize(for: image).width + ThawBarAppIconBadge.addedWidth(for: item, appState: appState)
            }.max() ?? 0
        }
    }

    /// Cap vertical and grid content to keep the panel within the visible screen.
    private var maxContentHeight: CGFloat {
        let menuBarHeight = screen.getMenuBarHeightEstimate()
        let available = (screen.frame.maxY - menuBarHeight) - screen.visibleFrame.minY
        let totalPadding: CGFloat = 10 + verticalPadding * 2
        return max(available - totalPadding, contentHeight)
    }

    private var clipShape: ThawBarBorderShape {
        ThawBarBorderShape.thawBarClip(height: contentHeight, roundness: thawBarAppearance.cornerRoundness)
    }

    func itemView(for item: MenuBarItem, image: MenuBarItemDisplayImage?) -> ThawBarItemView {
        let itemID = item.uniqueIdentifier
        return ThawBarItemView(
            itemManager: itemManager,
            menuBarManager: menuBarManager,
            item: item,
            section: section,
            displayID: screen.displayID,
            sizing: itemSizing,
            tooltipDelay: appState.settings.visibility.tooltipDelay,
            displayImage: image,
            isFoldedOrigin: appState.nativeOverflowPresence.folded(on: screen.displayID).contains(item.canonicalIdentifier),
            isKeyboardFocused: keyboardFocus.focusedID == itemID,
            onPointerEntered: { keyboardFocus.pointerEntered(itemID) }
        )
    }

    var body: some View {
        let listing = ThawBarItems.items(in: section, folderMembers: folderMembers, itemManager: itemManager, appState: appState, on: screen.displayID)
        let items = listing.all
        let images = resolvedImages(items: items, controlState: visibleControlItemState)
        let renderable = listing.filtering { images[$0.tag] != nil }
        let renderableItems = renderable.all
        let foldedOnDisplay = appState.nativeOverflowPresence.folded(on: screen.displayID)
        ZStack {
            ThawBarChrome(
                colorManager: colorManager,
                menuBarManager: menuBarManager,
                iconShades: appState.appearanceManager.iconShades,
                screen: screen,
                appearance: thawBarAppearance,
                overridesMenuBar: configuration.thawBarAppearance.overridesMenuBar,
                shape: clipShape
            ) {
                content(items: items, renderable: renderable, images: images)
                    .modifier(ThawBarContentHeight(height: min(contentExtent(of: renderable), maxContentHeight), isStatusRow: renderableItems.isEmpty))
                    .padding(.horizontal, horizontalPadding)
                    .padding(.vertical, verticalPadding)
            }

            if thawBarAppearance.hasBorder {
                // Trace the clip; omit the square-corner top edge to avoid the display's rounded-corner clipping.
                ThawBarBorderShape.thawBarBorder(
                    height: contentHeight,
                    roundness: thawBarAppearance.cornerRoundness,
                    borderWidth: CGFloat(thawBarAppearance.borderWidth)
                )
                .stroke(lineWidth: CGFloat(thawBarAppearance.borderWidth))
                .foregroundStyle(Color(cgColor: thawBarAppearance.borderColor))
            }
        }
        // The 5pt inset is what makes this read as a floating bar.
        .padding(5)
        // The panel supplies the shadow; another here enters its alpha mask and adds a second contour.
        .frame(maxWidth: screen.frame.width)
        .fixedSize(horizontal: true, vertical: layout == .horizontal)
        .thawBarKeyboardBridge(
            keyboardFocus: keyboardFocus,
            renderable: renderable,
            layout: layout,
            gridColumns: gridColumns,
            presentation: appState.navigationState.thawBarPresentationID
        ) {
            activateKeyboardTarget($0, foldedOnDisplay: foldedOnDisplay)
        }
        .onChange(of: thawBarAppearance, initial: true) { _, appearance in
            menuBarManager.thawBarPanelIfCreated?.hasShadow = appearance.hasShadow || appearance.backgroundHasShadow
            menuBarManager.thawBarPanelIfCreated?.invalidateShadow()
        }
        .onAppear {
            // The folded Visible items listed under Hidden, brought up to date (M2 S3); the presence is observed.
            if let appState = menuBarManager.appState { appState.nativeOverflowPresence.refresh(from: appState) }
            Self.diagLog.notice("""
            ThawBarContentView appeared: \
            displayID=\(screen.displayID) \
            backingScaleFactor=\(Double(screen.backingScaleFactor)) \
            hasNotch=\(screen.hasNotch) \
            contentHeight=\(Double(contentHeight)) \
            itemMaxHeight=\(Double(itemMaxHeight ?? 0)) itemScale=\(Double(itemSizing.scale)) \
            menuBarHeight=\(Double(screen.getMenuBarHeightEstimate())) \
            layout=\(String(describing: layout)) \
            items=\(items.count) \
            section=\(section.logString)
            """)
        }
        .onFrameChange(update: $frame)
        .onReceive(visibleControlItemStatePublisher) { state in
            visibleControlItemState = state
        }
        .task(id: section) {
            cacheGracePeriodActive = true
            loadingTimedOut = false
            try? await Task.sleep(for: .milliseconds(600))
            cacheGracePeriodActive = false
            try? await Task.sleep(for: .seconds(2))
            loadingTimedOut = true
        }
    }

    private static let diagLog = DiagLog(category: "ThawBar.Content")

    /// Opens the permissions settings pane, hiding the current section first.
    private func openPermissionsSettings() {
        menuBarManager.section(withName: section)?.hide()
        appState.navigationState.settingsNavigationIdentifier = .privacy
        appState.activate(withPolicy: appState.userWindowActivationPolicy)
        appState.openWindow(.settings)
    }

    private func openLayoutEditor() {
        menuBarManager.section(withName: section)?.hide()
        HotkeyAction.toggleLayoutEditor.perform(appState: appState)
    }

    private var loadingRow: some View {
        Text("Loading menu bar items…")
            .transition(.opacity)
    }

    /// Offer permissions settings on load failure, since missing permission is a common cause.
    @ViewBuilder
    private func failureRow(_ message: Text) -> some View {
        message
            .transition(.opacity)
        Button {
            openPermissionsSettings()
        } label: {
            // Link blue may miss 4.5:1 on sampled wallpaper; use an underline for the affordance.
            Text("Check Permissions")
                .underline()
                .padding(.horizontal, ThawSpacing.tight)
                .padding(.vertical, ThawSpacing.hairline)
        }
        .buttonStyle(.plain)
        .thawRowHover()
    }

    @ViewBuilder
    private func content(
        items: [MenuBarItem],
        renderable: ThawBarListing,
        images: [MenuBarItemTag: MenuBarItemDisplayImage]
    ) -> some View {
        // App-icon fallbacks keep the bar usable with Accessibility alone, without a screen-recording gate.
        if section == .alwaysHidden || section == .hidden, items.isEmpty {
            emptySectionView(items: items)
        } else if itemManager.hasNoManagedItems {
            noManagedItemsView
        } else if imageCache.hasNoRenderableItems(in: section), !canShowItemsWithoutCaptures {
            noRenderableItemsView
        } else {
            renderableItemsView(renderable: renderable, images: images)
        }
    }

    private func emptySectionView(items: [MenuBarItem]) -> some View {
        HStack {
            if cacheGracePeriodActive || menuBarManager.appState?.nativeOverflowPresence.isListingPending(on: screen.displayID) == true {
                loadingRow
            } else {
                Text(ThawBarItems.emptyMessage(for: section, folderMembers: folderMembers, itemManager: itemManager, menuBarManager: menuBarManager, on: screen.displayID))
                    .transition(.opacity)
                Button {
                    openLayoutEditor()
                } label: {
                    // Use an underline instead of link blue for wallpaper contrast, as in failureRow.
                    Text("Open Layout")
                        .underline()
                        .padding(.horizontal, ThawSpacing.tight)
                        .padding(.vertical, ThawSpacing.hairline)
                }
                .buttonStyle(.plain)
                .thawRowHover()
            }
        }
        .thawAnimation(ThawMotion.quick, value: cacheGracePeriodActive)
        .padding(.horizontal, ThawSpacing.row)
        .onChange(of: cacheGracePeriodActive) {
            Self.diagLog.debug("ThawBar content: grace period changed to \(self.cacheGracePeriodActive) for section \(self.section.logString), items still empty: \(items.isEmpty)")
        }
        .onChange(of: loadingTimedOut) {
            // Empty sections are not stalled loads; the timeout is diagnostic only here.
            Self.diagLog.debug("ThawBar content: loading timeout changed to \(self.loadingTimedOut) for section \(self.section.logString), items still empty: \(items.isEmpty)")
        }
        .onAppear {
            Self.diagLog.debug("ThawBar content: showing '\(self.cacheGracePeriodActive ? "Loading…" : "No items")' for section \(self.section.logString) (grace period active: \(self.cacheGracePeriodActive))")
        }
    }

    private var noManagedItemsView: some View {
        HStack {
            if loadingTimedOut {
                failureRow(Text("Couldn’t load menu bar items"))
            } else {
                loadingRow
            }
        }
        .thawAnimation(ThawMotion.quick, value: loadingTimedOut)
        .padding(.horizontal, ThawSpacing.row)
        .onChange(of: loadingTimedOut) {
            Self.diagLog.warning("ThawBar content: loading timeout changed to \(self.loadingTimedOut), itemCache.managedItems is still EMPTY")
        }
        .onAppear {
            Self.diagLog.warning("ThawBar content: showing 'Loading menu bar items…', itemCache.managedItems is EMPTY. This means the item cache has never been populated.")
        }
    }

    private var noRenderableItemsView: some View {
        HStack {
            if loadingTimedOut, !cacheGracePeriodActive {
                // Final state: no further automatic retry.
                failureRow(Text("Couldn’t show menu bar items"))
            } else {
                loadingRow
            }
        }
        .thawAnimation(ThawMotion.quick, value: cacheGracePeriodActive)
        .thawAnimation(ThawMotion.quick, value: loadingTimedOut)
        .padding(.horizontal, ThawSpacing.row)
        .onChange(of: loadingTimedOut) {
            Self.diagLog.warning("ThawBar content: hasNoRenderableItems timeout changed to \(self.loadingTimedOut) for section \(self.section.logString)")
        }
        .onAppear {
            Self.diagLog.warning("ThawBar content: showing '\(self.cacheGracePeriodActive ? "Loading…" : "Unable to display")' for section \(self.section.logString), imageCache.hasNoRenderableItems=true (grace period active: \(self.cacheGracePeriodActive), loadingTimedOut: \(self.loadingTimedOut), cached images count: \(self.imageCache.capturesByTag.count), items in section: \(self.itemManager.itemCache[self.section].count))")
        }
    }
}

// MARK: - ThawBarChrome

/// Isolate color-driven foreground, background, and clipping so sample ticks do not rebuild the item grid.
private struct ThawBarChrome<Content: View>: View {
    let colorManager: ThawBarColorManager
    let menuBarManager: MenuBarManager
    let iconShades: MenuBarIconShades
    let screen: NSScreen
    let appearance: ResolvedThawBarAppearance
    let overridesMenuBar: Bool
    let shape: ThawBarBorderShape
    @ViewBuilder let content: Content

    var body: some View {
        let iconShade = appearance.fillConfiguration.matchesIcons ? iconShades[screen.displayID] : nil
        let sample = ThawBarColorManager.backgroundSample(
            for: screen.displayID,
            overridesMenuBar: overridesMenuBar,
            sharedSamples: menuBarManager.averageColors,
            localSample: colorManager.colorDisplayID == screen.displayID ? colorManager.colorInfo : nil
        )
        content
            .foregroundStyle(ThawBarAppearanceForeground.resolve(
                appearance: appearance,
                sampledInfo: sample,
                adaptiveInfo: menuBarManager.averageColors[screen.displayID],
                palette: menuBarManager.wallpaperPalettes[screen.displayID],
                screen: screen,
                iconShade: iconShade
            ))
            .background {
                ThawBarAppearanceBackground(
                    appearance: appearance,
                    sampledColor: sample?.color,
                    adaptiveColor: menuBarManager.averageColors[screen.displayID]?.color,
                    palette: menuBarManager.wallpaperPalettes[screen.displayID],
                    shape: shape,
                    iconShade: iconShade
                )
            }
            .clipShape(shape)
    }
}
