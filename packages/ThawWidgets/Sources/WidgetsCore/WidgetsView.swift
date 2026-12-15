//
//  WidgetsView.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// The Widgets module's window: the widgets you build, and the one icon that combines readings.
struct WidgetsView: View {
    enum Tab: String, CaseIterable {
        case widgets, icon

        var title: LocalizedStringResource {
            switch self {
            case .widgets: "My Widgets"
            case .icon: "Widget Icon"
            }
        }
    }

    @State private var tab = Tab.widgets

    var body: some View {
        VStack(spacing: 0) {
            Picker("Show", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(ThawSpacing.inset)
            switch tab {
            case .widgets: WidgetListView()
            case .icon: IconBuilderView()
            }
        }
        .frame(width: 520)
        .frame(minHeight: 640)
    }
}
