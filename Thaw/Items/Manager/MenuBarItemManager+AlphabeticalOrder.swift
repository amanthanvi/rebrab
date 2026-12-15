//
//  MenuBarItemManager+AlphabeticalOrder.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel

enum MenuBarItemSortDirection {
    case ascending
    case descending
}

@MainActor
enum MenuBarItemAlphabeticalOrder {
    static func sorted(
        _ items: [MenuBarItem],
        groups: [ResolvedGroup],
        direction: MenuBarItemSortDirection
    ) -> [MenuBarItem] {
        var fixed = Set(items.indices.filter {
            items[$0].isControlItem || items[$0].tag.isLayoutAnchoredSystemItem
                || items[$0].isNativeOverflowControl || items[$0].tag.isCaptureActivityIndicator
                || MenuBarSpacerManager.isSpacerTag(items[$0].tag)
        })
        // A group crossing a fixed anchor cannot move as a block without moving that anchor.
        for group in groups where group.range.contains(where: fixed.contains) {
            fixed.formUnion(group.memberIndices)
        }
        var result = items
        var start = 0
        for end in Array(fixed).sorted() + [items.count] {
            let range = start ..< end
            var claimed = Set<Int>()
            var units = [(name: String, indices: [Int])]()
            for index in range where !claimed.contains(index) {
                let group = groups.first {
                    $0.memberIndices.contains(index) && $0.memberIndices.allSatisfy(range.contains)
                }
                let indices = group?.memberIndices ?? [index]
                claimed.formUnion(indices)
                // The name without a sibling label (ItemSiblingLabels): a label is display only, so it never decides an
                // order the sort writes. An app's items that share its name keep their order.
                units.append((group?.displayName ?? items[index].displayNameWithoutLabel, indices))
            }
            units.sort {
                let comparison = $0.name.localizedStandardCompare($1.name)
                if comparison == .orderedSame {
                    return $0.indices[0] < $1.indices[0]
                }
                return comparison == (direction == .ascending ? .orderedAscending : .orderedDescending)
            }
            let reordered = units.flatMap(\.indices).map { items[$0] }
            result.replaceSubrange(range, with: reordered)
            start = end + 1
        }
        return result
    }
}

extension MenuBarItemManager {
    /// The listing the sort compares with and commits from: `layoutListing()` for the section (layoutProjected), so a bar listed
    /// as already sorted is not rewritten. It's unfiltered: a closed app's retained snapshot is in it, so the app keeps its slot
    /// (`SectionLayoutRecord.setOrder` moves a key the sort leaves out to the tail). No list keeps it: Layout, Search, the Rebrab Bar
    /// and the Always Hidden panel list only what publication published (`publishedListing`, #277 and #282).
    func sortListing(in section: MenuBarSection.Name, controller: any MenuBarSectionControlling, allowsAlwaysHidden: Bool) -> [MenuBarItem] {
        layoutListing(hider: controller, allowsAlwaysHidden: allowsAlwaysHidden).managedItems(for: section)
    }

    func sortItems(in section: MenuBarSection.Name, direction: MenuBarItemSortDirection) {
        // Layout's Sort: refused before any write while the saved layout is held (#474).
        guard let appState, !LayoutHeldRefusal.refuses(appState) else { return }
        let controller = appState.menuBarManager.sectionController
        let items = sortListing(in: section, controller: controller, allowsAlwaysHidden: appState.settings.layout.enableAlwaysHiddenSection)
        let sorted = MenuBarItemAlphabeticalOrder.sorted(
            items,
            groups: appState.itemGroupManager.resolvedGroups(for: items),
            direction: direction
        )
        guard sorted.map(\.uniqueIdentifier) != items.map(\.uniqueIdentifier) else { return }
        Self.diagLog.info("Alphabetical sort: section=\(section.rawValue) direction=\(String(describing: direction)) items=\(sorted.count)")
        // The sort menu is the user arranging in Layout, so Manual lets it move the items.
        OverflowOrderPolicy.commitPaneOrder(sorted, previous: items, section: section, controller: controller) {
            scheduleSectionOrderApply(for: section)
            Task { @MainActor [weak self] in
                guard let self else { return }
                if section != .visible, let revealed = controller.revealedSection,
                   revealed == section || (section == .hidden && revealed == .alwaysHidden)
                {
                    guard let hold = await repairs.enterForUserEdit() else { return }
                    await applySectionItemOrder(
                        sections: [section],
                        controller: controller,
                        whileRevealing: revealed,
                        reason: .userReorder,
                        permit: StoreWritePermit(hold)
                    )
                    repairs.leave(hold)
                }
                await cacheItemsRegardless(skipRecentMoveCheck: true)
            }
        }
    }
}
