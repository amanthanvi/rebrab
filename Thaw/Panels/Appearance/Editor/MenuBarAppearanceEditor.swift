//
//  MenuBarAppearanceEditor.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// Shared by the Appearance pane and standalone popover; Location selects the surrounding chrome.
struct MenuBarAppearanceEditor: View {
    enum Location {
        /// Inside the settings window, alongside the other panes.
        case settings
        /// The standalone popover supplies its own title and bottom bar.
        case panel
    }

    @Environment(AppState.self) var appState
    @Bindable var appearanceManager: MenuBarAppearanceManager
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var isResetAlertPresented = false
    @State private var editingAppearance = SystemAppearance.current
    @State private var systemAppearance = SystemAppearance.current
    @State private var reducesTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    @State private var fillTab = AppearanceFillKind.shapeFill

    let location: Location
    let onDone: (() -> Void)?

    /// Read shorthand only; bindings go through $appearanceManager.editedConfiguration.
    var configuration: MenuBarAppearanceConfigurationV2 { appearanceManager.editedConfiguration }

    var hasShape: Bool { configuration.shapeKind != .noShape }

    private var isMenuBarHiddenBySystem: Bool { appState.menuBarManager.isMenuBarHiddenBySystemUserDefaults }

    private var hasCustomConfiguration: Bool { configuration != .defaultConfiguration }

    var body: some View {
        switch location {
        case .settings:
            editor
        case .panel:
            EditorPanelChrome("Appearance") {
                editor
            } bottomBar: {
                panelBottomBar
            }
        }
    }

    @ViewBuilder
    private var editor: some View {
        if isMenuBarHiddenBySystem {
            hiddenMenuBarNotice
        } else {
            editorForm
                .scrollEdgeEffectStyle(.automatic, for: .vertical)
        }
    }

