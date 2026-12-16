//
//  LayoutBarItemInspector.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel
import SwiftUI
import ThawUI

// MARK: - LayoutBarItemInspector

/// The item view holds the real icon's spotlight while the inspector is open, even after hover exit.
/// Properties live here; neighbor-affecting actions and group editing live in LayoutBarItemMenu.
struct LayoutBarItemInspector: View {
    private enum Metrics {
        static let width: CGFloat = 268
        static let glyphHeight: CGFloat = 22
        static let maxGlyphWidth: CGFloat = 96
    }

    /// Snapshot captured on open; the container freezes view updates while the popover is up.
    let item: MenuBarItem

    /// The section whose bar the item was clicked in.
    let section: MenuBarSection.Name

    /// The bar's Layout or preview host, whose own Unlock lets a rename of the item through (06#8, 06#1).
    let presentationID: UUID?

    /// Shared with LayoutBarItemMenu so position and group lookups agree.
    let orderedItems: [MenuBarItem]

    let appState: AppState

    let onRemoveSpacer: () -> Void

    /// Open the full item menu rather than flattening its submenus into this popover.
    let onShowAllActions: () -> Void

    /// Commit on submit and dismissal so clicking away does not lose a rename.
    @State private var draftName: String

    /// MenuBarItemAlertReveals has no observable projection; keep a local copy and write through.
    @State private var revealsOnIconChange: Bool

    @FocusState private var isNameFocused: Bool

    init(
        item: MenuBarItem,
        section: MenuBarSection.Name,
        presentationID: UUID? = nil,
        orderedItems: [MenuBarItem],
        appState: AppState,
        onRemoveSpacer: @escaping () -> Void = {},
        onShowAllActions: @escaping () -> Void
    ) {
        self.item = item
        self.section = section
        self.presentationID = presentationID
        self.orderedItems = orderedItems
        self.appState = appState
        self.onRemoveSpacer = onRemoveSpacer
        self.onShowAllActions = onShowAllActions
        _draftName = State(initialValue: item.customName ?? "")
        _revealsOnIconChange = State(
            initialValue: MenuBarItemAlertReveals.contains(item.tag.tagIdentifier)
        )
    }

    var body: some View {
        if let spacer = appState.spacerManager.spacer(for: item) {
            VStack(alignment: .leading, spacing: ThawSpacing.inset) {
                LayoutSpacerEditor(
                    spacer: spacer,
                    spacerManager: appState.spacerManager,
                    undoManager: appState.layoutUndo,
                    onRemove: onRemoveSpacer
                )
                Divider()
                Button("More Actions…", action: onShowAllActions)
            }
            .frame(width: 340)
            .padding(14)
        } else {
            itemEditor
        }
    }

