//
//  AppearanceFillEditor.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

// MARK: - Appearance Fill Editor

nonisolated enum AppearanceFillKind: ThawTab {
    case background
    case shapeFill

    var title: LocalizedStringResource {
        switch self {
        case .shapeFill: "Inside the Shape"
        case .background: "Behind the Shape"
        }
    }

    var systemImage: String {
        switch self {
        case .shapeFill: "capsule.inset.filled"
        case .background: "rectangle.inset.filled"
        }
    }

    /// The fill a search result opens.
    init?(_ disclosure: AppNavigationState.SettingsDisclosure) {
        switch disclosure {
        case .appearanceInsideShape: self = .shapeFill
        case .appearanceBehindShape: self = .background
        default: return nil
        }
    }
}

/// Maps parallel background and shape-fill fields so shared controls need no per-kind switches.
struct FillSurfaceFields {
    typealias Configuration = MenuBarAppearancePartialConfiguration

    /// Accessibility label, hidden visually because the surrounding section already names the surface.
    let colorLabel: LocalizedStringResource

    let opacity: WritableKeyPath<Configuration, Double>
    let glassStyle: WritableKeyPath<Configuration, MenuBarGlassStyle>
    let glassIsColored: WritableKeyPath<Configuration, Bool>
    let usesAccentColor: WritableKeyPath<Configuration, Bool>
    let glassIsTinted: WritableKeyPath<Configuration, Bool>
    let mode: WritableKeyPath<Configuration, MenuBarSurfaceMode>
    let materialThickness: WritableKeyPath<Configuration, MenuBarMaterialThickness>
    let color: WritableKeyPath<Configuration, CGColor>
    let gradient: WritableKeyPath<Configuration, ThawGradient>
    let hasShadow: WritableKeyPath<Configuration, Bool>
    let hasBorder: WritableKeyPath<Configuration, Bool>
    let borderColor: WritableKeyPath<Configuration, CGColor>
    let borderWidth: WritableKeyPath<Configuration, Double>
    /// Only the shape's border has a style; the background's is a single rule.
    var borderStyle: WritableKeyPath<Configuration, MenuBarBorderStyle>?
}

/// Shared style cases keep editor visibility logic independent of the surface kind.
enum FillStyle {
    case none
    case solid
    case gradient
    case glass
    case material
    case adaptive
}

/// Background and shape fill share controls backed by parallel configuration fields.
struct UnlabeledAppearanceFillEditor: View {
    @Binding var configuration: MenuBarAppearancePartialConfiguration
    let fillKind: AppearanceFillKind
    var allowsBorderStyle = true

    var body: some View {
        stylePicker
        if style == .gradient {
            gradientAngleSlider
            AppearanceGradientStops(gradient: binding(fields.gradient))
        }
        if style == .glass {
            GlassFinishPicker(style: binding(fields.glassStyle), isTinted: binding(fields.glassIsTinted))
        }
        if style == .material {
            materialThicknessPicker
        }
        if style == .glass || style == .material {
            ThawPicker("Appearance", selection: binding(fields.mode)) {
                ForEach(MenuBarSurfaceMode.allCases, id: \.self) { mode in
                    Text(mode.localized).tag(mode)
                }
            }
            .help("Match menu bar icons uses their last known shade, then the bar color, then the system appearance.")
        }
        if showsGlassColor {
            glassTintControls
        }
        if showsOpacity {
            opacitySlider
        }
        decorations
    }

    /// An outline or shadow can be drawn over the unmodified menu bar.
    @ViewBuilder
    private var decorations: some View {
        Toggle("Shadow", isOn: binding(fields.hasShadow))
        // Keep border controls together without repeating the label on a second row.
        LabeledContent("Border") {
            HStack(spacing: ThawSpacing.base) {
                if configuration[keyPath: fields.hasBorder] {
                    if allowsBorderStyle, let borderStyle = fields.borderStyle {
                        borderStylePicker(borderStyle)
                    }
                    borderWidthPicker
                    ColorPicker("Border color", selection: binding(fields.borderColor), supportsOpacity: true)
                        .labelsHidden()
                }
                Toggle("Border", isOn: binding(fields.hasBorder))
                    .labelsHidden()
            }
        }
    }

    private var stylePicker: some View {
        LabeledContent("Style") {
            HStack {
                Group {
                    switch fillKind {
                    case .background:
                        ThawPicker("Background", selection: $configuration.backgroundKind) {
                            ForEach(MenuBarBackgroundKind.allCases, id: \.self) { kind in
                                Text(kind.localized).tag(kind)
                            }
                        }
                        .settingsSearchAnchor("appearance.background")
                    case .shapeFill:
                        ThawPicker("Shape fill", selection: $configuration.tintKind) {
                            ForEach(MenuBarTintKind.allCases) { kind in
                                Text(kind.localized).tag(kind)
                            }
                        }
                        .settingsSearchAnchor("appearance.shapeFill")
                    }
                }
                .labelsHidden()

                fillColorControls
            }
            .frame(height: 24)
        }
    }

    /// Only solid and gradient own colors; glass and adaptive derive them, and none paints nothing.
    @ViewBuilder
    private var fillColorControls: some View {
        switch style {
        case .solid:
            accentAwareColorPicker(fields.colorLabel)
        case .gradient:
            ThawGradientPicker(fields.colorLabel, gradient: binding(fields.gradient), supportsOpacity: true)
                .labelsHidden()
        case .none, .glass, .material, .adaptive:
            EmptyView()
        }
    }

