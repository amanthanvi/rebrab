//
//  NotchExtensionPoints.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// An action a shortcut can run. The ID is stored with the shortcut, so it never changes.
public struct NotchHotkeyAction: Identifiable {
    public var id: String
    public var title: String
    public var perform: @MainActor () -> Void

    public init(id: String, title: String, perform: @escaping @MainActor () -> Void) {
        self.id = id
        self.title = title
        self.perform = perform
    }
}

/// A command in Rebrab's menu.
public struct NotchMenuCommand: Identifiable {
    public var id: String
    public var title: String
    public var perform: @MainActor () -> Void

    public init(id: String, title: String, perform: @escaping @MainActor () -> Void) {
        self.id = id
        self.title = title
        self.perform = perform
    }
}

/// One Quick Search result from a module's scope.
public struct NotchSearchResult: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var subtitle: String?
    public var systemImage: String?

    public init(id: String, title: String, subtitle: String? = nil, systemImage: String? = nil) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
    }
}

/// A line in About › Acknowledgements.
public struct NotchAcknowledgement: Hashable, Sendable {
    public var text: String
    public var url: URL?

    public init(text: String, url: URL? = nil) {
        self.text = text
        self.url = url
    }
}