    /// Auto-hiding leaves no menu bar for Thaw to paint, so replace the editor with a notice.
    private var hiddenMenuBarNotice: some View {
        VStack(spacing: ThawSpacing.base) {
            Text("\(Constants.displayName) can’t change the look of a menu bar that macOS hides automatically.")
            Text("Turn off “Automatically hide and show the menu bar” in System Settings \(Constants.menuArrow) Menu Bar.")
                .foregroundStyle(ThawInk.supporting)
        }
        .font(ThawType.body)
        .multilineTextAlignment(.center)
        .padding(ThawSpacing.gutter)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var editorForm: some View {
        ThawForm {
            // Warn about unsaved didSet changes and Reduce Transparency's solid bar covering the custom look.
            if reducesTransparency {
                SettingsWarningPill(
                    title: "Reduce Transparency is on",
                    message: "macOS draws the menu bar solid while it's on, which covers this look. Turn it off to see your changes.",
                    systemImage: "circle.lefthalf.filled",
                    actionTitle: "Open Accessibility Settings",
                    action: {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?Display") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                )
            }

            MenuBarBackgroundWarning()

            if let failure = appearanceManager.lastPersistenceFailure {
                SettingsWarningPill(
                    title: "Appearance change wasn’t saved",
                    message: "\(failure) The menu bar shows it now, but it will be back to the last saved appearance after \(Constants.displayName) restarts.",
                    systemImage: "exclamationmark.triangle.fill",
                    tint: .orange
                )
            }

            if configuration.isDynamic {
                appearanceModePicker
            }

            // Shape determines which fill controls are available.
            ThawSection {
                ThawTabStrip(selection: $appearanceManager.editedConfiguration.shapeKind, tabs: MenuBarShapeKind.allCases)
                    .settingsSearchAnchor("appearance.shape")
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("Shape")
            } content: {
                MenuBarShapePicker(configuration: $appearanceManager.editedConfiguration)
                insetToggle
                separatePillsToggle
            } footer: {
                VStack(alignment: .leading, spacing: ThawSpacing.compact) {
                    Text(configuration.shapeKind.caption)
                    Text("Your menu bar changes as you edit.")
                }
            }

            if hasShape {
                // The two fills share their controls, so one shows at a time.
                SettingsPaneTabs(selection: $fillTab, tabs: [.shapeFill, .background], tabForDisclosure: AppearanceFillKind.init)
                switch fillTab {
                case .shapeFill:
                    fillSection(footer: "Fills the shape.", kind: .shapeFill)
                case .background:
                    fillSection(footer: "Fills the whole menu bar. The shape is drawn on top.", kind: .background)
                }
            } else {
                fillSection(
                    "Menu bar",
                    footer: "Fills the whole menu bar.",
                    kind: .background
                )
            }

            if case .settings = location {
                colorPalettesSection
                screenCornersSection
            }

            advancedSection
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)) { _ in
            reducesTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        }
        .onReceive(NSApp.publisher(for: \.effectiveAppearance)) { _ in
            systemAppearance = .current
        }
        .onChange(of: configuration.isDynamic) { _, isDynamic in
            if isDynamic {
                editingAppearance = systemAppearance
            }
        }
        .alert("Reset Appearance", isPresented: $isResetAlertPresented) {
            Button("Cancel", role: .cancel) { /* The alert dismisses itself; cancelling needs no other work. */ }
            Button("Reset", role: .destructive) { appearanceManager.editedConfiguration = .defaultConfiguration }
        } message: {
            Text("Your menu bar’s shape, colors and border go back to the defaults. This can’t be undone.")
        }
    }

    /// Keep look-selection policy at the end so appearance editing leads the pane.
    private var advancedSection: some View {
        ThawSection {
            Text("Advanced")
        } content: {
            classicLookButton
            dynamicAppearanceToggle
            if case .settings = location {
                perSpaceControls
                if hasCustomConfiguration {
                    Button("Reset Appearance…", role: .destructive) {
                        isResetAlertPresented = true
                    }
                    .settingsSearchAnchor("appearance.reset")
                }
            }
        } footer: {
            VStack(alignment: .leading, spacing: ThawSpacing.tight) {
                if case .settings = location, appState.settings.general.enableSecondaryContextMenu {
                    Text("Option-right-click an empty part of the menu bar to edit the look without opening Settings.")
                }
            }
        }
        .buttonStyle(.settingsGlass)
    }

    private var perSpaceControls: some View {
        LabeledContent("This Space") {
            VStack(alignment: .trailing, spacing: ThawSpacing.tight) {
                if appearanceManager.activeSpaceHasOverride {
                    Button("Stop Using Own Look") {
                        appearanceManager.removeOverrideForActiveSpace()
                    }
                } else {
                    Button("Give This Space Its Own Look") {
                        appearanceManager.saveOverrideForActiveSpace()
                    }
                }
                if appearanceManager.spaceOverrides.count > 1 {
                    Button("Remove from All \(appearanceManager.spaceOverrides.count) Spaces") {
                        appearanceManager.removeAllSpaceOverrides()
                    }
                }
            }
        }
        .annotation("A Space with its own look shows your edits only there. Every other Space keeps the shared look.")
    }

    private var dynamicAppearanceToggle: some View {
        Toggle("Separate looks for Light and Dark Mode", isOn: $appearanceManager.editedConfiguration.isDynamic)
            .settingsSearchAnchor("appearance.isDynamic")
            .annotation("Choose which one you're editing at the top of this pane.")
    }

    private var appearanceModePicker: some View {
        ThawSection {
            LabeledContent("Editing") {
                HStack(spacing: ThawSpacing.base) {
                    ThawPillPicker(selection: $editingAppearance, options: [
                        ThawPillPicker.Option(.light, title: "Light", systemImage: "sun.max"),
                        ThawPillPicker.Option(.dark, title: "Dark", systemImage: "moon"),
                    ])
                    .accessibilityLabel("Editing")

                    if systemAppearance != editingAppearance {
                        HoldToPreviewButton(previewedAppearance: editingAppearance)
                    }

                    Button(editingAppearance == .light ? "Copy from Dark" : "Copy from Light") {
                        copyFromOppositeAppearance()
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                }
            }
        }
    }

    /// Bind to static settings or the picked light/dark mode when dynamic appearance is enabled.
    var editedPartialConfiguration: Binding<MenuBarAppearancePartialConfiguration> {
        let keyPath: WritableKeyPath<MenuBarAppearanceConfigurationV2, MenuBarAppearancePartialConfiguration> =
            if !configuration.isDynamic {
                \.staticConfiguration
            } else {
                switch editingAppearance {
                case .light: \.lightModeConfiguration
                case .dark: \.darkModeConfiguration
                }
            }
        return Binding(
            get: { appearanceManager.editedConfiguration[keyPath: keyPath] },
            set: { appearanceManager.editedConfiguration[keyPath: keyPath] = $0 }
        )
    }

    private func copyFromOppositeAppearance() {
        switch editingAppearance {
        case .light:
            appearanceManager.editedConfiguration.lightModeConfiguration =
                appearanceManager.editedConfiguration.darkModeConfiguration
        case .dark:
            appearanceManager.editedConfiguration.darkModeConfiguration =
                appearanceManager.editedConfiguration.lightModeConfiguration
        }
    }

    /// The bottom bar's contents; EditorPanelChrome lays them out.
    @ViewBuilder
    private var panelBottomBar: some View {
        Button("Done") {
            if let onDone {
                onDone()
            } else {
                dismissWindow()
            }
        }
        .buttonStyle(.thawProminent)
        .keyboardShortcut(.defaultAction)

        Spacer()

        if !isMenuBarHiddenBySystem, hasCustomConfiguration {
            Button("Reset…") {
                isResetAlertPresented = true
            }
        }
    }

    /// A fill's controls; a fill picked from the tabs takes no title, since the tab names it.
    @ViewBuilder
    private func fillSection(_ title: LocalizedStringKey? = nil, footer: LocalizedStringKey, kind: AppearanceFillKind) -> some View {
        let editor = UnlabeledAppearanceFillEditor(configuration: editedPartialConfiguration, fillKind: kind)
        if let title {
            ThawSection {
                Text(title)
            } content: {
                editor
            } footer: {
                Text(footer)
            }
        } else {
            ThawSection {
                editor
            } footer: {
                Text(footer)
            }
        }
    }

    @ViewBuilder
    private var insetToggle: some View {
        if hasShape {
            Toggle("Inset on notched displays", isOn: $appearanceManager.editedConfiguration.isInset)
                .settingsSearchAnchor("appearance.isInset")
                .annotation("Shrinks the shape slightly so it sits below the notch.")
        }
    }
}

// MARK: - Preview Button

/// Holding previews the inactive appearance mode on the real menu bar.
private struct HoldToPreviewButton: View {
    @Environment(AppState.self) private var appState

    let previewedAppearance: SystemAppearance

    var body: some View {
        Button("Hold to Preview") {
            // Intentionally empty: pressing, not clicking, drives the preview.
        }
        .buttonStyle(
            PressReportingButtonStyle { isPressed in
                let manager = appState.appearanceManager
                manager.showPreview(isPressed ? previewConfiguration(of: manager) : nil)
            }
        )
    }

    private func previewConfiguration(of manager: MenuBarAppearanceManager) -> MenuBarAppearancePartialConfiguration {
        switch previewedAppearance {
        case .light: manager.editedConfiguration.lightModeConfiguration
        case .dark: manager.editedConfiguration.darkModeConfiguration
        }
    }
}

/// Reports press and release to drive continuous previews rather than one-shot actions.
private struct PressReportingButtonStyle: ButtonStyle {
    let onPressChange: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, ThawSpacing.row)
            .padding(.vertical, ThawSpacing.capsuleInset)
            .thawGlass(.control, in: Capsule(style: .continuous))
            .opacity(configuration.isPressed ? 0.7 : 1.0)
            .onChange(of: configuration.isPressed) { _, isPressed in
                onPressChange(isPressed)
            }
    }
}

// MARK: - Thaw Bar Appearance Editor

/// The Thaw Bar's own look, shown on the Thaw Bar pane next to its preview.
struct ThawBarAppearanceEditor: View {
    @Binding var configuration: MenuBarAppearanceConfigurationV2

