//
//  ProfileImportModel.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Observation

/// Only a confirmed failure before the first write allows another attempt from this preview.
enum ProfileImportCompletion {
    case notStarted
    case reported(ProfileImportResult)
    case unconfirmed

    static var unconfirmedMessage: String {
        String(localized: "Rebrab couldn’t confirm the import. Check Settings › Profiles before importing again to avoid duplicates.")
    }
}

/// The state of the "Import from another menu bar app" sheet: which source the person
/// picked, what reading it produced, and whether it has been applied.
///
/// Reading is read-only and happens before anything is applied; applying hands the
/// profiles to the profile import path as an export file's contents.
@MainActor
@Observable
final class ProfileImportModel: Identifiable {
    /// Where the person is in the flow.
    enum Stage: Equatable {
        case choosing
        case preview(MenuBarAppImportPreview)
        case applying
        case unconfirmed
        /// `triggerCount` is the trigger drafts now waiting for the Triggers module because of this import, and `note` says
        /// when profiles, shortcuts or triggers were left out.
        case done(profileCount: Int, triggerCount: Int = 0, note: String? = nil)
    }

    typealias Apply = @MainActor (Data, @escaping @MainActor (ProfileImportCompletion) -> Void) -> Void

    /// What the model asks of its surroundings, so tests and previews supply their own.
    struct Services {
        var detect: @MainActor (MenuBarAppImportSource) -> MenuBarAppImportReader.Detection
        var readInstalled: @MainActor (MenuBarAppImportSource, ProfileContent?) throws -> MenuBarAppImport
        var readFile: @MainActor (URL, MenuBarAppImportSource, ProfileContent?) throws -> MenuBarAppImport
        /// Asks the person for a file of the source's kind; nil when they cancel.
        var chooseFile: @MainActor (MenuBarAppImportSource) -> URL?
        var apply: Apply
        var isOnboarding = false
        /// Leaves the trigger drafts for the Triggers module, switched off, and says what it did. Called only once the
        /// profiles are added, or at once for an import that has only triggers.
        var writeTriggerDrafts: @MainActor ([Bartender7TriggerDraft]) -> ImportedTriggerDraftsWriter.WriteResult = { _ in .init() }

        /// Reads this Mac and the chosen files for real; the caller supplies the panel and the profile import.
        static func live(
            chooseFile: @escaping @MainActor (MenuBarAppImportSource) -> URL?,
            apply: @escaping Apply
        ) -> Services {
            Services(
                detect: { MenuBarAppImportReader.detect($0) },
                readInstalled: { try MenuBarAppImportReader.readInstalled($0, base: $1) },
                readFile: { try MenuBarAppImportReader.read(file: $0, as: $1, base: $2) },
                chooseFile: chooseFile,
                apply: apply,
                writeTriggerDrafts: { ImportedTriggerDraftsWriter.write($0) }
            )
        }
    }

    private(set) var stage = Stage.choosing
    private(set) var detections: [MenuBarAppImportSource: MenuBarAppImportReader.Detection] = [:]
    private(set) var source: MenuBarAppImportSource?
    /// What the last attempt to read or apply failed with, in the words the sheet shows.
    var errorMessage: String?
    /// Whether the import has a base setup that supplies settings the other app leaves unspecified.
    /// Only first onboarding may substitute defaults when the current setup is unavailable.
    private(set) var isReady = false

    private let services: Services
    private var result: MenuBarAppImport?
    private var base: ProfileContent?

    init(services: Services) {
        self.services = services
    }

    /// Looks for each source on this Mac.
    func detectSources() {
        for source in MenuBarAppImportSource.allCases {
            detections[source] = services.detect(source)
        }
    }

    /// Takes the current setup. When the app couldn't give it the sheet stays unready and says so.
    func receiveCurrentSetup(_ content: ProfileContent?) {
        guard let content else {
            isReady = false
            if errorMessage == nil {
                errorMessage = String(localized: "Rebrab couldn’t read your current settings, so it can’t import yet. Close this sheet and try again.")
            }
            return
        }
        base = content
        isReady = true
        errorMessage = nil
    }

    func detection(for source: MenuBarAppImportSource) -> MenuBarAppImportReader.Detection {
        detections[source] ?? MenuBarAppImportReader.Detection()
    }

    // MARK: Choosing

    /// Reads the source from this Mac and shows what would come in.
    func chooseInstalled(_ source: MenuBarAppImportSource) {
        guard isReady else { return }
        attempt(source) { try services.readInstalled(source, base) }
    }

    /// Asks for a file and shows what would come in from it.
    func chooseFile(for source: MenuBarAppImportSource) {
        guard isReady, let url = services.chooseFile(source) else { return }
        attempt(source) { try services.readFile(url, source, base) }
    }

    private func attempt(_ source: MenuBarAppImportSource, _ read: () throws -> MenuBarAppImport) {
        errorMessage = nil
        do {
            var result = try read()
            if services.isOnboarding { result.leaveAutomaticSwitchingForReview() }
            self.source = source
            self.result = result
            stage = .preview(MenuBarAppImportPreview(result))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Previewing

    func goBack() {
        guard case .preview = stage else { return }
        errorMessage = nil
        result = nil
        stage = .choosing
    }

    /// Adds the previewed profiles. Nothing is written before this.
    func apply() {
        guard case let .preview(preview) = stage, let result, preview.canApply else { return }
        errorMessage = nil
        // An import with only triggers has no profile to add: its drafts are all there is to write.
        if preview.profileCount == 0 {
            stage = finishImport(result, imported: .init())
            return
        }
        let data: Data
        do {
            data = try result.exportData()
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        stage = .applying
        services.apply(data) { [weak self] completion in
            guard let self, stage == .applying else { return }
            let imported: ProfileImportResult
            switch completion {
            case .notStarted:
                stage = .preview(preview)
                return
            case .unconfirmed:
                stage = .unconfirmed
                return
            case let .reported(report):
                imported = report
            }
            stage = finishImport(result, imported: imported)
        }
    }

    private func finishImport(_ result: MenuBarAppImport, imported: ProfileImportResult) -> Stage {
        var notes = [imported.note].compactMap { $0 }
        var triggerCount = 0
        if imported.stopped {
            if !result.triggerDrafts.isEmpty {
                notes.append(String(localized: "No triggers were added."))
            }
        } else {
            let drafts = result.resolvedDrafts(profileIDs: imported.profileIDs, added: imported.added)
            if drafts.count != result.triggerDrafts.count {
                notes.append(String(localized: "Rebrab couldn’t confirm the new profile IDs. Triggers that switch profiles were skipped."))
            }
            let written = services.writeTriggerDrafts(drafts)
            triggerCount = written.kept
            if let note = written.note { notes.append(note) }
        }
        return .done(profileCount: imported.added, triggerCount: triggerCount, note: notes.isEmpty ? nil : notes.joined(separator: "\n"))
    }
}