    private var materialThicknessPicker: some View {
        LabeledContent("Thickness") {
            ThawPicker("Material thickness", selection: binding(fields.materialThickness)) {
                ForEach(MenuBarMaterialThickness.allCases) { thickness in
                    Text(thickness.localized).tag(thickness)
                }
            }
            .labelsHidden()
            .accessibilityLabel("Material thickness")
            .help("How much the material blurs and frosts what is behind the menu bar")
        }
    }

    private var gradientAngleSlider: some View {
        LabeledContent("Angle") {
            ThawSlider(
                value: binding(fields.gradient).angle,
                in: 0 ... 360,
                step: 1,
                showsValue: false
            ) {
                Text("\(Int(configuration[keyPath: fields.gradient].angle.rounded()))°")
            }
            .help("0° runs top to bottom, 90° left to right")
        }
    }

    @ViewBuilder
    private var glassTintControls: some View {
        Toggle("Add color", isOn: binding(fields.glassIsColored))
        if configuration[keyPath: fields.glassIsColored] {
            LabeledContent("Tint color") {
                accentAwareColorPicker("Tint color")
            }
        }
    }

    /// Hide the color well when following the accent, since System Settings supplies the color.
    private func accentAwareColorPicker(_ label: LocalizedStringResource) -> some View {
        HStack(spacing: ThawSpacing.base) {
            Toggle("Accent", isOn: binding(fields.usesAccentColor))
                .toggleStyle(.thawCheckbox)
                .help("Follow the accent color set in System Settings \(Constants.menuArrow) Appearance")
            if !configuration[keyPath: fields.usesAccentColor] {
                ColorPicker(label, selection: binding(fields.color), supportsOpacity: false)
                    .labelsHidden()
            }
        }
    }

    private var opacitySlider: some View {
        LabeledContent("Opacity") {
            ThawSlider(
                value: binding(fields.opacity),
                in: 0 ... 1,
                step: 0.05,
                showsValue: false
            ) {
                Text(configuration[keyPath: fields.opacity], format: .percent.precision(.fractionLength(0)))
            }
        }
    }

    private func borderStylePicker(_ keyPath: WritableKeyPath<MenuBarAppearancePartialConfiguration, MenuBarBorderStyle>) -> some View {
        ThawPillPicker("Border style", selection: binding(keyPath), values: MenuBarBorderStyle.allCases, title: \.localized)
            .labelsHidden()
    }

    private var borderWidthPicker: some View {
        ThawPillPicker(selection: binding(fields.borderWidth), options: [
            ThawPillPicker.Option(1.0, title: "1 pt"),
            ThawPillPicker.Option(2.0, title: "2 pt"),
            ThawPillPicker.Option(3.0, title: "3 pt"),
        ])
        .accessibilityLabel("Border width")
    }

    // MARK: Surface plumbing

    private var fields: FillSurfaceFields {
        switch fillKind {
        case .background:
            FillSurfaceFields(
                colorLabel: "Background",
                opacity: \.backgroundOpacity,
                glassStyle: \.backgroundGlassStyle,
                glassIsColored: \.backgroundGlassIsColored,
                usesAccentColor: \.backgroundUsesAccentColor,
                glassIsTinted: \.backgroundGlassIsTinted,
                mode: \.effectiveBackgroundMode,
                materialThickness: \.backgroundMaterialThickness,
                color: \.backgroundColor,
                gradient: \.backgroundGradient,
                hasShadow: \.backgroundHasShadow,
                hasBorder: \.backgroundHasBorder,
                borderColor: \.backgroundBorderColor,
                borderWidth: \.backgroundBorderWidth
            )
        case .shapeFill:
            FillSurfaceFields(
                colorLabel: "Shape fill",
                opacity: \.tintOpacity,
                glassStyle: \.tintGlassStyle,
                glassIsColored: \.tintGlassIsColored,
                usesAccentColor: \.tintUsesAccentColor,
                glassIsTinted: \.tintGlassIsTinted,
                mode: \.effectiveTintMode,
                materialThickness: \.tintMaterialThickness,
                color: \.tintColor,
                gradient: \.tintGradient,
                hasShadow: \.hasShadow,
                hasBorder: \.hasBorder,
                borderColor: \.borderColor,
                borderWidth: \.borderWidth,
                borderStyle: \.borderStyle
            )
        }
    }

    /// The selected style, folded across the two kind enums.
    private var style: FillStyle {
        switch fillKind {
        case .background:
            switch configuration.backgroundKind {
            case .none: .none
            case .solid: .solid
            case .gradient: .gradient
            case .glass: .glass
            case .material: .material
            case .adaptive: .adaptive
            }
        case .shapeFill:
            switch configuration.tintKind {
            case .noTint: .none
            case .solid: .solid
            case .gradient: .gradient
            case .glass: .glass
            case .material: .material
            case .adaptive, .adaptiveGradient: .adaptive
            }
        }
    }

    /// Glass opacity controls tint strength, so show it only for tinted glass.
    private var showsOpacity: Bool {
        switch style {
        case .none: false
        case .glass: showsGlassColor && configuration[keyPath: fields.glassIsColored]
        // Thickness sets the strength, so a second slider would only fade the blur out.
        case .material: false
        case .solid, .gradient, .adaptive: true
        }
    }

    private var showsGlassColor: Bool {
        style == .glass && MenuBarGlassFinish(
            style: configuration[keyPath: fields.glassStyle],
            isTinted: configuration[keyPath: fields.glassIsTinted]
        ).usesTint
    }

    private func binding<Value>(
        _ keyPath: WritableKeyPath<MenuBarAppearancePartialConfiguration, Value>
    ) -> Binding<Value> {
        Binding(
            get: { configuration[keyPath: keyPath] },
            set: { configuration[keyPath: keyPath] = $0 }
        )
    }
}
