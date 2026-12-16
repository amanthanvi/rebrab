//
//  WidgetListView.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// The widgets tab: active and inactive widgets with enable, disable, edit and delete, and the
/// editor when one is open.
struct WidgetListView: View {
    @State private var engine = WidgetEngine.shared
    @State private var draft: WidgetDefinition?
    @State private var pendingDelete: WidgetDefinition?

    var body: some View {
        if let editing = draft {
            WidgetEditorView(widget: editing, engine: engine) { draft = nil }
        } else {
            list
        }
    }

    private var list: some View {
        Form {
            ThawSection("Widgets") {
                VStack(alignment: .leading, spacing: ThawSpacing.base) {
                    Text("Build a menu bar item from readings, logic and outputs, with no code.")
                    Text("Each widget is its own item in the menu bar. Move it in Layout like any other item.")
                        .font(ThawType.caption)
                        .foregroundStyle(ThawInk.supporting)
                }
                if let reason = engine.readOnlyReason {
                    Text(reason.message)
                        .font(ThawType.caption)
                        .foregroundStyle(.red)
                }
                Button("New Widget…") {
                    let title = WidgetValidator.uniqueTitle(String(localized: "New Widget"), among: engine.widgets)
                    draft = WidgetDefinition(title: title)
                }
                .accessibilityLabel("New Widget")
                .disabled(engine.readOnlyReason != nil)
                Menu("Start from a template") {
                    ForEach(WidgetTemplate.available(), id: \.self) { template in
                        Button(template.title) { draft = template.draft(among: engine.widgets) }
                    }
                }
                .disabled(engine.readOnlyReason != nil)
            }
            ThawSection("Active") {
                if engine.activeWidgets.isEmpty {
                    Text("No active widgets.").foregroundStyle(ThawInk.supporting)
                }
                ForEach(engine.activeWidgets) { row($0) }
            }
            ThawSection("Inactive") {
                if engine.inactiveWidgets.isEmpty {
                    Text("No inactive widgets.").foregroundStyle(ThawInk.supporting)
                }
                ForEach(engine.inactiveWidgets) { row($0) }
            }
            if engine.unreadableCount > 0 {
                ThawSection {
                    Text("Rebrab couldn’t load ^[\(engine.unreadableCount) widget](inflect: true) and kept the saved data unchanged.")
                        .font(ThawType.caption)
                        .foregroundStyle(ThawInk.supporting)
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            "Delete this widget?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            presenting: pendingDelete
        ) { widget in
            Button("Delete \(widget.title)", role: .destructive) { engine.delete(widgetID: widget.id) }
            Button("Cancel", role: .cancel) {}
        } message: { widget in
            Text("“\(widget.title)” and its menu bar item will be removed. This can’t be undone.")
        }
    }

    private func row(_ widget: WidgetDefinition) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(widget.title)
                if !widget.summary.isEmpty {
                    Text(widget.summary).font(ThawType.caption).foregroundStyle(ThawInk.supporting)
                }
                if widget.nodes.contains(where: \.scriptNeedsSelection) {
                    Text("Script paused. Edit this widget to choose the program again.")
                        .font(ThawType.caption).foregroundStyle(.orange)
                }
            }
            Spacer()
            Button(widget.isEnabled ? "Disable" : "Enable") {
                engine.setEnabled(!widget.isEnabled, widgetID: widget.id)
            }
            .disabled(engine.readOnlyReason != nil)
            .accessibilityLabel(widget.isEnabled ? "Disable \(widget.title)" : "Enable \(widget.title)")
            Button("Edit…") { draft = widget }
                .disabled(engine.readOnlyReason != nil)
                .accessibilityLabel("Edit \(widget.title)")
            Button("Delete…", role: .destructive) { pendingDelete = widget }
                .disabled(engine.readOnlyReason != nil)
                .accessibilityLabel("Delete \(widget.title)")
        }
        .accessibilityElement(children: .contain)
    }
}

private extension WidgetNode {
    var scriptNeedsSelection: Bool {
        guard case let .script(settings) = kind else { return false }
        return !settings.hasCurrentSelection
    }
}
