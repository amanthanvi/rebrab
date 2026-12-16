//
//  SystemExtraTakeoverCoordinator.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Combine
import Foundation
import MenuBarModel
import Observation

/// The section controller calls the stand-ins make, so tests can drive them without the live bar.
protocol StandInSectionControlling: AnyObject {
    var sectionAssignment: [String: MenuBarSectionName] { get }
    var sectionItemOrder: [MenuBarSectionName: [String]] { get }
    /// Fires whenever the assignment or the order changes.
    var layoutChanges: AnyPublisher<Void, Never> { get }
    func authoredSection(for identifier: String) -> MenuBarSectionName
    @discardableResult
    func setSection(_ section: MenuBarSectionName, identifier: String) -> Bool
    func setSectionOrder(_ identifiers: [String], for section: MenuBarSectionName)
}

extension InertSectionController: StandInSectionControlling {}

/// Runs the stand-ins for Focus, AirDrop, Now Playing and Fast User Switching from settings and the authored layout, never geometry.
/// macOS hides those modules when any third-party item is hidden, even in Visible; enabled stand-ins assign originals Hidden,
/// and disabling restores their stand-in sections.
///
/// Only Standard uses replacements. Per-app leaves these originals in place and manages other
/// Apple items through individual switches, so running a replacement there would duplicate the original.
@MainActor
@Observable
final class SystemExtraTakeoverCoordinator {
    @ObservationIgnored private weak var settings: LayoutSettings?
    @ObservationIgnored private weak var controller: (any StandInSectionControlling)?
    @ObservationIgnored private var observationTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var layoutSubscription: AnyCancellable?
    /// Shared with the Space indicator, so one spacing restart reaches every stand-in.
    @ObservationIgnored let launcher: SystemExtraStandInLauncher
    /// Observed, so the Thaw Bar, Layout and the settings process hear which originals are replaced.
    /// It is changed only where it really changes, since every write notifies them.
    private var activeModuleStandIns: Set<SystemExtraStandIn> = []
    @ObservationIgnored private let isShownInMenuBar: @MainActor (String) -> Bool

    /// The Control Center modules the runtime removes while hidden, keyed to
    /// their stand-ins, with the identifier the runtime gives each on macOS 27.
    private static let moduleOriginals: [SystemExtraStandIn: String] = [
        .focus: "com.apple.menuextra.focusmode",
        .airDrop: "com.apple.menuextra.airdrop",
        .nowPlaying: "com.apple.menuextra.now-playing",
        .userSwitcher: "com.apple.menuextra.user",
    ].mapValues { MenuBarItemTag(namespace: .menuBarAgent, title: $0).tagIdentifier }

    /// The launcher and the Control Center read are parameters so tests reach no system setting or app.
    init(
        launcher: SystemExtraStandInLauncher = SystemExtraStandInLauncher(),
        isShownInMenuBar: @escaping @MainActor (String) -> Bool = SystemExtraTakeoverCoordinator.isShownInMenuBar
    ) {
        self.launcher = launcher
        self.isShownInMenuBar = isShownInMenuBar
    }

    /// The app's answer, in the settings process, where no stand-in runs. Nil in the app.
    private var mirroredReplacedOriginals: Set<String>?

    /// The canonical identifiers of Apple's module items whose stand-in is running. See ReplacedOriginals.
    var replacedOriginalIdentifiers: Set<String> {
        mirroredReplacedOriginals ?? Self.originalIdentifiers(replacedBy: activeModuleStandIns)
    }

    /// Takes the app's answer, for the settings process: it previews the Thaw Bar and runs no stand-in.
    func mirrorReplacedOriginals(_ identifiers: Set<String>) {
        if identifiers != mirroredReplacedOriginals {
            mirroredReplacedOriginals = identifiers
        }
    }

    static func originalIdentifiers(replacedBy standIns: Set<SystemExtraStandIn>) -> Set<String> {
        Set(standIns.compactMap { moduleOriginals[$0] }.map(MenuBarItemTag.canonicalPersistentIdentifier))
    }

    func start(
        controller: any StandInSectionControlling,
        settings: LayoutSettings,
        markKnown: @escaping (String) -> Void
    ) {
        self.controller = controller
        self.settings = settings
        launcher.controller = controller
        launcher.markKnown = markKnown
        StandInSpacingRestart.launcher = launcher

        layoutSubscription = controller.layoutChanges
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.mirrorStandInSections()
                self?.reconcileModules()
            }

