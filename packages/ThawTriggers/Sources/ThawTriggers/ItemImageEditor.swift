//
//  ItemImageEditor.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI
import TriggersCore

/// Actions and image conditions use the same exact identifiers, even when two icons
/// have the same app name. Keep an unavailable selection so an edit needn't lose it.
struct TriggerItemChoices {
    let targets: [ItemTarget]
    private let duplicated: Set<String>
    private let available: Set<String>

    init(_ items: [ThawItem], including selected: [ItemTarget]) {
        var seen = Set<String>()
        let listed = items.filter { !$0.id.isEmpty && !$0.name.isEmpty && seen.insert($0.id).inserted }
            .map { ItemTarget(id: $0.id, name: $0.name) }
        available = seen
        targets = (listed + selected.filter { seen.insert($0.id).inserted }).sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        duplicated = Set(Dictionary(grouping: targets, by: \.name).filter { $0.value.count > 1 }.keys)
    }

    func label(for target: ItemTarget) -> String {
        let name = duplicated.contains(target.name) ? String(localized: "\(target.name) (\(target.id))") : target.name
        return available.contains(target.id) ? name : String(localized: "\(name) (unavailable)")
    }

    func matching(_ query: String) -> [ItemTarget] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? targets : targets.filter {
            $0.name.localizedCaseInsensitiveContains(text) || $0.id.localizedCaseInsensitiveContains(text)
        }
    }
}

struct ItemImageEditor: View {
    @Binding var value: ItemImageCondition
    let manager: TriggersManager
    let itemSource: ThawItemSource

    private var choices: TriggerItemChoices {
        TriggerItemChoices(itemSource.items, including: [value.item].compactMap { $0 })
    }

    private var selection: Binding<String?> {
        Binding(
            get: { value.item?.id },
            set: { id in
                if value.item?.id != id {
                    value.item = choices.targets.first { $0.id == id }
                    value.reference = nil
                }
            }
        )
    }

    var body: some View {
        let options = choices
        Picker("Watch icon", selection: selection) {
            Text("Choose an item").tag(String?.none)
            ForEach(options.targets) { target in
                Text(options.label(for: target)).tag(String?.some(target.id))
            }
        }
        Button("Refresh Items") { itemSource.refresh() }
        Picker("When the icon", selection: $value.mode) {
            Text("Changes").tag(ItemImageCondition.Mode.changed)
            Text("Matches the saved icon").tag(ItemImageCondition.Mode.matches)
            Text("Differs from the saved icon").tag(ItemImageCondition.Mode.differs)
        }
        .onChange(of: value.mode) {
            if value.mode == .changed { value.reference = nil }
        }
        if value.mode == .changed {
            Text("A change counts for 10 seconds. The first reading establishes the starting icon.")
                .font(ThawType.caption)
        } else {
            Button(value.reference == nil ? "Save Current Icon" : "Replace Saved Icon") {
                if let digest = current { value.reference = digest }
            }
            .disabled(current == nil)
            Text("Rebrab keeps a fingerprint of this icon. It does not save a picture in the trigger.")
                .font(ThawType.caption)
        }
        Text("A preview or enabled trigger checks this icon every 5 seconds while it is visible. macOS may show its recording indicator even with the window closed.")
            .font(ThawType.caption)
            .foregroundStyle(ThawInk.supporting)
        if current == nil {
            if let item = value.item {
                Button("Preview Icon Changes") { manager.previewImage(item) }
                    .disabled(!manager.areTriggersOn || manager.waitingForHost || manager.isPausedForZen)
            }
            Text("Turn triggers on, allow Rebrab to record the screen and show the item in the menu bar. A preview ends when you close this editor.")
                .font(ThawType.caption)
                .foregroundStyle(ThawInk.supporting)
        }
    }

    private var current: Data? {
        value.item.flatMap { manager.imageReference(for: $0.id) }
    }
}
