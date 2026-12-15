//
//  HotkeysSettingsPane.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

struct HotkeysSettingsPane: View {
    @Environment(AppState.self) var appState
    let settings: HotkeysSettings
    @State private var tab = ShortcutsTab.visibility

    var body: some View {
        // Read here, not inside the alert's binding, so the pane observes it.
        let persistenceError = settings.lastPersistenceError

        // One tab per area, so a shortcut sits near its setting.
        let tabs = ShortcutsTab.offered(
            hasProfiles: !appState.profileManager.profiles.isEmpty,
            profilesOn: appState.profilesFeature.isOn
        )
        ThawForm {
            SettingsPaneTabs(
                selection: $tab,
                tabs: tabs,
                tabForSection: ShortcutsTab.init(section:)
            )
            .onChange(of: tabs) { _, tabs in
                // Deleting the last profile takes away the open tab, so the strip selects the first one again.
                if !tabs.contains(tab) {
                    tab = .visibility
                }
            }
            ThawSection {
                switch tabs.contains(tab) ? tab : .visibility {
                case .visibility:
                    hotkeyRecorder(forSection: .hidden)
                    hotkeyRecorder(forSection: .alwaysHidden)
                    hotkeyRecorder(forAction: .toggleSwap)
                    hotkeyRecorder(forAction: .toggleAutoRehide)
                    hotkeyRecorder(forAction: .toggleZenMode)
                    hotkeyRecorder(forAction: .toggleApplicationMenus)
                    hotkeyRecorder(forAction: .revealSystemMenuBar)
                case .menuBarItems:
                    hotkeyRecorder(forAction: .searchMenuBarItems)
                    hotkeyRecorder(forAction: .showItemHints)
                    MenuBarItemHotkeyList(
                        menuBarManager: appState.menuBarManager,
                        itemManager: appState.itemManager,
                        imageCache: appState.imageCache
                    )
                case .layout:
                    hotkeyRecorder(forAction: .toggleLayoutEditor)
                case .thawBar:
                    hotkeyRecorder(forAction: .enableThawBar)
                    hotkeyRecorder(forAction: .toggleThawBarAtPointer)
                case .profiles:
                    ForEach(appState.profileManager.profiles) { meta in
                        profileHotkeyRecorder(for: meta)
                    }
                }
            }
        }
        // The shortcut is written from a change callback that cannot throw, so
        // a failed write reaches the user here rather than only the log.
        .alert(
            "Couldn’t save shortcut",
            item: Binding(
                get: { persistenceError },
                set: { _ in settings.clearPersistenceError() }
            )
        ) { _ in
            Button("OK") { /* The alert dismisses itself, and its binding clears the error. */ }
        } message: { message in
            Text(message)
        }
    }

    @ViewBuilder
    private func hotkeyRecorder(forAction action: HotkeyAction) -> some View {
        if let hotkey = settings.hotkey(withAction: action) {
            HotkeyRecorder(hotkey: hotkey) {
                if let title = action.title {
                    // The anchor is the case's name, such as hotkeys.toggleHiddenSection.
                    Text(title)
                        .settingsSearchAnchor("hotkeys.\(action)")
                }
            }
        }
    }

    @ViewBuilder
    private func profileHotkeyRecorder(for meta: ProfileMetadata) -> some View {
        if let hotkey = appState.profileManager.profileHotkeys[meta.id] {
            HotkeyRecorder(hotkey: hotkey) {
                Text(meta.name)
            }
        }
    }

    @ViewBuilder
    private func hotkeyRecorder(forSection name: MenuBarSection.Name) -> some View {
        // The saved setting, which the settings process has too. A section there never learns it.
        if name != .alwaysHidden || appState.settings.layout.isAlwaysHiddenSectionEnabled {
            if case .hidden = name {
                hotkeyRecorder(forAction: .toggleHiddenSection)
            } else if case .alwaysHidden = name {
                hotkeyRecorder(forAction: .toggleAlwaysHiddenSection)
            }
        }
    }
}

// MARK: - MenuBarItemHotkeyList

/// Per-item hotkeys that open an item's menu. Bindings for apps that are not
/// running stay listed so they can be cleared. A button opens the list (ButtonDisclosure): in this grouped Form a
/// DisclosureGroup's triangle ignored VoiceOver's and a script's press, so the list couldn't be opened that way.
private struct MenuBarItemHotkeyList: View {
    let menuBarManager: MenuBarManager
    let itemManager: MenuBarItemManager
    let imageCache: MenuBarItemImageCache

    @State private var isExpanded = false
    @State private var rows: [Row] = []

