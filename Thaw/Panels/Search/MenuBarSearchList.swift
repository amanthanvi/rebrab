//
//  MenuBarSearchList.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel
import SwiftUI
import ThawUI

/// The results in ThawUI's launcher list. The keys stay with the panel; a
/// click selects, a double click opens.
struct MenuBarSearchList: View {
    @Environment(MenuBarSearchModel.self) private var model
    let panel: MenuBarSearchPanel

    var body: some View {
        let results = model.results
        LauncherResultList(
            rows: results,
            selection: model.selectedIndex ?? -1,
            section: \.section,
            select: { panel.selectRow(results[$0].id) },
            activate: { index in
                if let row = panel.currentRow(for: results[index].id) { panel.activate(row) }
            },
            rowContent: { result, selected in
                MenuBarSearchRow(result: result, selected: selected)
            }
        )
    }
}

/// An item or command in the launcher. A rename puts a field in the name's place.
private struct MenuBarSearchRow: View {
    @Environment(MenuBarSearchModel.self) private var model
    /// Optional, as elsewhere in the panel's tests, which may host a row without the app.
    @Environment(AppState.self) private var appState: AppState?
    /// Grows with Larger Text, as the row's text does.
    @ScaledMetric(relativeTo: .body) private var rowHeight = PanelRow.height

    let result: MenuBarSearchResult
    let selected: Bool

    var body: some View {
        if let command = result.command {
            commandRow(command)
        } else if let item = result.item, appState?.menuBarManager.revealGate.isScreened(item.uniqueIdentifier) != true {
            // A row the list still holds for an item behind a lock now draws nothing until the list is read again (06#3).
            itemRow(item)
        }
    }

    /// Highlight a literal match in the original spelling. Folding can change a string's
    /// length, so an index from the ranking text can't be reused here.
    private func matchedLabel(_ title: String) -> some View {
        var label = AttributedString(title)
        let query = model.trimmedQuery
        if !query.isEmpty, let range = label.range(of: query, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) {
            label[range].inlinePresentationIntent = .stronglyEmphasized
        }
        return Text(label).lineLimit(1)
    }

    /// A profile, action or app: its icon, name and tag.
    private func commandRow(_ command: SearchCommand) -> some View {
        HStack(spacing: PanelRow.iconSpacing) {
            SearchCommandIcon(command: command)
            matchedLabel(command.title)
                .font(ThawType.body)
                .layoutPriority(1)
            Spacer(minLength: 0)
            if let subtitle = command.subtitle {
                Text(verbatim: subtitle)
                    .font(ThawType.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, PanelRow.inset)
        .frame(minHeight: rowHeight)
        .modifier(SearchRowBackground(selected: selected))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: MenuBarSearchAnnouncement.row(result)))
        .accessibilityHint(Text(verbatim: hint(for: command)))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private func hint(for command: SearchCommand) -> String {
        if model.notchScopes.clipboardProvider != nil {
            return String(localized: "Return pastes into the previous app. Command-Return copies, Command-P toggles the pin and Shift-Command-Delete removes this item.")
        }
        if model.notchScopes.requiresExplicitSearch {
            return String(localized: "Selects the result. Use the button below the list to copy it.")
        }
        return command.accessibilityHint
    }

    private func itemRow(_ item: MenuBarItem) -> some View {
        let isRenaming = model.renameSession?.targets(item) == true
        // PaletteRow's measures, with an image slot that widens for an item
        // as wide as the clock instead of squeezing it into a square.
        return HStack(spacing: PanelRow.iconSpacing) {
            MenuBarItemRowImage(item: item)
            if isRenaming {
                MenuBarItemRenameField(item: item)
                    .font(ThawType.body)
            } else {
                matchedLabel(result.title)
                    .font(ThawType.body)
                    .layoutPriority(1)
                if let owner = result.ownerName {
                    matchedLabel(owner)
                        .font(ThawType.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if !isRenaming, let location = result.location {
                Text(verbatim: location)
                    .font(ThawType.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .padding(.horizontal, PanelRow.inset)
        .frame(minHeight: rowHeight)
        .modifier(SearchRowBackground(selected: selected))
        .accessibilityElement(children: isRenaming ? .contain : .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// The icon a command row shows: the app's own, or a symbol sized like an item's picture.
private struct SearchCommandIcon: View {
    @ScaledMetric(relativeTo: .body) private var iconBox = PanelRow.iconBox
    let command: SearchCommand

    var body: some View {
        Group {
            if case let .openApp(url) = command.kind {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: command.symbol)
                    .resizable()
                    .scaledToFit()
                    .padding(3)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 20, height: 20)
        .frame(minWidth: iconBox, minHeight: iconBox)
        .accessibilityHidden(true)
    }
}

// MARK: - Rename field

/// The field a row shows in place of its name while renaming: Return saves, Escape cancels.
private struct MenuBarItemRenameField: View {
    @Environment(\.menuBarSearchPanel) private var panel
    @Environment(MenuBarSearchModel.self) private var model
    @FocusState private var isEditing: Bool

    let item: MenuBarItem

    var body: some View {
        TextField(item.autoDetectedName, text: renameDraft)
            .textFieldStyle(.plain)
            .foregroundStyle(.primary)
            .focused($isEditing)
            .textContentType(.none)
            .autocorrectionDisabled(true)
            .onSubmit {
                panel?.commitRename()
            }
            .onExitCommand {
                model.renameSession = nil
            }
            .onAppear {
                isEditing = true
            }
            .onDisappear {
                isEditing = false
            }
    }

    /// Binding into the draft of the active rename. Writes that arrive after
    /// the session has ended are dropped.
    private var renameDraft: Binding<String> {
        Binding(
            get: { model.renameSession?.draft ?? "" },
            set: { model.renameSession?.draft = $0 }
        )
    }
}
