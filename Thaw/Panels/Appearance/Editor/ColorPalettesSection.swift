//
//  ColorPalettesSection.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import ThawUI

/// A saved color drawn as a rounded square with a faint edge, for the swatch a palette's menu shows.
enum ColorSwatchImage {
    static func make(_ color: SavedColor, side: CGFloat = 28) -> NSImage {
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
            (NSColor(cgColor: color.cgColor) ?? .clear).setFill()
            path.fill()
            NSColor.labelColor.withAlphaComponent(0.25).setStroke()
            path.lineWidth = 1
            path.stroke()
            return true
        }
        image.isTemplate = false
        return image
    }
}

/// Where a saved color can be put to use in the look being edited.
enum SavedColorTarget {
    case shapeFill
    case background
}

/// Saved colors grouped in named palettes. Each color copies out as hex, CSS, NSColor, UIColor
/// or a SwiftUI Color, and can be used as the shape fill or background color.
struct ColorPalettesSection: View {
    @Binding var palettes: [ColorPalette]
    /// Whether a shape exists to take a shape fill.
    let canFillShape: Bool
    let use: (SavedColor, SavedColorTarget) -> Void

    var body: some View {
        ThawSection {
            Text("Color palettes")
        } content: {
            ForEach($palettes) { $palette in
                PaletteRow(
                    palette: $palette,
                    canFillShape: canFillShape,
                    use: use,
                    delete: { palettes.removePalette(palette.id) }
                )
            }
            Button("Add Palette") {
                palettes.addPalette()
            }
            .disabled(palettes.count >= [ColorPalette].maximumPalettes)
            .buttonStyle(.settingsGlass)
            .settingsSearchAnchor("appearance.colorPalettes")
        } footer: {
            Text("Save colors you like, then copy them as code or use them in a fill.")
        }
    }
}

private struct PaletteRow: View {
    @Binding var palette: ColorPalette
    let canFillShape: Bool
    let use: (SavedColor, SavedColorTarget) -> Void
    let delete: () -> Void

    @State private var draft = Color.accentColor
    @State private var nameDraft: String
    @State private var isDeleteConfirmationPresented = false
    @FocusState private var isNameFocused: Bool

    init(
        palette: Binding<ColorPalette>,
        canFillShape: Bool,
        use: @escaping (SavedColor, SavedColorTarget) -> Void,
        delete: @escaping () -> Void
    ) {
        _palette = palette
        self.canFillShape = canFillShape
        self.use = use
        self.delete = delete
        _nameDraft = State(initialValue: palette.wrappedValue.name)
    }

    /// Commits the typed name through rename, which trims it and keeps the old name when it is blank.
    private func commitName() {
        var palettes = [palette]
        palettes.rename(palette.id, to: nameDraft)
        palette = palettes[0]
        nameDraft = palette.name
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ThawSpacing.base) {
            HStack(spacing: ThawSpacing.base) {
                TextField("Palette name", text: $nameDraft)
                    .textFieldStyle(.plain)
                    .focused($isNameFocused)
                    .onSubmit(commitName)
                    .onChange(of: isNameFocused) { _, isFocused in
                        if !isFocused { commitName() }
                    }
                    .font(ThawType.body.weight(.semibold))
                    .accessibilityLabel("Palette name")
                Spacer()
                ColorPicker("New color for \(palette.name)", selection: $draft, supportsOpacity: true)
                    .labelsHidden()
                Button("Save Color") {
                    guard let color = SavedColor(NSColor(draft).cgColor) else { return }
                    var palettes = [palette]
                    palettes.add(color, toPalette: palette.id)
                    palette = palettes[0]
                }
                .disabled(palette.colors.count >= [ColorPalette].maximumColorsPerPalette)
                .accessibilityLabel("Save color to \(palette.name)")
                Button("Delete Palette", systemImage: "trash", role: .destructive) {
                    isDeleteConfirmationPresented = true
                }
                .labelStyle(.iconOnly)
                    .accessibilityLabel("Delete palette \(palette.name)")
            }
            if palette.colors.isEmpty {
                Text("Empty. Pick a color and choose Save Color.")
                    .foregroundStyle(ThawInk.supporting)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 28), spacing: ThawSpacing.base)], alignment: .leading, spacing: ThawSpacing.base) {
                    ForEach(palette.colors) { color in
                        swatch(color)
                    }
                }
            }
        }
        .buttonStyle(.settingsGlass)
        .confirmationDialog("Delete “\(palette.name)”?", isPresented: $isDeleteConfirmationPresented) {
            Button("Delete Palette", role: .destructive, action: delete)
            Button("Cancel", role: .cancel) { /* The dialog dismisses itself; cancelling needs no other work. */ }
        } message: {
            Text("The palette and its \(palette.colors.count) saved colors are removed. This can’t be undone.")
        }
    }

    private func swatch(_ color: SavedColor) -> some View {
        Menu {
            ForEach(ColorExportFormat.allCases) { format in
                Button(format.menuTitle) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(format.string(for: color), forType: .string)
                }
            }
            Divider()
            if canFillShape {
                Button("Use as Shape Fill") { use(color, .shapeFill) }
            }
            Button("Use as Background") { use(color, .background) }
            Divider()
            Button("Remove Color", role: .destructive) {
                var palettes = [palette]
                palettes.remove(colorID: color.id, fromPalette: palette.id)
                palette = palettes[0]
            }
        } label: {
            // A borderless menu draws its label as a menu button title and image, so a SwiftUI shape there
            // drew nothing and left the row blank; an image of the swatch shows.
            Image(nsImage: ColorSwatchImage.make(color))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(ColorExportFormat.hex(color))
        .accessibilityLabel("Color \(ColorExportFormat.hex(color))")
        .accessibilityHint("Opens a menu to copy this color or use it in the look")
    }
}