    private var fillConfiguration: Binding<MenuBarAppearancePartialConfiguration> {
        Binding(
            get: { configuration.thawBarAppearance.fillConfiguration },
            set: { configuration.thawBarAppearance.fillConfiguration = $0 }
        )
    }

    private var isEnabled: Binding<Bool> {
        Binding(
            get: { configuration.thawBarAppearance.overridesMenuBar },
            set: { isOn in
                if isOn {
                    configuration.thawBarAppearance = ThawBarAppearance(
                        seededFrom: configuration.resolvedThawBarAppearance
                    )
                } else {
                    configuration.thawBarAppearance.overridesMenuBar = false
                }
            }
        )
    }

    var body: some View {
        ThawSection("Look") {
            Toggle("Own look", isOn: isEnabled)
                .annotation("Off, the \(Constants.displayName) Bar uses the menu bar's look from the Appearance pane.")

            if configuration.thawBarAppearance.overridesMenuBar {
                CornersSlider(roundness: $configuration.thawBarAppearance.cornerRoundness)
            }
        }
        if configuration.thawBarAppearance.overridesMenuBar {
            ThawSection {
                Text("Fill")
            } content: {
                UnlabeledAppearanceFillEditor(configuration: fillConfiguration, fillKind: .background)
            }
            ThawSection {
                Text("Tint")
            } content: {
                UnlabeledAppearanceFillEditor(configuration: fillConfiguration, fillKind: .shapeFill)
            } footer: {
                Text("Drawn over the fill.")
            }
        }
    }
}
