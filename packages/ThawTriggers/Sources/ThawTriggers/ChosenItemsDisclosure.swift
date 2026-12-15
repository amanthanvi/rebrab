//
//  ChosenItemsDisclosure.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// When the trigger editor's list of items to show starts open.
enum ChosenItemsList {
    /// Open when the trigger already shows chosen items, so they're in view; closed otherwise.
    static func startsExpanded(chosenCount: Int) -> Bool {
        chosenCount > 0
    }
}

/// The trigger editor's "Show chosen items" list. A button opens and closes it, so a click, VoiceOver
/// and a script pressing it all work; the DisclosureGroup it replaces gave AX nothing to press.
///
/// Whether it starts open is read once, when the editor appears: unchecking the last chosen item
/// doesn't close the list under the pointer before the user checks another.
struct ChosenItemsDisclosure<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @State private var isExpanded: Bool

    init(startsExpanded: Bool, @ViewBuilder content: @escaping () -> Content) {
        _isExpanded = State(initialValue: startsExpanded)
        self.content = content
    }

    var body: some View {
        Button {
            isExpanded.toggle()
        } label: {
            HStack(spacing: ThawSpacing.tight) {
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .accessibilityHidden(true)
                Text("Show chosen items")
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isExpanded ? Text("Expanded") : Text("Collapsed"))
        .accessibilityHint(Text("Lists the menu bar items this trigger can show"))
        if isExpanded {
            content()
        }
    }
}
