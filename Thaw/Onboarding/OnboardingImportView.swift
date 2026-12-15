//
//  OnboardingImportView.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import ThawUI

/// The onboarding page shown when another menu bar app's settings are on this Mac: it names the apps and opens
/// the import sheet on what the first would bring over. Importing adds profiles and applies none; Not Now moves on
/// with nothing read beyond finding the apps.
struct OnboardingImportView: View {
    @Environment(AppState.self) private var appState

    /// The apps found, in the import sheet's order.
    let sources: [MenuBarAppImportSource]
    var canImportOverDefaults = false
    let onContinue: () -> Void
    /// Set in the settings process, where the app adds the profiles.
    var remote: SettingsRemote? = .current

    @State private var importModel: ProfileImportModel?
    /// An import finished, so the page only moves on.
    @State private var hasImported = false

    private var names: String {
        sources.map(\.displayName).formatted(.list(type: .and))
    }

    var body: some View {
        OnboardingPage {
            VStack(spacing: 0) {
                Image(systemName: "square.and.arrow.down.on.square")
                    .font(.system(size: 44, weight: .regular))
                    .foregroundStyle(ThawInk.supporting)
                    .accessibilityHidden(true)

                Text("Bring your setup over")
                    .font(ThawType.display)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, ThawSpacing.inset)

                Text("\(Constants.displayName) found settings from \(names) on this Mac. Import them as profiles to see what carries over and what doesn’t before anything is added.")
                    .font(ThawType.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 440)
                    .padding(.top, ThawSpacing.compact)

                Text("\(Constants.displayName) only reads the other app’s settings and never changes them. Imported profiles wait in Settings › Profiles until you apply one.")
                    .font(ThawType.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 420)
                    .padding(.top, ThawSpacing.gutter)
            }
        } footer: {
            OnboardingQuitButton(help: "Quit \(Constants.displayName) without finishing setup")
            Spacer()
            if hasImported {
                OnboardingContinueButton(title: "Continue", action: onContinue)
            } else {
                Button("Not Now", action: onContinue)
                    .help(Text("Continue without importing. You can import later in Settings › Profiles."))
                OnboardingContinueButton(title: "Import…", action: openImport)
                    .accessibilityLabel(Text("Review what would be imported from \(names)"))
            }
        }
        .sheet(item: $importModel) { model in
            ProfileImportSheet(model: model) {
                switch model.stage {
                case .done, .unconfirmed: hasImported = true
                default: break
                }
                importModel = nil
            }
        }
    }

    /// Opens the sheet as the profile page does, then shows what the first app found would bring over.
    private func openImport() {
        let services = OnboardingImportOffer.services(
            chooseFile: { source in Self.chooseFile(for: source) },
            apply: { data, done in
                guard let importModel else { return done(.notStarted) }
                runner(for: importModel).importProfiles(data, then: done)
            }
        )
        let model = ProfileImportModel(services: services)
        model.detectSources()
        importModel = model
        runner(for: model).run(.currentSetup) { [sources] outcome in
            guard importModel === model else { return }
            OnboardingImportOffer.previewFirst(
                sources, in: model, currentSetup: outcome?.currentSetup?.content, canImportOverDefaults: canImportOverDefaults
            )
        }
    }

    /// Failures show in the sheet, which is what the person is looking at.
    private func runner(for model: ProfileImportModel) -> ProfilePageRunner {
        ProfilePageRunner(
            performer: ProfilePagePerformer(profileManager: appState.profileManager, appState: appState),
            remote: remote,
            undoManager: nil,
            errorMessage: Binding(get: { model.errorMessage }, set: { model.errorMessage = $0 })
        )
    }

    private static func chooseFile(for source: MenuBarAppImportSource) -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = MenuBarAppImportReader.fileTypes(for: source)
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = String(localized: "Choose the settings file exported from \(source.displayName).")
        return panel.runModal() == .OK ? panel.url : nil
    }
}

#if DEBUG
    #Preview("Import offer") {
        OnboardingImportView(sources: [.bartender7, .ice], onContinue: { /* Preview only. */ })
            .environment(OnboardingPreview.appState())
            .onboardingPreviewFrame()
    }
#endif
