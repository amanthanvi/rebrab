//
//  ActionTargetEditor.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI
import UniformTypeIdentifiers

extension MenuEntry {
    /// A new action starts with a fresh target. A path intended for a document must
    /// never become the target of a program or an unrelated action.
    mutating func chooseAction(_ kind: String) {
        guard action?.kind != kind else { return }
        let initial = WidgetAction.choices(forKind: kind).first?.id ?? ""
        action = kind.isEmpty ? nil : WidgetAction(kind: kind, target: initial)
    }
}

extension WidgetAction {
    struct Choice: Identifiable {
        let id: String
        let title: String
    }

    static func choices(forKind kind: String) -> [Choice] {
        let toggle = Choice(id: "toggle", title: String(localized: "Toggle"))
        switch kind {
        case appearance:
            return [toggle, Choice(id: "light", title: String(localized: "Light")), Choice(id: "dark", title: String(localized: "Dark"))]
        case mute:
            return [toggle, Choice(id: "mute", title: String(localized: "Mute")), Choice(id: "unmute", title: String(localized: "Unmute"))]
        case desktopIcons:
            return [toggle, Choice(id: "hide", title: String(localized: "Hide")), Choice(id: "show", title: String(localized: "Show"))]
        default:
            return []
        }
    }

    /// Older entries saved a toggle as an empty target.
    var pickerSelection: String { target.isEmpty ? "toggle" : target.lowercased() }
}

struct ActionTargetEditor: View {
    @Binding var action: WidgetAction
    @State private var choosingFile = false

    var body: some View {
        let choices = WidgetAction.choices(forKind: action.kind)
        if !choices.isEmpty {
            Picker("Change", selection: Binding(get: { action.pickerSelection }, set: { action.target = $0 })) {
                ForEach(choices) { choice in Text(choice.title).tag(choice.id) }
                if !choices.contains(where: { $0.id == action.pickerSelection }) {
                    Text(verbatim: action.target).tag(action.pickerSelection)
                }
            }
        } else if action.kind == WidgetAction.performShortcut {
            ShortcutEditor(target: $action.target)
        } else if let label = WidgetAction.targetLabel(forKind: action.kind) {
            TextField(label, text: $action.target)
            if action.kind == WidgetAction.openFile || action.kind == WidgetAction.runScript {
                let kind = action.kind
                Button(kind == WidgetAction.runScript ? "Choose Program" : "Choose File or App…") { choosingFile = true }
                    .fileImporter(isPresented: $choosingFile, allowedContentTypes: kind == WidgetAction.runScript ? [.item] : [.item, .folder]) { result in
                        guard case let .success(url) = result, action.kind == kind else { return }
                        if kind == WidgetAction.runScript {
                            action.chooseProgram(url)
                        } else {
                            action.target = url.path
                        }
                    }
                if kind == WidgetAction.runScript {
                    Text("For one-click use, choose the program here, then select this entry under Primary click. Choose it again after the file changes or Widgets restarts.")
                        .font(ThawType.caption).foregroundStyle(ThawInk.supporting)
                }
            }
        }
    }
}

private struct ShortcutEditor: View {
    @Binding var target: String

    var body: some View {
        Picker("Key", selection: Binding(get: { KeyboardShortcut.editing(target).key }, set: { key in update { $0.key = key } })) {
            Text("Choose a key").tag("")
            ForEach(KeyboardShortcut.keyNames, id: \.self) { key in
                Text(verbatim: key.uppercased()).tag(key)
            }
        }
        LabeledContent("Modifiers") {
            ForEach(KeyboardShortcut.Modifier.allCases, id: \.self) { modifier in
                Toggle(modifier.symbol, isOn: selected(modifier))
                    .toggleStyle(.button)
                    .accessibilityLabel(modifier.name)
                    .help(modifier.name)
            }
        }
        if let shortcut = KeyboardShortcut.parse(target) {
            LabeledContent("Shortcut", value: shortcut.displayText)
        } else {
            Text("Use Command, Control or Option with a typing key. Arrow and function keys can be used alone.")
                .font(ThawType.caption).foregroundStyle(ThawInk.supporting)
        }
    }

    private func selected(_ modifier: KeyboardShortcut.Modifier) -> Binding<Bool> {
        Binding(
            get: { KeyboardShortcut.editing(target).modifiers.contains(modifier) },
            set: { selected in
                update {
                    if selected { $0.modifiers.insert(modifier) } else { $0.modifiers.remove(modifier) }
                }
            }
        )
    }

    private func update(_ edit: (inout KeyboardShortcut) -> Void) {
        var draft = KeyboardShortcut.editing(target)
        edit(&draft)
        target = draft.text
    }
}

private extension KeyboardShortcut.Modifier {
    var name: String {
        switch self {
        case .command: String(localized: "Command")
        case .control: String(localized: "Control")
        case .option: String(localized: "Option")
        case .shift: String(localized: "Shift")
        }
    }
}