    private var itemEditor: some View {
        VStack(alignment: .leading, spacing: ThawSpacing.inset) {
            header
            Divider()
            nameField
            Divider()
            facts
            if runsOutsideApplications {
                Text("macOS hides this app’s item while \(Constants.displayName) hides anything, because it runs from outside /Applications.")
                    .font(ThawType.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !siblings.isEmpty {
                Divider()
                sameApp
            }
            Divider()
            actions
        }
        .padding(14)
        .frame(width: Metrics.width)
        .onDisappear(perform: commitName)
    }

    // MARK: Header

    /// Match LayoutBarItemView's captured glyph and app-icon fallback.
    private var header: some View {
        HStack(spacing: 9) {
            if let glyph = glyphImage {
                // Already sized in points; resizable would lose the ideal size and stretch across the popover.
                Image(nsImage: glyph)
                    .frame(height: Metrics.glyphHeight)
            } else {
                Image(systemName: "menubar.rectangle")
                    .foregroundStyle(.secondary)
                    .frame(height: Metrics.glyphHeight)
            }

            VStack(alignment: .leading, spacing: 1) {
                // Memoize process resolution because rename keystrokes re-evaluate this body. A folder is named from its group.
                Text(GroupFolders.shownName(of: item, appState: appState) ?? MenuBarItemDisplayName.displayName(for: item))
                    .font(ThawType.heading)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let owner = ownerName {
                    Text(owner)
                        .font(ThawType.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 0)
        }
    }

    // MARK: Rename

    /// Share MenuBarItem.customName with search rename; its windowID-free keys survive restarts.
    /// MenuBarItemDisplayName reads custom names each call, so no cache invalidation is needed.
    private var nameField: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Name")
                .font(ThawType.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: ThawSpacing.compact) {
                TextField(item.autoDetectedName, text: $draftName)
                    .textFieldStyle(.roundedBorder)
                    .focused($isNameFocused)
                    .onSubmit(commitName)

                Button {
                    draftName = ""
                    commitName()
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .padding(ThawSpacing.tight)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .thawRowHover(in: Circle())
                .disabled(item.customName == nil && draftName.isEmpty)
                .help("Restore the name macOS reports for this item")
                .accessibilityLabel("Restore the name macOS reports for this item")
            }
        }
        .onAppear {
            // Focus the name field so renaming needs only a glyph click, typing, and Return.
            isNameFocused = true
        }
    }

    // MARK: Facts

    /// Show section, position, and width on the item; the strip alone cannot expose these layout costs.
    private var facts: some View {
        VStack(alignment: .leading, spacing: 5) {
            fact("Section", section.localizedName)
            if let position {
                fact("Position", "\(position) of \(orderedItems.count)")
            }
            fact("Width", "\(Int(item.bounds.width.rounded())) pt")
            if MenuBarModuleDirectoryProvider.current.governableMenuExtraTitle(forItemIdentifier: item.uniqueIdentifier) != nil {
                // Warn before changing the System Settings toggle, the only way macOS lets these modules hide.
                Text("Hiding this turns off its switch in System Settings \(Constants.menuArrow) Menu Bar. \(Constants.displayName) turns it back on when you move it to Visible or quit.")
                    .font(ThawType.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, ThawSpacing.tight)
            }
        }
    }

    /// Under Standard hiding, macOS hides the items of apps run from outside /Applications whenever anything is hidden
    /// (MB-SEC-025). Per-app hiding doesn't.
    private var runsOutsideApplications: Bool {
        !appState.settings.layout.enableNativeAppHiding && OutsideApplications.isAffected(item)
    }

    /// Every other item of this app and its section, so an app with several items is seen together (MB-LAY-015).
    private var sameApp: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Same app")
                .font(ThawType.caption)
                .foregroundStyle(.secondary)
            ForEach(siblings, id: \.item.uniqueIdentifier) { sibling in
                HStack(spacing: ThawSpacing.base) {
                    Text(verbatim: MenuBarItemDisplayName.displayName(for: sibling.item))
                        .font(ThawType.body)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    Text(sibling.section.localizedName)
                        .font(ThawType.caption)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func fact(_ label: LocalizedStringKey, _ value: String) -> some View {
        HStack(spacing: ThawSpacing.base) {
            Text(label)
                .font(ThawType.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Text(value)
                .font(ThawType.metric)
        }
    }

    // MARK: Actions

    /// Share the menu's alert-reveal setter; other actions remain in the full menu.
    private var actions: some View {
        VStack(alignment: .leading, spacing: ThawSpacing.base) {
            Toggle("Show when its icon changes", isOn: $revealsOnIconChange)
                .font(ThawType.body)
                .onChange(of: revealsOnIconChange) { _, isOn in
                    MenuBarItemAlertReveals.setEnabled(isOn, for: item.tag.tagIdentifier)
                }

            Divider()

            // Offset hover padding to keep the title aligned with the toggle.
            Button(action: onShowAllActions) {
                Text("All Actions…")
                    .padding(.horizontal, ThawSpacing.tight)
                    .padding(.vertical, ThawSpacing.hairline)
                    .contentShape(RoundedRectangle(cornerRadius: ThawRadius.control, style: .continuous))
            }
            .thawRowHover()
            .padding(.horizontal, -ThawSpacing.tight)
            .help("Show grouping and other actions for this item.")
        }
        .buttonStyle(.plain)
        .font(ThawType.body)
    }

    // MARK: Derived values

    /// Captures already have point sizes; fit large app-icon fallbacks to header height before rendering.
    private var glyphImage: NSImage? {
        if let capture = appState.imageCache.image(for: item.tag) {
            let size = CGSize(
                width: min(capture.pointSize.width, Metrics.maxGlyphWidth),
                height: capture.pointSize.height
            )
            return NSImage(cgImage: capture.cgImage, size: size)
        }
        guard let icon = OverflowFallbackIcon.preferredImage(for: item, appState: appState) else {
            return nil
        }
        let fitted = icon.copy() as? NSImage ?? icon
        fitted.size = CGSize(width: Metrics.glyphHeight, height: Metrics.glyphHeight)
        return fitted
    }

    /// Share launcher subtitles, suppressing owner names that repeat the item name.
    private var ownerName: String? {
        MenuBarItemDisplayName.subtitle(for: item)
    }

    private var siblings: [LayoutAppSiblings.Sibling] {
        LayoutAppSiblings.listed(for: item, in: appState)
    }

    private var position: Int? {
        orderedItems.firstIndex { $0.tag == item.tag }.map { $0 + 1 }
    }

    private func commitName() {
        let trimmed = draftName.trimmingCharacters(in: .whitespaces)
        // Empty or whitespace-only names remove the entry, matching the revert button.
        LayoutEditUndo.rename(item, to: trimmed.isEmpty ? nil : trimmed, in: presentationID, gate: appState.menuBarManager.revealGate, undoManager: appState.layoutUndo)
    }
}
