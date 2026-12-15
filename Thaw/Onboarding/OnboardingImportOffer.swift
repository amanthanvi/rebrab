//
//  OnboardingImportOffer.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Onboarding's offer to bring a setup over from another menu bar app found on this Mac (ONB-015). It decides
/// whether the offer page shows and which apps it names. The import itself is the profile page's: the same
/// model and sheet, which read the other app, preview what carries over, and add profiles only when Import is
/// chosen. Nothing is applied, and the other app's settings are only read.
@MainActor
enum OnboardingImportOffer {
    /// Closing the sheet after an unconfirmed write still ends the offer to avoid a duplicate import.
    /// Only a confirmed profile count gives the last page something to review.
    enum Outcome {
        case pending
        case finished
        case profilesAdded

        init(stage: ProfileImportModel.Stage) {
            switch stage {
            case let .done(count, _, _) where count > 0: self = .profilesAdded
            case .done, .unconfirmed: self = .finished
            default: self = .pending
            }
        }
    }

    /// `-RebrabOnboardingImportFixture <file>` (Debug only): the offer finds that file as one app's settings and
    /// reads it instead of this Mac, so a test of the offer never reads a real setup. The app is Bartender 7 unless
    /// `-RebrabOnboardingImportFixtureSource <source>` names another (`bartender6`, `ice`, `thaw`).
    ///
    /// Onboarding usually runs in the settings process, which is started without the app's arguments, so the same
    /// two are read from the environment it inherits: launch with `open --env REBRAB_ONBOARDING_IMPORT_FIXTURE=<file>`.
    static let fixtureArgument = "-RebrabOnboardingImportFixture"
    static let fixtureSourceArgument = "-RebrabOnboardingImportFixtureSource"
    static let fixtureVariable = "REBRAB_ONBOARDING_IMPORT_FIXTURE"
    static let fixtureSourceVariable = "REBRAB_ONBOARDING_IMPORT_FIXTURE_SOURCE"

    /// The apps whose settings can be read straight from this Mac, in the import sheet's order.
    static func sources(in detections: [MenuBarAppImportSource: MenuBarAppImportReader.Detection]) -> [MenuBarAppImportSource] {
        MenuBarAppImportSource.allCases.filter { detections[$0]?.canReadInstalled == true }
    }

    /// The page after the welcome: the offer when an app was found, then access unless it is already granted,
    /// then the last page.
    static func step(afterWelcome offersImport: Bool, skipsAccessStep: Bool) -> ThawOnboardingView.Step {
        if offersImport {
            return .importOffer
        }
        return step(afterImportOffer: skipsAccessStep)
    }

    static func step(afterImportOffer skipsAccessStep: Bool) -> ThawOnboardingView.Step {
        skipsAccessStep ? .done : .access
    }

    /// The fixture standing in for this Mac, if a Debug launch named one in its arguments or environment.
    static func fixture(
        in arguments: [String],
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> (url: URL, source: MenuBarAppImportSource)? {
        #if DEBUG
            let path = TestingLaunchOptions.value(after: fixtureArgument, in: arguments) ?? environment[fixtureVariable]
            guard let path, !path.isEmpty else { return nil }
            let named = TestingLaunchOptions.value(after: fixtureSourceArgument, in: arguments) ?? environment[fixtureSourceVariable]
            let source = named.flatMap(MenuBarAppImportSource.init(rawValue:)) ?? .bartender7
            return (URL(filePath: (path as NSString).expandingTildeInPath), source)
        #else
            return nil
        #endif
    }

    /// What the offer and its sheet read: this Mac, or the launch's fixture in its place. A fixture hides every
    /// app on this Mac, so nothing real is read beside it.
    static func services(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        chooseFile: @escaping @MainActor (MenuBarAppImportSource) -> URL?,
        apply: @escaping ProfileImportModel.Apply
    ) -> ProfileImportModel.Services {
        var services = ProfileImportModel.Services.live(chooseFile: chooseFile, apply: apply)
        services.isOnboarding = true
        guard let fixture = fixture(in: arguments, environment: environment) else { return services }
        services.detect = { source in
            var detection = MenuBarAppImportReader.Detection()
            if source == fixture.source {
                detection.appInstalled = true
                detection.hasSettings = FileManager.default.isReadableFile(atPath: fixture.url.path)
            }
            return detection
        }
        services.readInstalled = { source, base in
            guard source == fixture.source else { throw MenuBarAppImportError.nothingToImport(source) }
            return try MenuBarAppImportReader.read(file: fixture.url, as: source, base: base)
        }
        return services
    }

    /// Reset clears the welcome's seen flag but keeps the completed first-launch flag.
    static func canImportOverDefaults(replayRequested: Bool) -> Bool {
        !replayRequested && !Defaults.bool(forKey: .hasCompletedFirstLaunch) && !Defaults.bool(forKey: .hasSeenOnboarding)
    }

    /// A first launch may import before access. A repeat welcome needs the live setup.
    static func previewFirst(
        _ sources: [MenuBarAppImportSource],
        in model: ProfileImportModel,
        currentSetup: ProfileContent?,
        canImportOverDefaults: Bool
    ) {
        let base = currentSetup ?? (canImportOverDefaults ? Bartender7ProfileTemplate.defaultBase : nil)
        model.receiveCurrentSetup(base)
        guard let first = sources.first else { return }
        model.chooseInstalled(first)
    }
}
