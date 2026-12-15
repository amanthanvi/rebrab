//
//  LayoutSectionOptions.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

struct LayoutSectionOptions: View {
    @Bindable var settings: LayoutSettings
    let isHidingUnavailable: Bool

    var body: some View {
        ThawSection {
            Text("Sections")
        } content: {
            // Arrangement leads because it gates the section controls.
            ThawPillPicker(
                "Item arrangement",
                selection: $settings.menuBarArrangementMode,
                values: MenuBarArrangementMode.allCases,
                title: \.localized
            )
            .settingsSearchAnchor("advanced.menuBarArrangementMode")
            .annotation(settings.menuBarArrangementMode.explanation)

            Toggle(
                "Always Hidden",
                isOn: $settings.enableAlwaysHiddenSection
            )
            .settingsSearchAnchor("advanced.enableAlwaysHiddenSection")
            .annotation("Adds a third section for items you rarely need. They stay out of sight when you show your Hidden items.")
            ThawPicker("Section divider style", selection: $settings.sectionDividerStyle) {
                ForEach(SectionDividerStyle.allCases) { style in
                    Text(style.localized).tag(style)
                }
            }
            .settingsSearchAnchor("advanced.sectionDividerStyle")
            if settings.sectionDividerStyle == .custom {
                CustomSectionDividerControls(settings: settings)
            }
            ThawPicker("When an app adds its first icon", selection: $settings.newAppArrival) {
                ForEach(NewAppArrival.allCases) { arrival in
                    Text(arrival.localized).tag(arrival)
                }
            }
            .settingsSearchAnchor("layout.newAppArrival")
            .annotation(settings.newAppArrival.explanation)
            Toggle("Show every section while dragging", isOn: $settings.showAllSectionsOnUserDrag)
                .settingsSearchAnchor("layout.showAllSectionsOnUserDrag")
                .annotation("While you ⌘-drag an item in the menu bar, hidden sections open so you can drop it into any of them. On a full bar with a notch, macOS's overflow button can cover the divider: move the item in Layout, or with Move to in its menu in search, instead.")
            ThawPicker("While Hidden is shown", selection: $settings.revealRoom) {
                ForEach(RevealRoomSetting.allCases, id: \.self) { setting in
                    Text(setting.localized).tag(setting)
                }
            }
            .disabled(revealRoomUnavailable)
            .settingsSearchAnchor("layout.revealRoom")
            .annotation(revealRoomUnavailable ? Self.revealRoomPerAppNote : Self.revealRoomNote)
        } footer: {
            MenuBarControlStatus(isHidingUnavailable: isHidingUnavailable)
        }
    }

    /// The controller's rule, from the same sources: the chosen method and the stored one (RevealRoomSetting.isUnavailable).
    private var revealRoomUnavailable: Bool {
        RevealRoomSetting.isUnavailable(perAppChosen: settings.enableNativeAppHiding, perAppInForce: MenuBarMechanism.storedMode() == .perApp)
    }

    private static let revealRoomNote: LocalizedStringResource = """
    When you show Hidden in the menu bar, your Shown app items (or those left of Rebrab’s icon) are hidden to make room; \
    macOS’s own items stay. Making room keeps Standard hiding in force while Hidden is shown, so Focus, Live Activities \
    and apps outside /Applications stay hidden during the reveal too. Not when the Rebrab Bar shows Hidden, during a \
    ⌘-drag, while a module holds Hidden, or while Hidden is always shown.
    """

    private static let revealRoomPerAppNote: LocalizedStringResource = """
    Only with Standard hiding. With Per-app hiding, making room would switch every Shown app off in System Settings \
    each time.
    """
}