        observationTasks.append(Task { @MainActor [weak self] in
            let enabled = Observations { [weak self] in
                (
                    self?.settings?.enableModuleStandIns ?? false,
                    self?.settings?.skippedModuleStandIns ?? [],
                    self?.settings?.enableNativeAppHiding ?? false
                )
            }
            for await _ in enabled {
                guard !Task.isCancelled else { return }
                self?.reconcileModules()
            }
        })

        reconcileModules()
    }

    func prepareForTermination() {
        observationTasks.forEach { $0.cancel() }
        observationTasks.removeAll()
        layoutSubscription = nil
    }

    // MARK: Reconcile

    private func reconcileModules() {
        guard let controller, let settings else { return }
        let saved = Set(controller.sectionItemOrder.values.joined())
        for (standIn, original) in Self.moduleOriginals {
            let originalID = MenuBarItemTag.canonicalPersistentIdentifier(original)
            let standInID = MenuBarItemTag.canonicalPersistentIdentifier(standIn.itemIdentifier)
            let originalSection = controller.authoredSection(for: originalID)
            // Once the original is assigned Hidden its preference reads as off,
            // so the assignment is what says the module is still wanted.
            let isWanted = originalSection != .visible || isShownInMenuBar(original)
            let enabled = settings.enableModuleStandIns && !settings.enableNativeAppHiding
            let isChosen = Self.isChosen(standIn, enabled: enabled, skipped: settings.skippedModuleStandIns)
            guard isChosen, isWanted else {
                let wasActive = activeModuleStandIns.contains(standIn)
                if wasActive {
                    activeModuleStandIns.remove(standIn)
                    launcher.stop(standIn)
                }
                // A stand-in whose original was not in the saved order never joined one,
                // but it still took the original's place.
                if wasActive || saved.contains(standInID) {
                    retire(standInID, returningTo: originalID)
                }
                continue
            }
            guard !activeModuleStandIns.contains(standIn) else { continue }
            activeModuleStandIns.insert(standIn)
            // A stand-in placed in an earlier session keeps its section; a new
            // one starts where the original was.
            let section = saved.contains(standInID) ? controller.authoredSection(for: standInID) : originalSection
            Task { [weak self, launcher] in
                guard self?.activeModuleStandIns.contains(standIn) == true, self?.settings?.enableNativeAppHiding == false else { return }
                do {
                    try await launcher.launch(standIn, replacing: original, in: section)
                    // A stand-in placed in Visible changes no assignment, so
                    // the layout publisher would not hand the original over.
                    self?.mirrorStandInSections()
                } catch {
                    // Forgotten so the next reconcile tries again.
                    self?.activeModuleStandIns.remove(standIn)
                    DiagLog(category: "SystemExtraStandIn")
                        .error("\(standIn.rawValue) stand-in failed: \(error.localizedDescription)")
                }
            }
        }
    }

    /// Stand-ins are on and this one's checkbox in Layout is still checked. Time Machine and the Input menu are never
    /// chosen, whatever their old settings say: macOS doesn't hide their originals (L2).
    static func isChosen(_ standIn: SystemExtraStandIn, enabled: Bool, skipped: Set<String>) -> Bool {
        switch standIn {
        case .timeMachine, .textInput, .timer, .space: false
        case .focus, .airDrop, .nowPlaying, .userSwitcher: enabled && !skipped.contains(standIn.rawValue)
        }
    }

    /// Return the stand-in's section to the original once, including switches disabled between sessions, without undoing later moves.
    private func retire(_ standInID: String, returningTo originalID: String) {
        guard let controller else { return }
        let section = controller.authoredSection(for: standInID)
        controller.setSection(section, identifier: originalID)
        for (orderSection, identifiers) in controller.sectionItemOrder where identifiers.contains(standInID) {
            controller.setSectionOrder(identifiers.filter { $0 != standInID }, for: orderSection)
        }
    }

    /// Keep originals Hidden regardless of stand-in section; only placed stand-ins have taken over.
    private func mirrorStandInSections() {
        guard let controller, settings?.enableNativeAppHiding == false else { return }
        for (standIn, original) in Self.moduleOriginals where launcher.placed.contains(standIn) {
            let originalID = MenuBarItemTag.canonicalPersistentIdentifier(original)
            if controller.authoredSection(for: originalID) == .visible {
                controller.setSection(.hidden, identifier: originalID)
            }
        }
    }

    /// Whether Control Center shows the module original names. Reading that needs the module catalog the closed engine
    /// held, so until Rebrab has its own every module reads as not shown: a stand-in then starts only for an original
    /// assigned outside Visible.
    static func isShownInMenuBar(_: String) -> Bool {
        false
    }
}
