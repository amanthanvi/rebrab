//
//  ProfileApplyNoticeSection.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// Keeps the outcome of a profile switch available when its caller was automatic.
struct ProfileApplyNoticeSection: View {
    let notice: ProfileApplyCoordinator.Notice
    let isApplying: Bool
    let applyAgain: () -> Void
    let dismiss: () -> Void

    var body: some View {
        ThawSection {
            Text(notice.profileName)
        } content: {
            Text(notice.message)
            HStack {
                if notice.canApplyAgain {
                    Button("Apply Again", action: applyAgain)
                        .buttonStyle(.settingsGlass)
                        .disabled(isApplying)
                }
                Button("Dismiss", action: dismiss)
                    .buttonStyle(.settingsGlass)
            }
        }
    }
}
