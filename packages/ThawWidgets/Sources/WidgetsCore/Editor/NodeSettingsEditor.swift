//
//  NodeSettingsEditor.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawModuleKit
import ThawUI
import UniformTypeIdentifiers

/// The fields of one step, by kind.
struct NodeSettingsEditor: View {
    @Binding var node: WidgetNode
    let widget: WidgetDefinition
    @State private var choosingProgram = false

    var body: some View {
        switch node.kind {
        case .cpu, .memory, .unknown:
            EmptyView()
        case .network:
            Picker("Direction", selection: settings({ if case let .network(value) = $0 { value } else { nil } }, NodeKind.network, NetworkSettings()).direction) {
                Text("Download").tag(NetworkSettings.Direction.download)
                Text("Upload").tag(NetworkSettings.Direction.upload)
                Text("Both").tag(NetworkSettings.Direction.total)
            }
        case .battery:
            Picker("Reading", selection: settings({ if case let .battery(value) = $0 { value } else { nil } }, NodeKind.battery, BatterySettings()).field) {
                Text("Level").tag(BatterySettings.Field.level)
                Text("Is charging").tag(BatterySettings.Field.isCharging)
            }
        case .wifi:
            Picker("Reading", selection: settings({ if case let .wifi(value) = $0 { value } else { nil } }, NodeKind.wifi, WiFiSettings()).field) {
                Text("Is switched on").tag(WiFiSettings.Field.isOn)
                Text("Signal strength").tag(WiFiSettings.Field.strength)
            }
        case .audio:
            Picker("Reading", selection: settings({ if case let .audio(value) = $0 { value } else { nil } }, NodeKind.audio, AudioSettings()).field) {
                Text("Output name").tag(AudioSettings.Field.outputName)
                Text("Is Bluetooth").tag(AudioSettings.Field.isBluetooth)
            }
        case .itemImage:
            itemImage
        case .random:
            random
        case .timer:
            timer
        case .fileContents:
            TextField("File path", text: settings({ if case let .fileContents(value) = $0 { value } else { nil } }, NodeKind.fileContents, FileContentsSettings()).path)
        case .script:
            script
        case .urlRequest:
            urlRequest
        case .nowPlaying:
            if NowPlayingReport.isOffered {
                nowPlaying
            } else {
                Text("This version of Rebrab can’t show Now playing. Your saved step is unchanged.")
                    .font(ThawType.caption).foregroundStyle(ThawInk.supporting)
            }
        case .variable:
            variable
        case .onOff:
            onOff
        case .switch:
            let binding = settings({ if case let .switch(value) = $0 { value } else { nil } }, NodeKind.switch, SwitchSettings())
            TextField("Text when on", text: binding.whenOn)
            TextField("Text when off", text: binding.whenOff)
        case .delay:
            seconds("Seconds", settings({ if case let .delay(value) = $0 { value } else { nil } }, NodeKind.delay, DelaySettings()).seconds)
        case .forDuration:
            seconds("Seconds", settings({ if case let .forDuration(value) = $0 { value } else { nil } }, NodeKind.forDuration, DurationSettings()).seconds)
        case .icon:
            icon
        case .text:
            TextField("Text", text: settings({ if case let .text(value) = $0 { value } else { nil } }, NodeKind.text, TextSettings()).template)
            Text("{value} is what the step reads from. {name} is the variable of that name.")
                .font(ThawType.caption).foregroundStyle(ThawInk.supporting)
        case .graph:
            let binding = settings({ if case let .graph(value) = $0 { value } else { nil } }, NodeKind.graph, GraphSettings())
            Stepper("Points: \(binding.sampleCount.wrappedValue)", value: binding.sampleCount, in: 5 ... 60, step: 5)
        case .menu:
            menu
        }
    }

    /// A binding to the settings of the kind this node currently is.
    private func settings<S>(_ extract: @escaping (NodeKind) -> S?, _ wrap: @escaping (S) -> NodeKind, _ fallback: S) -> Binding<S> {
        Binding(
            get: { extract(node.kind) ?? fallback },
            set: { node.kind = wrap($0) }
        )
    }

    private func seconds(_ title: LocalizedStringResource, _ value: Binding<Double>) -> some View {
        Stepper("\(String(localized: title)): \(Int(value.wrappedValue))", value: value, in: 1 ... 3600, step: 1)
    }

    // MARK: Kinds with more to say

    private var itemImage: some View {
        ItemImageEditor(settings: settings({ if case let .itemImage(value) = $0 { value } else { nil } }, NodeKind.itemImage, ItemImageSettings()))
    }

    @ViewBuilder
    private var random: some View {
        let binding = settings({ if case let .random(value) = $0 { value } else { nil } }, NodeKind.random, RandomSettings())
        TextField("Lowest", value: binding.minimum, format: .number)
        TextField("Highest", value: binding.maximum, format: .number)
        Toggle("Whole numbers only", isOn: binding.wholeNumbers)
        Stepper("New number every \(Int(binding.intervalSeconds.wrappedValue)) s", value: binding.intervalSeconds, in: 1 ... 3600, step: 1)
    }

