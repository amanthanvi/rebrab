//
//  WidgetEditorView.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// Builds one widget from steps: sources, logic and outputs, each reading from the one before.
struct WidgetEditorView: View {
    @State var widget: WidgetDefinition
    let engine: WidgetEngine
    let close: () -> Void
    @State private var issues: [WidgetIssue] = []

    var body: some View {
        Form {
            ThawSection("Widget") {
                TextField("Name", text: $widget.title)
                TextField("Description", text: $widget.summary)
                Toggle("Show in the menu bar", isOn: $widget.isEnabled)
            }
            ForEach($widget.nodes) { $node in
                NodeEditor(node: $node, widget: widget) {
                    widget = widget.removingNode(node.id)
                }
            }
            ThawSection("Add a step") {
                addMenu("Add Source", kinds: NodeKind.sourceChoices)
                addMenu("Add Logic", kinds: NodeKind.logicChoices)
                addMenu("Add Output", kinds: NodeKind.outputChoices)
            }
            if !issues.isEmpty {
                ThawSection {
                    ForEach(Array(issues.enumerated()), id: \.offset) { _, issue in
                        Text(issue.message).foregroundStyle(.red)
                    }
                }
            }
            ThawSection {
                HStack {
                    Button("Cancel", action: close)
                        .keyboardShortcut(.cancelAction)
                        .accessibilityLabel("Cancel editing")
                    Spacer()
                    Button("Save Widget") {
                        issues = engine.save(widget)
                        if issues.isEmpty { close() }
                    }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityLabel("Save Widget")
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: widget) {
            if !issues.isEmpty { issues = WidgetValidator.issues(in: widget, among: engine.widgets) }
        }
    }

    private func addMenu(_ title: LocalizedStringResource, kinds: [NodeKind]) -> some View {
        Menu(title) {
            ForEach(kinds, id: \.typeName) { kind in
                Button(kind.title) { widget = widget.addingNode(kind).widget }
            }
        }
    }
}

/// One step: its name, settings, what it reads from and, for an output, when it shows.
private struct NodeEditor: View {
    @Binding var node: WidgetNode
    let widget: WidgetDefinition
    let remove: () -> Void

    var body: some View {
        ThawSection(header: { Text(verbatim: "\(node.name) · \(node.kind.title)") }, content: {
            TextField("Step name", text: $node.name)
            NodeSettingsEditor(node: $node, widget: widget)
            ForEach(Array(node.kind.inputLabels.enumerated()), id: \.offset) { index, label in
                Picker(label, selection: input(index)) {
                    Text("Nothing").tag("")
                    ForEach(widget.valueNodes(except: node.id), id: \.id) { Text($0.name).tag($0.id) }
                }
            }
            if node.kind.category == .output {
                Picker("Show only when", selection: Binding(get: { node.gate ?? "" }, set: { node.gate = $0.isEmpty ? nil : $0 })) {
                    Text("Always").tag("")
                    ForEach(widget.valueNodes(except: node.id), id: \.id) { Text($0.name).tag($0.id) }
                }
            }
            Button("Remove “\(node.name)”", role: .destructive, action: remove)
                .accessibilityLabel("Remove step \(node.name)")
        })
    }

    private func input(_ index: Int) -> Binding<String> {
        Binding(
            get: { node.inputs.indices.contains(index) ? node.inputs[index] : "" },
            set: { value in
                while node.inputs.count <= index { node.inputs.append("") }
                node.inputs[index] = value
            }
        )
    }
}

extension WidgetDefinition {
    /// The steps another step can read from.
    func valueNodes(except id: String) -> [WidgetNode] {
        nodes.filter { $0.id != id && ($0.kind.category == .source || $0.kind.category == .logic) }
    }
}
