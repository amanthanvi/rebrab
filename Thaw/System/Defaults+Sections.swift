//
//  Defaults+Sections.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The sections themselves: the Always-Hidden section, dividers, arrival of new items and the swap bar.
nonisolated extension Defaults.DefaultValue {
    static let enableAlwaysHiddenSection = false
    static let showAllSectionsOnUserDrag = true
    static let newAppArrival = NewAppArrival.marker
    static let newItemsSection = "hidden"
    static let sectionDividerStyle: SectionDividerStyle = .noDivider
    static let customSectionDividerIsTemplate = true
    static let enableSecondaryContextMenu = true
    static let menuBarArrangementMode = MenuBarArrangementMode.automatic
    static let enableMenuBarItemDescenders = false
    static let enableSwapBar = false
    static let swapOnThawIconClick = false
    static let showAlwaysHiddenOnIconDoubleClick = true
    static let enableControlItemPanel = false
    static let swapActive = false
    /// Native Always-Hidden: writes NSStatusItem VisibleCC <label> = false
    /// into the owning app's domain so the host stops publishing the item.
    /// Touches other apps' domains, so off until validated. Default: false.
    static let useNativeAlwaysHide = false
}

nonisolated extension Defaults {
    /// The registered defaults for DefaultValue's section settings.
    ///
    /// `enableSwapBar` is not registered: the legacy-key migration runs only while it is unset,
    /// and unset already reads as false.
    static var sectionsRegistrations: [Key: Any] {
        [
            .enableAlwaysHiddenSection: DefaultValue.enableAlwaysHiddenSection,
            .showAllSectionsOnUserDrag: DefaultValue.showAllSectionsOnUserDrag,
            .newAppArrival: DefaultValue.newAppArrival.rawValue,
            .newItemsSection: DefaultValue.newItemsSection,
            .sectionDividerStyle: DefaultValue.sectionDividerStyle.rawValue,
            .customSectionDividerIsTemplate: DefaultValue.customSectionDividerIsTemplate,
            .enableSecondaryContextMenu: DefaultValue.enableSecondaryContextMenu,
            .menuBarArrangementMode: DefaultValue.menuBarArrangementMode.rawValue,
            .enableMenuBarItemDescenders: DefaultValue.enableMenuBarItemDescenders,
            .enableControlItemPanel: DefaultValue.enableControlItemPanel,
            .swapOnThawIconClick: DefaultValue.swapOnThawIconClick,
            .showAlwaysHiddenOnIconDoubleClick: DefaultValue.showAlwaysHiddenOnIconDoubleClick,
            .swapActive: DefaultValue.swapActive,
            .useNativeAlwaysHide: DefaultValue.useNativeAlwaysHide,
        ]
    }
}
