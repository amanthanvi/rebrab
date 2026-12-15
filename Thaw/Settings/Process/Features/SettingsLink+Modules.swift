//
//  SettingsLink+Modules.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit

/// What the Modules, Widgets and Scripts pages send over the link. The app owns the module
/// processes, so the settings process shows the app's modules and has the app start and switch them.
nonisolated enum ModulesLink {
    /// The topic of the app's modules and switches.
    static let state = "modules.state"
    /// Read the Modules folders again.
    static let refresh = "modules.refresh"
    /// Switch a module on or off, with a Switch.
    static let setEnabled = "modules.setEnabled"
    /// Start a module or open its window, with a Start.
    static let start = "modules.start"
    /// Explicitly retry stopping one exact unresolved module instance, returning fresh State.
    static let retryStop = "modules.retryStop"

    /// An installed module and where it is.
    struct Entry: Codable, Equatable {
        var url: URL
        var module: ModuleHost.Module
    }

    /// The installed modules and the ones switched on, both in a fixed order, so the same
    /// state is always the same payload and is sent once.
    struct State: Codable, Equatable {
        var modules: [Entry]
        var enabled: [String]

        init(modules: [URL: ModuleHost.Module], enabled: Set<String>) {
            self.modules = modules
                .map { Entry(url: $0.key, module: $0.value) }
                .sorted { $0.url.absoluteString < $1.url.absoluteString }
            self.enabled = enabled.sorted()
        }

        var modulesByURL: [URL: ModuleHost.Module] {
            Dictionary(modules.map { ($0.url, $0.module) }, uniquingKeysWith: { first, _ in first })
        }

        var payload: Data? {
            SettingsLinkPayload.encode(self)
        }
    }

    /// A module switched on or off, by its identifier.
    struct Switch: Codable, Equatable {
        var identifier: String
        var enabled: Bool
    }

    /// A module the user opened: the app saves it as enabled, starts it through admission (a crash restart already
    /// scheduled keeps its backoff) and shows its window. By its identifier, since the app looks up where the module is
    /// installed itself. There is no start without an Open (#441).
    struct Start: Codable, Equatable {
        var identifier: String
    }

    /// An explicit Retry Stop request bound to an exact `(identifier, ProcessIdentity)` snapshot.
    struct RetryStop: Codable, Equatable {
        var identifier: String
        var identity: ModuleHost.ProcessIdentity
    }
}

extension ModuleHost {
    /// What only the process that owns the modules does.
    enum Request {
        case refresh
        case setEnabled(Bool, identifier: String)
        /// The user opened the module (`openWindow`).
        case open(URL)
    }

    /// True in the settings process until the app's modules have arrived, so a page doesn't
    /// call a module missing before it knows.
    var awaitsModules: Bool {
        remote() != nil && !hasMirrored
    }

    /// In the settings process, has the app do this and returns true. False in the app, which
    /// does it itself.
    func forwards(_ request: Request) -> Bool {
        guard let remote = remote() else { return false }
        switch request {
        case .refresh:
            remote.perform(ModulesLink.refresh)
        case let .setEnabled(enabled, identifier):
            // The switch shows the choice at once. The app's modules follow and have the last word.
            let shown = enabled ? enabledIdentifiers.union([identifier]) : enabledIdentifiers.subtracting([identifier])
            mirror(modules: modules, enabledIdentifiers: shown)
            remote.perform(ModulesLink.setEnabled, ModulesLink.Switch(identifier: identifier, enabled: enabled))
        case let .open(url):
            guard let module = modules[url], let identifier = module.manifest?.identifier else { break }
            mirror(modules: modules, enabledIdentifiers: enabledIdentifiers.union([identifier]))
            yieldActivationToHost()
            remote.perform(ModulesLink.start, ModulesLink.Start(identifier: identifier))
        }
        return true
    }

    /// The settings process is in front, so it yields activation only to its authenticated parent host app
    /// (never directly to a raw mirrored PID without incarnation verification); the host performs
    /// verified activation on the exact module instance after reopen succeeds.
    private func yieldActivationToHost() {
        SettingsProcessParentAuth.yieldActivationToHost()
    }
}

extension SettingsAppFeature {
    /// The app's share of Modules, Widgets and Scripts: it sends its modules and switches, does
    /// what the pages ask of them, and follows the Profiles switch the settings process saved.
    static func modules(host: ModuleHost, profiles: ProfilesFeature) -> SettingsAppFeature {
        SettingsAppFeature(
            statuses: [
                ModulesLink.state: { ModulesLink.State(modules: host.mirroredModules, enabled: host.enabledIdentifiers).payload },
            ],
            commands: [
                ModulesLink.refresh: { _ in host.refresh() },
                ModulesLink.setEnabled: { payload in
                    guard let change = SettingsLinkPayload.decode(ModulesLink.Switch.self, from: payload) else { return }
                    Task { await host.setEnabled(change.enabled, identifier: change.identifier) }
                },
                ModulesLink.start: { payload in
                    // Every start is an Open, through the crash-restart branch; a module that isn't installed starts
                    // nothing and isn't saved as enabled (#441).
                    guard let request = SettingsLinkPayload.decode(ModulesLink.Start.self, from: payload),
                          host.url(ofModule: request.identifier) != nil
                    else { return }
                    Task { await host.openWindow(ofIdentifier: request.identifier) }
                },
            ],
            requests: [
                ModulesLink.retryStop: { payload in
                    guard let request = SettingsLinkPayload.decode(ModulesLink.RetryStop.self, from: payload) else {
                        throw SettingsRequestError.unreadable
                    }
                    await host.retryUnresolvedStop(identifier: request.identifier, identity: request.identity)
                    guard let data = ModulesLink.State(
                        modules: host.mirroredModules,
                        enabled: host.enabledIdentifiers
                    ).payload else {
                        throw SettingsRequestError.unreadable
                    }
                    return data
                },
            ],
            // Setting the switch here also does what follows from it, such as the profile shortcuts.
            reload: { profiles.isOn = ProfilesFeature.isOnInDefaults }
        )
    }
}

extension SettingsChildFeature {
    /// The settings process's share: its module host shows the app's modules and switches, and
    /// its Profiles switch follows the one the app saved.
    static func modules(host: ModuleHost, profiles: ProfilesFeature) -> SettingsChildFeature {
        SettingsChildFeature(
            statuses: [
                ModulesLink.state: { payload in
                    guard let state = SettingsLinkPayload.decode(ModulesLink.State.self, from: payload) else { return }
                    host.mirror(modules: state.modulesByURL, enabledIdentifiers: Set(state.enabled))
                },
            ],
            reload: { profiles.isOn = ProfilesFeature.isOnInDefaults }
        )
    }
}
