//
//  MenuBarSearchFooter.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel
import NotchCoreUI
import SwiftUI
import ThawUI

/// The shortcut bar under the list, when it is on, and the refusal notice
/// either way: a refused move from search has nowhere else to show.
struct MenuBarSearchFooter: View {
    @Environment(AppState.self) private var appState
    @Environment(MenuBarSearchModel.self) private var model
    @AppStorage(Defaults.Key.rememberSearchQuery.rawValue) private var rememberSearchQuery = Defaults.DefaultValue.rememberSearchQuery
    @AppStorage(Defaults.Key.showSearchShortcutBar.rawValue) private var showsShortcutBar = Defaults.DefaultValue.showSearchShortcutBar

    let panel: MenuBarSearchPanel

    var body: some View {
        VStack(spacing: 0) {
            // Shows only while a move from search was refused.
            LayoutRefusalNotice()
                .padding(.horizontal, ThawSpacing.inset)
            if model.notchScopes.requiresExplicitSearch {
                if let clipboard = model.notchScopes.clipboardProvider, panel.canRunCommands {
                    clipboardBar(clipboard)
                } else if let provider = model.notchScopes.explicitProvider, panel.canRunCommands {
                    PanelBottomBar {
                        if model.notchScopes.actionFailed {
                            Label("Couldn’t copy. Search again to refresh the results.", systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                        } else {
                            Text("Searches here are never remembered.")
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Button("Search") { panel.submitNotchSearch() }
                            .disabled(model.notchScopes.isSearching)
                        if let selection = model.selection {
                            Button {
                                panel.performExplicitAction(for: selection)
                            } label: {
                                Text(verbatim: provider.actionTitle)
                            }
                            .accessibilityHint(Text(verbatim: provider.actionHint))
                        }
                    }
                }
            } else if showsShortcutBar {
                PanelBottomBar {
                    actionRow
                }
            }
        }
    }

    private func clipboardBar(_ provider: any NotchClipboardSearchProvider) -> some View {
        PanelBottomBar {
            if model.notchScopes.actionFailed {
                Label("Couldn’t complete that action. Search again to refresh the results.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else if model.notchScopes.pasteTask != nil {
                ProgressView().controlSize(.small)
                Text("Preparing to paste…")
            } else if model.selection == nil {
                Text("Searches here are never remembered.")
                    .foregroundStyle(.secondary)
            } else if panel.activationState.pasteTarget == nil {
                Text("No previous app")
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Search") { panel.submitNotchSearch() }
                .disabled(model.notchScopes.isSearching)
            if !model.notchScopes.actionFailed, model.notchScopes.pasteTask == nil,
               let selection = model.selection, let result = panel.clipboardResult(for: selection) {
                clipboardButtons(for: selection, pinned: provider.isPinned(result))
            }
        }
        .disabled(model.notchScopes.pasteTask != nil)
    }

    @ViewBuilder
    private func clipboardButtons(for row: MenuBarSearchModel.ItemID, pinned: Bool) -> some View {
        ShortcutHintButton(title: pinned ? String(localized: "Unpin") : String(localized: "Pin")) {
            panel.editClipboardResult(for: row, change: .togglePin)
        } hint: {
            KeyCapView(text: "⌘")
            KeyCapView(text: "P")
        }
        Button(role: .destructive) {
            panel.editClipboardResult(for: row, change: .delete)
        } label: {
            Image(systemName: "trash")
        }
        .accessibilityLabel("Delete item")
        .help("Delete this copy from history (⇧⌘⌫)")
        ShortcutHintButton(title: String(localized: "Copy")) {
            panel.performExplicitAction(for: row)
        } hint: {
            KeyCapView(text: "⌘")
            KeyCapView(systemImage: "return")
        }
        .accessibilityHint("Copies the selected item without pasting it")
        ShortcutHintButton(title: String(localized: "Paste")) {
            panel.pasteClipboardResult(for: row)
        } hint: {
            KeyCapView(systemImage: "return")
        }
        .help("Paste into the previous app, then restore the clipboard if it hasn’t changed.")
        .disabled(panel.activationState.pasteTarget == nil)
    }

    @ViewBuilder
    private var actionRow: some View {
        Button {
            panel.close()
            appState.activate(withPolicy: appState.userWindowActivationPolicy)
            appState.openWindow(.settings)
        } label: {
            Image(systemName: "gearshape")
                .resizable()
                .scaledToFit()
                .foregroundStyle(.secondary)
                .padding(ThawSpacing.hairline)
        }
        .help("Open Settings")
        .accessibilityLabel("Open Settings")

        Toggle("Remember last search", isOn: $rememberSearchQuery)
            .toggleStyle(.switch)
            .controlSize(.mini)
            .fixedSize()

        Spacer(minLength: 0)

        if panel.listCover == nil { resultActions }
    }

    @ViewBuilder
    private var resultActions: some View {
        if model.renameSession == nil, model.canJumpBetweenSections {
            ShortcutHintButton(title: String(localized: "Next Section")) {
                panel.jumpToNextSection()
            } hint: {
                KeyCapView(text: "⇥")
            }
            .help("Tab moves to the next section, Shift-Tab to the previous one.")
        }
        if let item = model.selectedResult?.item {
            if model.renameSession == nil {
                browsingButtons(for: item)
            } else {
                renamingButtons
            }
        } else if let command = model.selectedResult?.command {
            commandButtons(for: command)
        }
    }

    /// A button can outlive the query or selection it described. Never redirect a press
    /// to the new row that took its place.
    private func selectedRow(_ id: MenuBarSearchModel.ItemID) -> MenuBarSearchResult? {
        guard model.selection == id else { return nil }
        return panel.currentRow(for: id)
    }

    @ViewBuilder
    private func browsingButtons(for item: MenuBarItem) -> some View {
        ShortcutHintButton(title: String(localized: "Rename…")) {
            guard selectedRow(.init(item)) != nil else { return }
            panel.beginRenamingSelection()
        } hint: {
            KeyCapView(text: "⌘")
            KeyCapView(text: "E")
        }
        ShortcutHintButton(title: String(localized: "Actions…")) {
            guard selectedRow(.init(item)) != nil else { return }
            panel.presentItemActions()
        } hint: {
            KeyCapView(text: "⌘")
            KeyCapView(text: "K")
        }
        .help("Rename, group or move the item. ⌘1, ⌘2 and ⌘3 move it to Visible, Hidden or Always Hidden.")
        // The actions menu hangs off this button, so an AppKit anchor sits
        // behind it and takes its frame.
        .background { ItemActionsMenuAnchor(panel: panel) }
        ShortcutHintButton(
            title: model.returnActivation.footerTitle(itemIsInTheBar: isEffectivelyVisible(item))
        ) {
            guard let row = selectedRow(.init(item)) else { return }
            panel.activate(row, as: model.returnActivation)
        } hint: {
            // The modifier held shows beside Return: the key does what the button says.
            if !model.returnActivation.modifierGlyph.isEmpty {
                KeyCapView(text: model.returnActivation.modifierGlyph)
            }
            KeyCapView(systemImage: "return")
        }
        .help(SearchActivation.returnKeyHelp)
        .accessibilityHint(SearchActivation.returnKeyHelp)
    }

    /// A command row has no rename, move or actions menu: Return does the one thing it names.
    private func commandButtons(for command: SearchCommand) -> some View {
        ShortcutHintButton(title: command.returnTitle) {
            guard let row = selectedRow(.command(command.id)) else { return }
            panel.activate(row)
        } hint: {
            KeyCapView(systemImage: "return")
        }
        .accessibilityHint(command.accessibilityHint)
    }

    @ViewBuilder
    private var renamingButtons: some View {
        ShortcutHintButton(title: String(localized: "Cancel")) {
            model.renameSession = nil
        } hint: {
            KeyCapView(text: "⎋", font: ThawType.detail)
        }
        .keyboardShortcut(.cancelAction)
        ShortcutHintButton(title: String(localized: "Rename")) {
            panel.commitRename()
        } hint: {
            KeyCapView(systemImage: "return")
        }
        .keyboardShortcut(.defaultAction)
    }

    /// "Click Item" or "Show Item", mirroring MenuBarItemManager.clickConcealedItem.
    /// The window list can't tell: macOS 27 items have synthetic window IDs.
    private func isEffectivelyVisible(_ item: MenuBarItem) -> Bool {
        let controller = appState.menuBarManager.sectionController
        guard controller.section(for: item) == .visible else {
            return false
        }
        // A visible-authored item can still be concealed by the automatic
        // overflow assertion, which the menu bar overlay also drives.
        return !controller.isEffectivelyConcealed(item)
    }
}

/// The AppKit view the actions menu pops up from, behind the Actions button or
/// under the field. A view needs no frame conversion, which can misplace the menu.
struct ItemActionsMenuAnchor: NSViewRepresentable {
    let panel: MenuBarSearchPanel

    func makeNSView(context _: Context) -> NSView {
        let view = NSView()
        panel.itemActionsAnchor = view
        return view
    }

    func updateNSView(_ nsView: NSView, context _: Context) {
        // Re-registered on each update: the bar rebuilds this view as the
        // selection comes and goes.
        panel.itemActionsAnchor = nsView
    }
}
