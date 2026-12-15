//
//  ThawIconSymbolPicker.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// Picks an SF Symbol or an emoji as Rebrab's icon (MB-SEC-012): a grid of symbols, a field for any other symbol's
/// name, and a field for an emoji. pick is called with the chosen icon; the sheet closes after it.
struct ThawIconSymbolPicker: View {
    let pick: @MainActor (ControlItemImageSet) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var symbolName = ""
    @State private var emoji = ""

    private let columns = Array(repeating: GridItem(.fixed(32), spacing: ThawSpacing.tight), count: 9)

    var body: some View {
        VStack(alignment: .leading, spacing: ThawSpacing.base) {
            Text("Choose a symbol or an emoji")
                .font(.headline)
            LazyVGrid(columns: columns, spacing: ThawSpacing.tight) {
                ForEach(ControlItemImageSet.pickerSymbols, id: \.self) { name in
                    Button {
                        choose(ControlItemImageSet.pickedSymbol(name))
                    } label: {
                        Image(systemName: name)
                            .frame(width: 28, height: 24)
                    }
                    .buttonStyle(.borderless)
                    .help(Text(verbatim: name))
                    .accessibilityLabel(Text(verbatim: name))
                }
            }
            HStack(spacing: ThawSpacing.base) {
                TextField("Symbol name", text: $symbolName)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 200)
                    .onSubmit { chooseSymbolName() }
                Button("Use Symbol") { chooseSymbolName() }
                    .buttonStyle(.settingsGlass)
                    .disabled(ControlItemImageSet.pickedSymbol(symbolName) == nil)
            }
            .help("The name of any SF Symbol, as the SF Symbols app shows it")
            HStack(spacing: ThawSpacing.base) {
                TextField("Emoji", text: $emoji)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 200)
                    .onSubmit { chooseEmoji() }
                Button("Use Emoji") { chooseEmoji() }
                    .buttonStyle(.settingsGlass)
                    .disabled(!emoji.contains(where: \.isEmojiGlyph))
            }
            .help("The first emoji typed is used, in its own colors")
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .buttonStyle(.settingsGlass)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(ThawSpacing.inset)
        .frame(minWidth: 360)
    }

    private func chooseSymbolName() {
        choose(ControlItemImageSet.pickedSymbol(symbolName))
    }

    private func chooseEmoji() {
        choose(ControlItemImageSet.pickedEmoji(emoji))
    }

    private func choose(_ icon: ControlItemImageSet?) {
        guard let icon else { return }
        pick(icon)
        dismiss()
    }
}
