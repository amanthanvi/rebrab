//
//  GroupFolderIconRow.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import ThawUI

/// A folder group's icon: a symbol, a short text or emoji, or a picture from a file (GRP-003), and its color. A
/// picture wins over text, and text over the symbol. No color draws it in the menu bar's own ink, like every other item.
struct GroupFolderIconRow: View {
    let groupID: UUID
    let folders: GroupFolders

    @State private var isImporting = false
    @State private var importError: LocalizedErrorWrapper?

    private var style: GroupFolders.Style {
        folders.style(for: groupID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ThawSpacing.tight) {
            HStack(spacing: ThawSpacing.base) {
                Text("Folder icon")
                    .font(ThawType.detail)
                    .foregroundStyle(.secondary)
                if let image = GroupFolders.iconImage(for: style, in: folders.iconDirectory) {
                    Image(nsImage: image)
                        .renderingMode(image.isTemplate ? .template : .original)
                        .frame(minWidth: 20)
                        .accessibilityHidden(true)
                }
                symbolPicker
                colorControls
                Spacer()
            }
            HStack(spacing: ThawSpacing.base) {
                TextField("Text or emoji", text: textBinding)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 140)
                    .help("Up to 3 characters, or 2 emoji, shown instead of the symbol")
                Button("Choose Image…") { isImporting = true }
                    .buttonStyle(.settingsGlass)
                    .help("Shown instead of the text or symbol. Rebrab keeps its own small copy.")
                if style.imageName != nil {
                    Button("Remove Image") { update { $0.imageName = nil } }
                        .buttonStyle(.settingsGlass)
                }
                Spacer()
            }
        }
        .padding(.leading, ThawSpacing.inset)
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.image]) { result in
            guard folders.canWrite else { return }
            do {
                let url = try result.get()
                let didAccess = url.startAccessingSecurityScopedResource()
                defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
                try folders.importImage(from: url, for: groupID)
            } catch {
                importError = LocalizedErrorWrapper(error)
            }
        }
        .errorAlert($importError)
    }

    private var symbolPicker: some View {
        Picker("Folder icon", selection: Binding(get: { style.symbol }, set: { symbol in update { $0.symbol = symbol } })) {
            ForEach(GroupFolders.Style.symbols, id: \.self) { symbol in
                Label {
                    Text(verbatim: symbol)
                } icon: {
                    Image(systemName: symbol)
                }
                .labelStyle(.iconOnly)
                .tag(symbol)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize()
    }

    @ViewBuilder
    private var colorControls: some View {
        Toggle("Color", isOn: Binding(get: { style.color != nil }, set: { isOn in update { $0.color = isOn ? .systemBlue : nil } }))
        if let color = style.color {
            ColorPicker(
                "Folder color",
                selection: Binding(get: { Color(nsColor: color) }, set: { newColor in update { $0.color = NSColor(newColor) } }),
                supportsOpacity: false
            )
            .labelsHidden()
        }
    }

    /// Saves the text as it's typed, cleaned and capped (Style.folderText); an empty field goes back to the symbol.
    private var textBinding: Binding<String> {
        Binding(get: { style.text ?? "" }, set: { typed in update { $0.text = GroupFolders.Style.folderText(typed) } })
    }

    private func update(_ change: (inout GroupFolders.Style) -> Void) {
        var updated = style
        change(&updated)
        folders.setStyle(updated, for: groupID)
    }
}
