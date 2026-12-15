//
//  ProfileSettingsPane+AppImport.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI

extension ProfileSettingsPane {
    /// Opens the import sheet. The current setup is fetched while it opens, because an
    /// import lays the other app's settings over it.
    func openAppImport() {
        let model = ProfileImportModel(services: .live(
            chooseFile: { source in fileChoosers.openSetup(MenuBarAppImportReader.fileTypes(for: source), source.displayName) },
            apply: { data, done in
                importRunner(for: appImport).importProfiles(data, then: done)
            }
        ))
        model.detectSources()
        appImport = model
        importRunner(for: model).run(.currentSetup) { outcome in
            model.receiveCurrentSetup(outcome?.currentSetup?.content)
        }
    }

    /// A runner whose failures show in the import sheet, which is what the person is looking at.
    private func importRunner(for model: ProfileImportModel?) -> ProfilePageRunner {
        guard let model else { return runner }
        return ProfilePageRunner(
            performer: ProfilePagePerformer(profileManager: profileManager, appState: appState),
            remote: remote,
            undoManager: nil,
            errorMessage: Binding(get: { model.errorMessage }, set: { model.errorMessage = $0 })
        )
    }
}
