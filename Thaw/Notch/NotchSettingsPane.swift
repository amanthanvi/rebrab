//
//  NotchSettingsPane.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import NotchCoreUI
import NotchIsland
import SwiftUI
import ThawUI

/// The notch suite's page: the master switch, how the tray opens and closes, the
/// modules, their shortcuts, and safe mode's notices. It runs in the app's process,
/// beside the suite it controls.
struct NotchSettingsPane: View {
    @Bindable var suite: NotchSuiteController
    @Bindable var settings: NotchSettings

    init(suite: NotchSuiteController) {
        self.suite = suite
        self.settings = suite.settings
    }

    var body: some View {
        ThawForm {
            ThawSection {
                Toggle("Use the notch", isOn: $settings.isEnabled)
                    .settingsSearchAnchor("notch.enabled")
                    .annotation(
                        "Live activities beside the notch and a tray that opens from it.",
                        more: "Nothing about the notch runs while this is off. Each module asks for its permissions only when you turn it on."
                    )
                if settings.isEnabled {
                    NotchTourReplayRow(tour: suite.tour)
                }
            }

            safeModeNotices

            ThawSection("Displays and ears") {
                ThawPicker("Show on", selection: $settings.displayChoice) {
                    Text("The display with the notch").tag(NotchDisplayChoice.notchOnly)
                    Text("The notch display, else the main display").tag(NotchDisplayChoice.preferNotch)
                    Text("Every display with a notch").tag(NotchDisplayChoice.everyNotch)
                    Text("Every display").tag(NotchDisplayChoice.every)
                    Text("The display in use").tag(NotchDisplayChoice.followActive)
                }
                .settingsSearchAnchor("notch.displayChoice")
                Toggle("Show the Floating Capsule on displays without a notch", isOn: $settings.showsWithoutNotch)
                    .settingsSearchAnchor("notch.showsWithoutNotch")
                    .annotation(
                        "A pill in the menu bar's empty middle, between the app's menus and the first menu bar item.",
                        more: "It stays out of the way: it isn't drawn when the middle is too narrow, and it steps aside while hidden items are shown."
                    )
                LabeledContent {
                    ThawSlider(value: $settings.earWidth, in: NotchSettings.earWidths, step: 2) {
                        Text(verbatim: settings.earWidth.formatted(.number.precision(.fractionLength(0))) + " pt")
                            .monospacedDigit()
                    }
                } label: {
                    Text("Ear width")
                        .settingsSearchAnchor("notch.earWidth")
                }
                .annotation(
                    "The room kept free right of the notch for live activities. With “Move items that don’t fit into Hidden” on (Layout), items that would sit there move into Hidden; otherwise the right ear narrows so it never covers an item.",
                    more: "macOS limitation: the left ear shows only while the app in front has menus short enough to leave room beside the notch. With long menus, as in Xcode, activities use the right ear alone."
                )
                ThawPicker("Background", selection: $settings.appearance) {
                    Text("Black").tag(IslandAppearance.black)
                    Text("Black, with glass when open").tag(IslandAppearance.blackToGlass)
                }
                .settingsSearchAnchor("notch.appearance")
                .annotation(
                    "With glass, the open tray shows the desktop behind it, blurred and darkened. The band across the menu bar, around the notch, stays black.",
                    more: "Reduce Transparency and Increase Contrast, in System Settings › Accessibility › Display, keep it black."
                )
            }
            .disabled(!settings.isEnabled)

            ThawSection("Opening and closing") {
                Toggle("Open when the pointer rests on the notch", isOn: $settings.opensOnHover)
                    .settingsSearchAnchor("notch.opensOnHover")
                delayRow("Wait before opening", value: $settings.hoverDelay, anchor: "notch.hoverDelay")
                    .disabled(!settings.opensOnHover)
                Toggle("Open with a click on the notch", isOn: $settings.opensOnClick)
                    .settingsSearchAnchor("notch.opensOnClick")
                Toggle("Preview a live activity when the pointer rests on it", isOn: $settings.previewsOnHover)
                    .settingsSearchAnchor("notch.previewsOnHover")
                    .annotation("A larger look below the notch, such as the track playing and how far through it is. With opening on rest, the tray still opens, a moment later.")
                delayRow("Close after the pointer leaves", value: $settings.autoHideDelay, anchor: "notch.autoHideDelay")
                    .annotation("How long the open tray waits once the pointer has left it.")
                ThawPicker("Opened from a shortcut, close after", selection: $settings.hotkeyHold) {
                    ForEach(NotchSettings.hotkeyHolds, id: \.self) { seconds in
                        if seconds == 0 {
                            Text("Never: stays open until closed").tag(seconds)
                        } else {
                            Text("\(Int(seconds)) seconds").tag(seconds)
                        }
                    }
                }
                .settingsSearchAnchor("notch.hotkeyHold")
                .annotation("A tray opened from its shortcut or the menu closes after this unless the pointer comes into it. Once the pointer has been inside, it closes as a hovered tray does.")
                Toggle("Tap when the pointer reaches the notch", isOn: $settings.hapticsOnHover)
                    .settingsSearchAnchor("notch.hapticsOnHover")
                    .annotation("A light haptic on a Force Touch trackpad, when the pointer moves onto the notch. Not while you drag something, and not more than once every second and a half.")
            }
            .disabled(!settings.isEnabled)

            ThawSection("Focus") {
                LabeledContent("Quiet the notch") {
                    Text(suite.focusQuiet.isQuiet ? "On, by the current Focus" : "Off")
                        .foregroundStyle(.secondary)
                }
                .settingsSearchAnchor("notch.quiet")
                .annotation(
                    "While a Focus quiets the notch, only urgent activities show.",
                    more: "Set it in each Focus: in System Settings › Focus, choose the Focus, add the \(Constants.displayName) filter under Focus Filters, and turn on Quiet the notch."
                )
            }
            .disabled(!settings.isEnabled)

            ThawSection("Modules") {
                let order = suite.orderedModules
                ForEach(order, id: \.self) { id in
                    if let entry = suite.entry(id) {
                        moduleRow(entry, place: order.firstIndex(of: id) ?? 0, of: order.count)
                    }
                }
                Text("The order sets the tray’s pages, and which module’s activity shows when several want the same place.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .settingsSearchAnchor("notch.moduleOrder")
                ThawPicker("Tray opens on", selection: $settings.defaultPage) {
                    Text("The first page").tag(ModuleID?.none)
                    ForEach(suite.modules) { entry in
                        Text(entry.name).tag(ModuleID?.some(entry.id))
                    }
                }
                .settingsSearchAnchor("notch.defaultPage")
            }
            .disabled(!settings.isEnabled)

            if suite.registry.underTheNotch {
                ThawSection("Under the notch") {
                    Toggle("Show the items macOS folds under the notch", isOn: $settings.showsUnderTheNotch)
                        .settingsSearchAnchor("notch.showsUnderTheNotch")
                        .annotation(
                            "A page in the tray, after the modules’ pages, that lists the Visible items macOS has folded behind its » for lack of room beside the notch.",
                            more: "On the main display only. It asks for no permission and presses nothing: open an item from macOS’s » menu, or move it to Hidden when that hides it alone."
                        )
                }
                .disabled(!settings.isEnabled)
            }

            NotchTrayWidgetsSection(suite: suite, settings: settings)
                .disabled(!settings.isEnabled)

            if !suite.hotkeyActions.isEmpty {
                ThawSection("Shortcuts") {
                    ForEach(suite.hotkeyActions, id: \.key) { item in
                        if let hotkey = suite.hotkey(forKey: item.key) {
                            HotkeyRecorder(hotkey: hotkey) {
                                Text(item.action.title)
                            }
                        }
                    }
                }
            }
        }
    }

    private func delayRow(_ title: LocalizedStringKey, value: Binding<Double>, anchor: String) -> some View {
        LabeledContent {
            ThawSlider(value: value, in: 0 ... 2, step: 0.1) {
                Text(verbatim: value.wrappedValue.formatted(.number.precision(.fractionLength(1))) + " s")
                    .monospacedDigit()
            }
        } label: {
            Text(title)
                .settingsSearchAnchor(anchor)
        }
    }

    private func moduleRow(_ entry: NotchModuleEntry, place: Int, of count: Int) -> some View {
        let isOn = Binding(
            get: { settings.isModuleEnabled(entry.id) },
            set: { settings.setModule(entry.id, enabled: $0) }
        )
        return VStack(alignment: .leading, spacing: ThawSpacing.compact) {
            HStack(alignment: .firstTextBaseline) {
                Toggle(isOn: isOn) {
                    Label {
                        Text(entry.name)
                    } icon: {
                        Image(systemName: entry.systemImage)
                    }
                }
                .settingsSearchAnchor("notch.module.\(entry.id.rawValue)")
                Spacer()
                // The name in words: interpolating the resource itself would read out its description.
                moveButton(entry, by: -1, systemImage: "chevron.up", label: Self.moveLabel(entry, up: true))
                    .disabled(place == 0)
                moveButton(entry, by: 1, systemImage: "chevron.down", label: Self.moveLabel(entry, up: false))
                    .disabled(place == count - 1)
            }
            .annotation(entry.summary)
            if let view = suite.running[entry.id]?.settingsView() {
                view
            }
        }
    }

    /// A move button's label and help, with the module's name in words.
    static func moveLabel(_ entry: NotchModuleEntry, up: Bool) -> String {
        let name = String(localized: entry.name)
        return up ? String(localized: "Move \(name) up") : String(localized: "Move \(name) down")
    }

    private func moveButton(_ entry: NotchModuleEntry, by offset: Int, systemImage: String, label: String) -> some View {
        Button {
            suite.moveModule(entry.id, by: offset)
        } label: {
            Image(systemName: systemImage)
        }
        .buttonStyle(.borderless)
        .help(label)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private var safeModeNotices: some View {
        let keptOff = keptOffParts
        if let hold = suite.holdNotice {
            ThawSection {
                Text(hold)
            }
        }
        if !keptOff.isEmpty {
            ThawSection("Turned off after a crash") {
                ForEach(keptOff, id: \.self) { part in
                    HStack(alignment: .firstTextBaseline) {
                        Text(notice(for: part))
                        Spacer()
                        Button("Try Again") { suite.retry(part) }
                            .accessibilityLabel(retryLabel(for: part))
                    }
                }
            }
        }
    }

    /// The parts safe mode keeps off, the shell first.
    private var keptOffParts: [String] {
        let parts = [SafeModeLedger.shell] + suite.modules.map(\.id.rawValue)
        return parts.filter { suite.safeMode.isKeptOff($0) }
    }

    private func notice(for part: String) -> String {
        if part == SafeModeLedger.shell {
            return String(localized: "\(Constants.displayName) quit unexpectedly twice while starting the notch, so the notch stays off.")
        }
        let name = partName(part)
        if suite.safeMode.record.failedToStart.contains(part) {
            return String(localized: "\(name) couldn’t start, so it’s off.")
        }
        return String(localized: "\(Constants.displayName) quit unexpectedly twice while starting \(name), so it stays off.")
    }

    private func partName(_ part: String) -> String {
        if part == SafeModeLedger.shell {
            return String(localized: "the notch")
        }
        return suite.entry(ModuleID(rawValue: part)).map { String(localized: $0.name) } ?? part
    }

    /// "Try Again" alone doesn't say what VoiceOver would retry.
    private func retryLabel(for part: String) -> String {
        String(localized: "Try \(partName(part)) Again")
    }
}