    var body: some View {
        ButtonDisclosure(
            isExpanded: $isExpanded,
            hint: Text("Lists each menu bar item with a shortcut that opens its menu")
        ) {
            Text("Open menu bar items")
                .settingsSearchAnchor("hotkeys.openMenuBarItems")
        } content: {
            if rows.isEmpty {
                Text("No menu bar items available")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, ThawSpacing.compact)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                    ForEach(rows, id: \.id) { row in
                        GridRow {
                            iconView(for: row)
                                .gridColumnAlignment(.center)
                            Text(row.name)
                                .lineLimit(1)
                                // Keep the spacer column from truncating it.
                                .fixedSize(horizontal: true, vertical: false)
                                .foregroundStyle(row.item != nil ? .primary : .secondary)
                            Text(row.bundle)
                                .font(ThawType.detail)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            // Absorbs the slack, pushing the recorder to the trailing edge.
                            Color.clear
                                .frame(maxWidth: .infinity, maxHeight: 1)
                            HotkeyRecorder(hotkey: row.hotkey) {
                                EmptyView()
                            }
                        }
                    }
                }
                .padding(.top, ThawSpacing.compact)
            }
        }
        // The image cache runs live capture only while the list is expanded.
        .onChange(of: isExpanded, initial: true) { _, expanded in
            imageCache.isItemHotkeyListExpanded = expanded
            rebuildRows()
        }
        .onChange(of: itemManager.itemCache) { rebuildRows() }
        // An unlock, a relock or a move behind a lock changes which rows may be named (06#1).
        .onChange(of: menuBarManager.revealGate.screeningRevision) { rebuildRows() }
        .onChange(of: menuBarManager.itemHotkeys) { rebuildRows() }
        .onDisappear {
            imageCache.isItemHotkeyListExpanded = false
        }
        .task(id: isExpanded) {
            // Hidden sections are captured only on request, so prewarm them.
            guard isExpanded else { return }
            await imageCache.captureForItemHotkeyList()
        }
    }

    @ViewBuilder
    private func iconView(for row: Row) -> some View {
        if let capture = row.item.flatMap({ imageCache.capturesByTag[$0.tag] }) {
            // Captured size, not a square that would distort wide items.
            Image(decorative: capture.cgImage, scale: capture.scale)
        } else {
            // Absent items have no capture.
            Image(systemName: "questionmark.square.dashed")
                .resizable()
                .scaledToFit()
                .frame(height: 18)
                .foregroundStyle(.secondary)
        }
    }

    private struct Row {
        let id: String
        let name: String
        let bundle: String
        let item: MenuBarItem?
        let hotkey: Hotkey
    }

    private func makeRows() -> [Row] {
        var rows: [Row] = []
        var seen = Set<String>()

        // By section, reversed so the rightmost item (the clock) comes first.
        for section in MenuBarSection.Name.allCases {
            for item in itemManager.managedItems(for: section).reversed()
                where !item.isControlItem && item.sourcePID != nil
            {
                let id = item.uniqueIdentifier
                guard let hotkey = menuBarManager.itemHotkeys[id], seen.insert(id).inserted else {
                    continue
                }
                rows.append(Row(
                    id: id,
                    name: item.displayName,
                    bundle: item.tag.namespace.description,
                    item: item,
                    hotkey: hotkey
                ))
            }
        }

        // Bound items whose app is not running, sorted for a stable order.
        let customNames = Defaults.dictionary(forKey: .menuBarItemCustomNames) as? [String: String] ?? [:]
        let absent = menuBarManager.itemHotkeys
            .filter { id, hotkey in hotkey.keyCombination != nil && !seen.contains(id) }
            .map { (id: $0.key, hotkey: $0.value, name: HotkeyOwnerNames.lastKnownName(for: $0.key, customNames: customNames)) }
            .sorted { lhs, rhs in
                if lhs.name != rhs.name {
                    return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
                }
                return lhs.id < rhs.id
            }
        for entry in absent {
            rows.append(Row(
                id: entry.id,
                name: entry.name,
                bundle: bundle(forIdentifier: entry.id),
                item: nil,
                hotkey: entry.hotkey
            ))
        }

        return rows
    }

    /// A locked section's items aren't named, bound items of quit apps included (MB-SEC-056).
    private func rebuildRows() {
        rows = makeRows().filter { !menuBarManager.revealGate.isScreened($0.id) }
    }

    /// The bundle (namespace) component of an item identifier.
    private func bundle(forIdentifier identifier: String) -> String {
        MenuBarItemTag.persistentIdentifierParts(identifier)?.namespace ?? identifier
    }
}

@MainActor
enum ShortcutsTab: CaseIterable, @MainActor ThawTab {
    case visibility
    case menuBarItems
    case layout
    case thawBar
    case profiles

    /// The tabs the page shows. Profiles has one only while Profiles is on, since
    /// its shortcuts aren't listened for while it is off, and once a profile is saved.
    static func offered(hasProfiles: Bool, profilesOn: Bool) -> [ShortcutsTab] {
        allCases.filter { $0 != .profiles || (hasProfiles && profilesOn) }
    }

    /// The tab holding a search result's section.
    init?(section: String) {
        switch section {
        case "Visibility": self = .visibility
        case "Menu bar items": self = .menuBarItems
        case "Layout": self = .layout
        case "Rebrab Bar": self = .thawBar
        default: return nil
        }
    }

    var title: LocalizedStringResource {
        switch self {
        case .visibility: SettingsNavigationIdentifier.visibility.localized
        case .menuBarItems: "Menu Bar Items"
        case .layout: SettingsNavigationIdentifier.menuBarLayout.localized
        case .thawBar: SettingsNavigationIdentifier.thawBar.localized
        case .profiles: SettingsNavigationIdentifier.profiles.localized
        }
    }

    var systemImage: String {
        switch self {
        case .visibility: "eye"
        case .menuBarItems: "magnifyingglass"
        case .layout: "rectangle.3.group"
        case .thawBar: "menubar.dock.rectangle"
        case .profiles: "person.crop.rectangle.stack"
        }
    }
}
