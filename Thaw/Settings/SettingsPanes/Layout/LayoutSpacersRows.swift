//
//  LayoutSpacersRows.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel
import SwiftUI
import ThawUI

struct LayoutSpacersRows: View {
    @Environment(AppState.self) private var appState
    @Environment(\.revealLockPresentationID) private var presentationID
    let spacerManager: MenuBarSpacerManager
    let undoManager: UndoManager

    var body: some View {
        if let failure = spacerManager.lastPersistenceFailure {
            SettingsWarningPill(
                title: "Check saved spacers",
                message: "\(failure)",
                systemImage: "exclamationmark.triangle.fill",
                tint: .orange
            )
        }

        ForEach(spacerManager.spacers) { spacer in
            if !appState.menuBarManager.revealGate.isScreened(spacer.identifier, for: presentationID) {
                LayoutSpacerEditor(spacer: spacer, spacerManager: spacerManager, undoManager: undoManager)
                    .id(MenuBarSpacer.rowID(spacer.id))
            }
        }

        Button("Add Spacer") {
            LayoutNewSpacer.addToVisible(appState: appState, presentationID: presentationID, undoManager: undoManager)
        }
        .buttonStyle(.settingsGlass)
        .disabled(!spacerManager.canEdit)
        .annotation(
            "Inserts a spacer in Visible.",
            more: "Drag Add Spacer below the bars to place a gap in any section. Click a spacer to edit it."
        )
    }
}

/// The popover and the row use the same live editor and the same undo steps.
struct LayoutSpacerEditor: View {
    let spacer: MenuBarSpacer
    let spacerManager: MenuBarSpacerManager
    let undoManager: UndoManager
    var onRemove: () -> Void = {}

    var body: some View {
        LabeledContent {
            HStack(spacing: ThawSpacing.inset) {
                ColorPicker(
                    "Spacer color",
                    selection: Binding(
                        get: { spacer.color.map { Color(cgColor: $0.cgColor) } ?? .clear },
                        set: { newColor in
                            spacerManager.setColor(NSColor(newColor).cgColor, for: spacer.id, undoManager: undoManager)
                        }
                    ),
                    supportsOpacity: true
                )
                .labelsHidden()
                .help("Fill the spacer with a color. Fully transparent renders as an empty gap.")
                ThawSlider(
                    value: Binding(get: { Double(spacer.width) }, set: { spacerManager.setWidth(CGFloat($0), for: spacer.id, undoManager: undoManager) }),
                    in: Double(MenuBarSpacer.minWidth) ... Double(MenuBarSpacer.maxWidth),
                    step: 4
                ) {
                    Text(verbatim: "\(Int(spacer.width)) pt")
                        .monospacedDigit()
                }
                Button {
                    spacerManager.removeSpacer(id: spacer.id, undoManager: undoManager)
                    onRemove()
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.plain)
                .help("Remove this spacer")
                .accessibilityLabel("Remove this spacer")
            }
        } label: {
            VStack(alignment: .leading) {
                Text("Spacer")
                if let controller = spacerManager.controller {
                    Text(controller.authoredSection(for: spacer.identifier).localized)
                        .font(ThawType.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        LayoutSpacerContentRow(spacer: spacer, spacerManager: spacerManager, undoManager: undoManager)
    }
}

/// What one spacer shows (GRP-009): nothing, a line, text or an emoji, or an SF Symbol by name.
struct LayoutSpacerContentRow: View {
    let spacer: MenuBarSpacer
    let spacerManager: MenuBarSpacerManager
    let undoManager: UndoManager
    // Keep the space before a second word while typing. The stored label still trims its ends.
    @State private var draft: MenuBarSpacerContent?

    private var editing: MenuBarSpacerContent? {
        guard let draft, draft.normalized == spacer.content else { return spacer.content }
        return draft
    }

    var body: some View {
        LabeledContent {
            HStack(spacing: ThawSpacing.inset) {
                ThawPicker("Shows", selection: Binding(get: { LayoutSpacerContentKind(spacer.content) }, set: { set($0.content(keeping: spacer.content)) })) {
                    ForEach(LayoutSpacerContentKind.allCases, id: \.self) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                .labelsHidden()
                .fixedSize()
                switch editing {
                case let .text(text):
                    TextField("Text or emoji", text: Binding(get: { text }, set: { set(.text(String($0.prefix(MenuBarSpacerContent.maximumTextLength)))) }))
                        .frame(maxWidth: 160)
                case let .symbol(name):
                    TextField("Symbol name", text: Binding(get: { name }, set: { set(.symbol($0)) }))
                        .frame(maxWidth: 160)
                    if !name.isEmpty, MenuBarSpacerContent.symbolImage(named: name) == nil {
                        Text("No SF Symbol by that name")
                            .foregroundStyle(.secondary)
                    }
                case .divider, nil:
                    EmptyView()
                }
            }
        } label: {
            Text("Shows")
        }
        .help("A line, text or an emoji, or an SF Symbol on the spacer. It widens to fit what it shows.")
    }

    private func set(_ content: MenuBarSpacerContent?) {
        draft = content
        spacerManager.setContent(content, for: spacer.id, undoManager: undoManager)
    }
}

/// The content picker's choices.
enum LayoutSpacerContentKind: CaseIterable, Hashable {
    case blank, divider, text, symbol

    init(_ content: MenuBarSpacerContent?) {
        self = switch content {
        case nil: .blank
        case .divider: .divider
        case .text: .text
        case .symbol: .symbol
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .blank: "Nothing"
        case .divider: "Line"
        case .text: "Text"
        case .symbol: "Symbol"
        }
    }

    /// The content for this choice, keeping what the spacer already shows when it's the same kind.
    func content(keeping current: MenuBarSpacerContent?) -> MenuBarSpacerContent? {
        guard Self(current) != self else { return current }
        return switch self {
        case .blank: nil
        case .divider: .divider
        case .text: .text("")
        case .symbol: .symbol("star")
        }
    }
}
