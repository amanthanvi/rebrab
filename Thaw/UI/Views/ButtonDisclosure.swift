//
//  ButtonDisclosure.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// A list that a button opens and closes, used in place of a DisclosureGroup so a click, VoiceOver and a script
/// pressing it all open it. Inside a grouped Form (ThawForm), pressing a DisclosureGroup's triangle through
/// Accessibility does nothing: its value stays 0 and its content never shows. ThawTriggers' ChosenItemsDisclosure is
/// the same control, kept in its package.
struct ButtonDisclosure<Title: View, Content: View>: View {
    @Binding var isExpanded: Bool
    /// What opening it shows, for VoiceOver.
    let hint: Text
    @ViewBuilder let title: () -> Title
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: ThawSpacing.tight) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: ThawSpacing.tight) {
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                    title()
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? Text("Expanded") : Text("Collapsed"))
            .accessibilityHint(hint)
            if isExpanded {
                content()
            }
        }
    }
}
