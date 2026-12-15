//
//  TogglePills.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

// Adapted by Rebrab contributors in 2026 from ThawUI 1.5.3's ThawTogglePills.swift
// (https://github.com/thaw-app/ThawUI, GPL-3.0), to fix its accessibility (#356). It draws the same.

/// Switches that turn on and off independently, in the capsule a ThawPillPicker
/// draws, for a row where several choices can be on at once.
///
/// Use this, not ThawUI's ThawTogglePills: in a grouped Form, as Settings draws its rows, that one's
/// pills can't be pressed by VoiceOver or any accessibility client (#356). See TogglePillStyle.
struct TogglePills<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        HStack(spacing: TogglePillStyle.spacing) {
            content
        }
        .toggleStyle(TogglePillStyle())
        .padding(TogglePillStyle.inset)
        .thawGlass(.control, in: Capsule(style: .continuous))
        .accessibilityElement(children: .contain)
    }
}

/// One switch drawn as a ThawPillPicker segment: filled and heavier while on.
///
/// The pill is a plain Button that accessibility reads as a toggle, through the toggle trait; SwiftUI
/// then reports its on or off value itself, in the user's language. ThawUI's version replaces the
/// Button's accessibility with a represented Toggle instead, and inside a grouped Form that element
/// has no press action, so pressing it does nothing (#356).
struct TogglePillStyle: ToggleStyle {
    // ThawCapsuleSegments.Sizing.fitted(showsTitles: true) in ThawUI 1.5.3, which ThawUI keeps internal.
    static let spacing = ThawSpacing.hairline
    static let inset = ThawSpacing.capsuleInset
    static let horizontalPadding = ThawSpacing.row
    static let minWidth: CGFloat = 28
    static let minHeight: CGFloat = 24

    func makeBody(configuration: Configuration) -> some View {
        let isOn = configuration.isOn
        let shape = Capsule(style: .continuous)
        return Button {
            configuration.isOn.toggle()
        } label: {
            configuration.label
                .font(ThawType.body.weight(isOn ? .semibold : .regular))
                .foregroundStyle(isOn ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.horizontal, Self.horizontalPadding)
                .frame(minWidth: Self.minWidth, minHeight: Self.minHeight)
                .thawSelectedFill(isOn, in: shape)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .thawSelectionCue(isSelected: isOn, in: shape)
        .accessibilityAddTraits(.isToggle)
    }
}

#if DEBUG
    private struct TogglePillsPreview: View {
        @State private var mon = true
        @State private var tue = false
        @State private var wed = true

        var body: some View {
            VStack(alignment: .leading, spacing: 16) {
                TogglePills {
                    Toggle(isOn: $mon) { Text(verbatim: "Mon") }
                    Toggle(isOn: $tue) { Text(verbatim: "Tue") }
                    Toggle(isOn: $wed) { Text(verbatim: "Wed") }
                }
                TogglePills {
                    Toggle(isOn: .constant(true)) { Text(verbatim: "Disabled on") }
                    Toggle(isOn: .constant(false)) { Text(verbatim: "Disabled off") }
                }
                .disabled(true)
            }
            .padding()
        }
    }

    #Preview("Toggle pills") {
        TogglePillsPreview()
    }
#endif