    @ViewBuilder
    private var timer: some View {
        let binding = settings({ if case let .timer(value) = $0 { value } else { nil } }, NodeKind.timer, TimerSettings())
        Stepper("Every \(Int(binding.intervalSeconds.wrappedValue)) s", value: binding.intervalSeconds, in: 1 ... 3600, step: 1)
        Picker("Gives", selection: binding.mode) {
            Text("The number of intervals passed").tag(TimerSettings.Mode.ticks)
            Text("On, then off, every interval").tag(TimerSettings.Mode.alternating)
        }
    }

    @ViewBuilder
    private var script: some View {
        let binding = settings({ if case let .script(value) = $0 { value } else { nil } }, NodeKind.script, ScriptSettings())
        LabeledContent("Program path") {
            Text(verbatim: binding.path.wrappedValue)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(binding.path.wrappedValue)
            Button("Choose Program") { choosingProgram = true }
        }
        .fileImporter(isPresented: $choosingProgram, allowedContentTypes: [.item]) { result in
            if case let .success(url) = result { binding.wrappedValue.chooseProgram(url) }
        }
        if !binding.path.wrappedValue.isEmpty, !binding.wrappedValue.hasCurrentSelection {
            Text("Paused. Choose an executable file only you or the system can change, then save the widget.")
                .font(ThawType.caption).foregroundStyle(.orange)
        }
        Stepper("Run every \(Int(binding.intervalSeconds.wrappedValue)) s", value: binding.intervalSeconds, in: 2 ... 3600, step: 1)
        Stepper("Stop it after \(Int(binding.timeoutSeconds.wrappedValue)) s", value: binding.timeoutSeconds, in: 1 ... 10, step: 1)
        Text("Choose a trusted program up to 32 MiB. It runs without arguments, with the Automation and Accessibility permissions of Rebrab Widgets. The first line it prints is the value. Choose it again if it changes or Widgets restarts.")
            .font(ThawType.caption).foregroundStyle(ThawInk.supporting)
    }

    @ViewBuilder
    private var urlRequest: some View {
        let binding = settings({ if case let .urlRequest(value) = $0 { value } else { nil } }, NodeKind.urlRequest, URLRequestSettings())
        TextField("https address", text: binding.url)
        Stepper("Ask every \(Int(binding.intervalSeconds.wrappedValue)) s", value: binding.intervalSeconds, in: 30 ... 86400, step: 30)
        Text("Goes to the address you type, over https only, and shows the first line of the answer. It asks for nothing unless “Let widgets make web requests” is on in Settings › Widgets, and keeps no cookies.")
            .font(ThawType.caption).foregroundStyle(ThawInk.supporting)
    }

    @ViewBuilder
    private var nowPlaying: some View {
        let binding = settings({ if case let .nowPlaying(value) = $0 { value } else { nil } }, NodeKind.nowPlaying, NowPlayingSettings())
        Picker("Shows", selection: binding.field) {
            Text("Track title").tag(NowPlayingSettings.Field.title)
            Text("Artist").tag(NowPlayingSettings.Field.artist)
            Text("Is playing").tag(NowPlayingSettings.Field.isPlaying)
        }
        Text(NowPlayingCaption.editor)
            .font(ThawType.caption).foregroundStyle(ThawInk.supporting)
        // Rebrab says why when Now Playing is off. Text only: this module has no Try again.
        if let reason = NowPlayingFeed.shared.offReason {
            Text(NowPlayingCaption.off(reason))
                .font(ThawType.caption).foregroundStyle(ThawInk.supporting)
        }
    }

    @ViewBuilder
    private var variable: some View {
        let binding = settings({ if case let .variable(value) = $0 { value } else { nil } }, NodeKind.variable, VariableSettings())
        TextField("Variable name", text: binding.variableName)
        TextField("Starts as", text: binding.initialValue)
    }

    @ViewBuilder
    private var onOff: some View {
        let binding = settings({ if case let .onOff(value) = $0 { value } else { nil } }, NodeKind.onOff, OnOffSettings())
        Picker("On when it", selection: binding.test) {
            Text("is on").tag(OnOffSettings.Test.isTrue)
            Text("is off").tag(OnOffSettings.Test.isFalse)
            Text("is above").tag(OnOffSettings.Test.above)
            Text("is below").tag(OnOffSettings.Test.below)
            Text("equals the text").tag(OnOffSettings.Test.equalsText)
        }
        if binding.test.wrappedValue == .above || binding.test.wrappedValue == .below {
            TextField("Value", value: binding.threshold, format: .number)
            Text("A percentage reading counts from 0 to 1, so 50% is 0.5.")
                .font(ThawType.caption).foregroundStyle(ThawInk.supporting)
        }
        if binding.test.wrappedValue == .equalsText {
            TextField("Text", text: binding.text)
        }
    }

