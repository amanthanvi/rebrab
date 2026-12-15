//
//  ControlRow.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// A title with buttons beside it. LabeledContent would give each button the row's title as its name,
/// which hides what the button does from VoiceOver, so the buttons here keep their own labels.
struct ControlRow<Controls: View>: View {
    let title: LocalizedStringKey
    var detail: LocalizedStringKey?
    @ViewBuilder let controls: Controls

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: ThawSpacing.hairline) {
                Text(title)
                if let detail {
                    Text(detail)
                        .font(ThawType.caption)
                        .foregroundStyle(ThawInk.supporting)
                }
            }
            Spacer()
            controls
        }
    }
}
