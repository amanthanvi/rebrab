//
//  OnboardingView.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// The window is this wide and as tall as the page it shows.
enum ThawOnboardingWindowMetrics {
    static let width: CGFloat = 520
}

nonisolated enum OnboardingMode {
    /// A first onboarding starts in Simple Mode; a replay, or an upgrade from an earlier tour, keeps the mode in use.
    static func simpleMode(current: Bool, hasSeenOnboarding: Bool) -> Bool {
        hasSeenOnboarding ? current : true
    }
}

/// Reviewing profiles and organizing open All Settings. Neither changes the menu bar by itself.
nonisolated enum OnboardingDestination: String, Codable, Sendable {
    case settings
    case profiles
    case organize
}

/// Welcome, an optional import offer, access, where hidden items open and how to use Rebrab. Importing adds profiles without applying them.
struct ThawOnboardingView: View {
    enum Step {
        case welcome
        case importOffer
        case access
        case placement
        case done
    }

    @State private var step: Step
    /// The apps the offer names, found when the flow opens.
    @State private var importSources: [MenuBarAppImportSource]?
    @State private var importOutcome = OnboardingImportOffer.Outcome.pending
    /// Asked once per opening, though losing access can bring the access step back after it.
    @State private var hasPlaced = false
    @Environment(AppState.self) private var appState

    private let skipsAccessStep: Bool
    private let canImportOverDefaults: Bool
    private let detectImportSources: @MainActor () -> [MenuBarAppImportSource]
    private let onFinish: (OnboardingDestination) -> Void

    /// - Parameters:
    ///   - skipsAccessStep: Goes from the welcome straight to the last page when access is already granted.
    ///   - startingStep: The screen the flow opens on, welcome for every real launch.
    ///   - detectImportSources: The other menu bar apps whose settings are on this Mac; by default this Mac's,
    ///     or a Debug launch's fixture. Tests and previews pass their own.
    ///   - onFinish: Called when the user finishes the welcome screens.
    init(
        skipsAccessStep: Bool,
        canImportOverDefaults: Bool = false,
        startingStep: Step = .welcome,
        detectImportSources: @escaping @MainActor () -> [MenuBarAppImportSource] = ThawOnboardingView.importSourcesOnThisMac,
        onFinish: @escaping (OnboardingDestination) -> Void
    ) {
        self.skipsAccessStep = skipsAccessStep
        self.canImportOverDefaults = canImportOverDefaults
        _step = State(initialValue: startingStep)
        self.detectImportSources = detectImportSources
        self.onFinish = onFinish
    }

    static func importSourcesOnThisMac() -> [MenuBarAppImportSource] {
        let services = OnboardingImportOffer.services(chooseFile: { _ in nil }, apply: { _, done in done(.notStarted) })
        let detections = Dictionary(uniqueKeysWithValues: MenuBarAppImportSource.allCases.map { ($0, services.detect($0)) })
        return OnboardingImportOffer.sources(in: detections)
    }

    /// The question comes just before the last page, unless displays already differ, which it would undo.
    private func advance(to next: Step) {
        let asks = next == .done && !hasPlaced && appState.settings.displaySettings.suggestedPlacement != nil
        step = asks ? .placement : next
    }

    var body: some View {
        ZStack {
            switch step {
            case .welcome:
                OnboardingWelcomeView(onContinue: {
                    advance(to: OnboardingImportOffer.step(afterWelcome: importSources?.isEmpty == false, skipsAccessStep: skipsAccessStep))
                })
                .transition(.opacity)
            case .importOffer:
                OnboardingImportView(sources: importSources ?? [], canImportOverDefaults: canImportOverDefaults) { outcome in
                    importOutcome = outcome
                    advance(to: OnboardingImportOffer.step(afterImportOffer: skipsAccessStep))
                }
                .transition(.opacity)
            case .access:
                ThawPermissionsView(mode: .onboarding) { advance(to: .done) }
                    .transition(.opacity)
            case .placement:
                HiddenItemsPlacementPage(isSetup: true) {
                    hasPlaced = true
                    step = .done
                }
                .transition(.opacity)
            case .done:
                OnboardingDoneView(importOutcome: importOutcome, onAccessLost: { step = .access }, onFinish: onFinish)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onboardingStepAnimation(value: step)
        // Read once per opening, before the welcome's Continue can need it.
        .onAppear {
            if importSources == nil {
                importSources = detectImportSources()
            }
        }
    }
}
