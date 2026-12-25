//
//  UnreadableLayoutDataNotice.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import ThawUI

/// #460: Layout's notice while saved groups or folders can't be read, which keeps every group and folder edit from being
/// saved, with Set Aside… (GroupFolders+SetAside). Shown in the Layout pane and window, the two screens whose bars hold
/// the group menus; both run in the app's own process, where the folders are. Names no group, folder or app.
struct UnreadableLayoutDataNotice: View {
    @Environment(AppState.self) private var appState
    @State private var confirms = false
    @State private var errorMessage: String?
    @State private var copy: URL?

    var body: some View {
        let folders = appState.groupFolders
        let parts = folders.unreadableParts
        if !parts.isEmpty || copy != nil {
            VStack(alignment: .leading, spacing: ThawSpacing.inset) {
                if !parts.isEmpty {
                    notice(parts: parts, newer: folders.groupsSavedByNewerVersion)
                    if let errorMessage {
                        Text(errorMessage)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if let copy {
                    Self.copied(copy)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .alert("Set aside the group and folder data \(Constants.displayName) can't read?", isPresented: $confirms) {
                Button("Set Aside") { setAside(folders) }
                Button("Cancel", role: .cancel) {
                    // Closing the alert is all Cancel does; the saved data stays as it is.
                }
            } message: {
                Text(verbatim: Self.confirmation(parts: parts, newer: folders.groupsSavedByNewerVersion).joined(separator: " "))
            }
        }
    }

    private func notice(parts: [GroupFolders.UnreadablePart], newer: Bool) -> some View {
        let message = Self.message(groupsUnreadable: parts.contains(.groups), newer: newer)
        return SettingsWarningPill(
            title: newer ? "A newer version of \(Constants.displayName) saved your groups" : "Can't read your saved groups or folders",
            message: LocalizedStringResource(String.LocalizationValue(message)),
            systemImage: "exclamationmark.triangle.fill",
            tint: .orange,
            actionTitle: "Set Aside…"
        ) {
            errorMessage = nil
            confirms = true
        }
    }

    static func copied(_ url: URL) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: ThawSpacing.compact) {
            Text("Set aside. The copy is in the SetAside folder in ~/Library/Application Support/Rebrab.")
                .font(ThawType.footnote)
                .foregroundStyle(ThawInk.supporting)
                .fixedSize(horizontal: false, vertical: true)
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                .buttonStyle(.settingsGlass)
        }
    }

    private func setAside(_ folders: GroupFolders) {
        do {
            copy = try folders.setAsideUnreadable()
            errorMessage = nil
        } catch {
            errorMessage = Self.failure(error)
        }
    }

    /// The notice's text: a newer version first, then why nothing is saved, then the folder icons a group store keeps off.
    static func message(groupsUnreadable: Bool, newer: Bool) -> String {
        var sentences = [
            newer
                ? String(localized: "Open that version to change them. Until then \(Constants.displayName) won't change groups or folders here, so it never saves over them.")
                : String(localized: "\(Constants.displayName) won't change groups or folders until you set aside what it can't read, so it never saves over it. A newer version of \(Constants.displayName) may have saved it."),
        ]
        if groupsUnreadable {
            sentences.append(String(localized: "Folder icons aren't on the menu bar while \(Constants.displayName) can't read your groups."))
        }
        return sentences.joined(separator: " ")
    }

    /// What Set Aside does to each part, then that nothing puts the copy back.
    static func confirmation(parts: [GroupFolders.UnreadablePart], newer: Bool) -> [String] {
        var sentences: [String] = []
        for part in parts {
            switch part {
            case .groups:
                sentences.append(String(localized: "Your saved item groups are copied and replaced with the groups Layout shows now. Folders go with their groups: their icons, styles and notes are removed, and items stay in the sections they're in."))
                sentences.append(String(localized: "To keep the groups a profile has, apply that profile first."))
                if newer {
                    sentences.append(String(localized: "If you open the newer version later, it won't have these groups either."))
                }
            case .folderList:
                sentences.append(String(localized: "Folders that can't be read become plain groups: their icons go, and their items stay in Hidden."))
            case .folderStyles:
                sentences.append(String(localized: "Folder icons that can't be read go back to the folder symbol."))
            case .folderNotes:
                sentences.append(String(localized: "Turning off a folder whose notes can't be read leaves its items where they are."))
            }
        }
        sentences.append(String(localized: "\(Constants.displayName) keeps a copy but can't put it back for you."))
        return sentences
    }

    /// Why Set Aside changed nothing.
    static func failure(_ error: any Error) -> String {
        switch error as? GroupFolders.SetAsideRefusal {
        case .settingsProcess?, .notStarted?:
            String(localized: "\(Constants.displayName) can set this aside only once it has started. Nothing was changed.")
        case .nothingUnreadable?:
            String(localized: "Everything can be read now. Nothing was changed.")
        case nil:
            String(localized: "\(Constants.displayName) couldn't make a complete copy, so it changed nothing. The copy needs every folder picture to be readable and the SetAside folder in ~/Library/Application Support/Rebrab to be writable.")
        }
    }
}
