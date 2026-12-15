//
//  MenuBarSearchResult.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel

/// The heading groups rows for navigation. The location tells the user which section
/// owns a match, even under Recent or Menu Bar Items.
struct MenuBarSearchResult: Identifiable {
    private enum Subject {
        case item(PaletteCandidate)
        case command(SearchCommand)
    }

    private let subject: Subject
    let section: String?

    init(candidate: PaletteCandidate, section: String?) {
        subject = .item(candidate)
        self.section = section
    }

    init(command: SearchCommand, section: String?) {
        subject = .command(command)
        self.section = section
    }

    var item: MenuBarItem? {
        if case let .item(candidate) = subject { candidate.item } else { nil }
    }

    var command: SearchCommand? {
        if case let .command(command) = subject { command } else { nil }
    }

    var title: String {
        switch subject {
        case let .item(candidate): candidate.displayName
        case let .command(command): command.title
        }
    }

    var ownerName: String? {
        if case let .item(candidate) = subject { candidate.subtitle } else { nil }
    }

    /// A section heading already tells the user where an item is.
    var location: String? {
        guard case let .item(candidate) = subject, let name = candidate.section?.localizedName else { return nil }
        return name == section ? nil : name
    }

    var id: MenuBarSearchModel.ItemID {
        switch subject {
        case let .item(candidate): MenuBarSearchModel.ItemID(candidate.item)
        case let .command(command): .command(command.id)
        }
    }
}
