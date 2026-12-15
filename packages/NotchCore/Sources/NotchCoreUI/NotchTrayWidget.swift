//
//  NotchTrayWidget.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI

/// How a tray widget is drawn (NS-SURF-028, 029). Each side of the tray's Widgets page has its
/// own; a widget follows what applies to it and ignores the rest.
public struct NotchTrayWidgetStyle: Equatable, Sendable {
    /// A background gradient from the widget's own colours, such as the artwork's.
    public var showsGradient: Bool
    /// The title alone, without the line under it.
    public var showsSimpleTitle: Bool
    /// The widget's controls, such as play and pause, where it has them.
    public var showsControls: Bool

    public init(showsGradient: Bool = true, showsSimpleTitle: Bool = false, showsControls: Bool = true) {
        self.showsGradient = showsGradient
        self.showsSimpleTitle = showsSimpleTitle
        self.showsControls = showsControls
    }
}

/// A widget a module offers for one side of the tray's Widgets page (NS-SURF-008), such as
/// Now Playing's music widget. The user picks one for each side in Settings.
public struct NotchTrayWidget: Identifiable {
    /// Unique within the module, and stored in the user's choice: never renamed.
    public var key: String
    public var title: String
    public var systemImage: String
    public var content: (NotchTrayWidgetStyle) -> AnyView

    public var id: String {
        key
    }

    public init(key: String, title: String, systemImage: String, content: @escaping (NotchTrayWidgetStyle) -> AnyView) {
        self.key = key
        self.title = title
        self.systemImage = systemImage
        self.content = content
    }
}