    @ViewBuilder
    private var icon: some View {
        let binding = settings({ if case let .icon(value) = $0 { value } else { nil } }, NodeKind.icon, IconSettings())
        Picker("Shows", selection: binding.content) {
            Text("An SF Symbol").tag(IconSettings.Content.symbol)
            Text("An emoji").tag(IconSettings.Content.emoji)
            Text("An item’s image").tag(IconSettings.Content.image)
        }
        switch binding.content.wrappedValue {
        case .symbol: TextField("Symbol name", text: binding.symbolName)
        case .emoji: TextField("Emoji", text: binding.emoji)
        case .image: EmptyView()
        }
    }

    @ViewBuilder
    private var menu: some View {
        let binding = settings({ if case let .menu(value) = $0 { value } else { nil } }, NodeKind.menu, MenuSettings())
        ForEach(binding.entries) { $entry in
            MenuEntryEditor(entry: $entry, widget: widget, nodeID: node.id) {
                binding.wrappedValue.entries.removeAll { $0.id == entry.id }
            }
        }
        Button("Add Menu Entry") { binding.wrappedValue.entries.append(MenuEntry(title: String(localized: "Entry"))) }
            .accessibilityLabel("Add menu entry to \(node.name)")
    }
}

private struct MenuEntryEditor: View {
    @Binding var entry: MenuEntry
    let widget: WidgetDefinition
    let nodeID: String
    let remove: () -> Void

    /// The saved kind of the entry's action, or an empty string for none.
    private var kind: Binding<String> {
        Binding(
            get: { entry.action?.kind ?? "" },
            set: { newKind in
                // A kind that takes no target doesn't keep the last one's, such as a path left behind a beep.
                let target = WidgetAction.targetLabel(forKind: newKind) == nil ? "" : (entry.action?.target ?? "")
                entry.action = newKind.isEmpty ? nil : WidgetAction(kind: newKind, target: target)
            }
        )
    }

    var body: some View {
        TextField("Entry text", text: $entry.title)
        Picker("When chosen", selection: kind) {
            Text("Nothing").tag("")
            ForEach(WidgetAction.runnableKinds, id: \.self) { Text(WidgetAction.title(forKind: $0)).tag($0) }
            // A kind a later version saved stays visible, and is skipped when the entry is chosen.
            if let saved = entry.action?.kind, !WidgetAction.runnableKinds.contains(saved) {
                Text(saved).tag(saved)
            }
        }
        if let action = entry.action {
            if let label = WidgetAction.targetLabel(forKind: action.kind) {
                TextField(label, text: Binding(get: { action.target }, set: { entry.action?.target = $0 }))
            }
            if let warning = WidgetAction.warning(forKind: action.kind) {
                Text(warning).font(ThawType.caption).foregroundStyle(ThawInk.supporting)
            }
            if !WidgetAction.runnableKinds.contains(action.kind) {
                // An action from a newer version is kept as saved; this version can't run or edit it.
                Text("This entry’s action needs a newer version of Rebrab. It’s kept as it was saved.")
                    .font(ThawType.caption).foregroundStyle(ThawInk.supporting)
            } else if !AllowedActionCache.isAllowed(action) {
                Text("Rebrab won’t run this as it is. Check the target.")
                    .font(ThawType.caption).foregroundStyle(.red)
            }
        }
        Picker("{value} in the text", selection: Binding(get: { entry.input ?? "" }, set: { entry.input = $0.isEmpty ? nil : $0 })) {
            Text("The step’s own input").tag("")
            ForEach(widget.valueNodes(except: nodeID), id: \.id) { Text($0.name).tag($0.id) }
        }
        Button("Remove Entry", role: .destructive, action: remove)
            .accessibilityLabel("Remove menu entry \(entry.title)")
    }
}

/// The item-image step's fields: which item, from the pictures Rebrab has. The list is read when the step
/// appears, not on every keystroke elsewhere in the editor.
private struct ItemImageEditor: View {
    @Binding var settings: ItemImageSettings
    @State private var identifiers: [String] = []

    var body: some View {
        Picker("Item", selection: $settings.itemIdentifier) {
            Text("Choose an item").tag("")
            // A saved choice stays listed even when Rebrab has no picture of it now.
            if !settings.itemIdentifier.isEmpty, !identifiers.contains(settings.itemIdentifier) {
                Text(settings.itemIdentifier).tag(settings.itemIdentifier)
            }
            ForEach(identifiers, id: \.self) { Text($0).tag($0) }
        }
        // Read off the main actor: the cache file can be large.
        .task { identifiers = await Task.detached { HostItemImageCache.read().keys.sorted() }.value }
        Text(identifiers.isEmpty
            ? "Rebrab has no pictures of menu bar items to use. They appear once Screen Recording is on for Rebrab, app icons are off, and Layout has taken them. Rebrab Widgets never asks for Screen Recording, and until then this step shows a placeholder."
            : "The picture is the one Rebrab keeps for Layout. It updates while Rebrab captures pictures (while Layout, Search or the Rebrab Bar is open, or when a hidden item changes) and otherwise stays as it was last taken. Rebrab Widgets takes no pictures itself.")
            .font(ThawType.caption).foregroundStyle(ThawInk.supporting)
    }
}
