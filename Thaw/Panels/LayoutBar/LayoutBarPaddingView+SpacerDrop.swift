//
//  LayoutBarPaddingView+SpacerDrop.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

extension LayoutBarPaddingView {
    func postAssignmentRefusal(for item: MenuBarItem, experimentalSystemItemHiding: Bool) {
        guard let appState = container.appState else { return }
        MenuBarSearchItemActions.postAssignmentRefusal(for: item, to: container.section, experimentalSystemItemHiding: experimentalSystemItemHiding, appState: appState)
    }
}
