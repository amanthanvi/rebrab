//
//  ProfileSettingsPane+FileChoosers.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import UniformTypeIdentifiers

extension ProfileSettingsPane {
    /// The panels the page opens to choose a file. Tests supply their own, so none opens.
    struct FileChoosers {
        var save: @MainActor (_ suggestedName: String) -> URL? = { suggestedName in
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = suggestedName
            panel.canCreateDirectories = true
            return panel.runModal() == .OK ? panel.url : nil
        }

        var open: @MainActor () -> URL? = {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.json]
            panel.allowsMultipleSelection = false
            panel.canChooseDirectories = false
            return panel.runModal() == .OK ? panel.url : nil
        }

        /// Asks for another menu bar app's settings file, of one of the kinds given; nil when cancelled.
        var openSetup: @MainActor (_ types: [UTType], _ appName: String) -> URL? = { types, appName in
            let panel = NSOpenPanel()
            panel.allowedContentTypes = types
            panel.allowsMultipleSelection = false
            panel.canChooseDirectories = false
            panel.message = String(localized: "Choose the settings file exported from \(appName).")
            return panel.runModal() == .OK ? panel.url : nil
        }
    }
}

extension ProfileSettingsPane {
    func exportProfile(id: UUID, name: String) {
        let safeName = name.replacingOccurrences(of: "/", with: "-")
        guard let url = fileChoosers.save("\(safeName).json") else { return }
        runner.run(.export(id: id)) { write($0, to: url) }
    }

    func exportAllProfiles() {
        runner.run(.export(id: nil)) { outcome in
            guard outcome != nil, let url = fileChoosers.save("\(Constants.displayName) Profiles.json") else { return }
            write(outcome, to: url)
        }
    }

    /// Writes an export where the person chose, from the process whose panel they chose it in.
    private func write(_ outcome: ProfilePageOutcome?, to url: URL) {
        guard let outcome, let exported = outcome.exported else { return }
        do {
            try exported.write(to: url, options: .atomic)
            if let notice = outcome.notice {
                errorMessage = notice
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func importProfile() {
        fileChoosers.importProfile(using: runner) { importNotice = $0 }
    }
}

extension ProfileSettingsPane.FileChoosers {
    func importProfile(using runner: ProfilePageRunner, notice: @escaping @MainActor (String) -> Void) {
        guard let url = open() else { return }
        do {
            try runner.importProfiles(ProfileImportPolicy.read(url)) { completion in
                switch completion {
                case .notStarted:
                    break // The runner already showed the failure.
                case .unconfirmed:
                    notice(ProfileImportCompletion.unconfirmedMessage)
                case let .reported(imported):
                    let summary = AttributedString(localized: "^[\(imported.added) profile](inflect: true) added.")
                    notice([String(summary.characters), imported.note].compactMap { $0 }.joined(separator: "\n"))
                }
            }
        } catch {
            runner.errorMessage.wrappedValue = error.localizedDescription
        }
    }
}
