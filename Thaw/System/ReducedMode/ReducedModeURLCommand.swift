//
//  ReducedModeURLCommand.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

/// What a rebrab:// URL asks of the reduced mode.
///
///     rebrab://toggle-hidden                 show the hidden apps, or hide them again
///     rebrab://hide-app?bundle=com.example   add an app to the hidden ones
///     rebrab://show-app?bundle=com.example   take it out again
///     rebrab://list-apps                     log the apps on offer
enum ReducedModeURLCommand: Equatable {
    case toggleHidden
    case hideApp(String)
    case showApp(String)
    case listApps

    /// Whether the request changes the saved list of hidden apps.
    var changesSavedApps: Bool {
        switch self {
        case .hideApp, .showApp: true
        case .toggleHidden, .listApps: false
        }
    }

    /// Allowlisted route token for unified logs.
    var logToken: String {
        switch self {
        case .toggleHidden: "toggle-hidden"
        case .hideApp: "hide-app"
        case .showApp: "show-app"
        case .listApps: "list-apps"
        }
    }

    /// Allowlisted route token for an unparsed URL; returns "unknown" for anything outside the known hosts.
    static func logToken(for url: URL) -> String {
        switch url.host?.lowercased() {
        case "toggle-hidden": "toggle-hidden"
        case "hide-app": "hide-app"
        case "show-app": "show-app"
        case "list-apps": "list-apps"
        default: "unknown"
        }
    }

    init?(_ url: URL) {
        let bundle = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "bundle" }?.value
            .flatMap { $0.isEmpty ? nil : $0 }
        switch (url.host?.lowercased(), bundle) {
        case ("toggle-hidden", _): self = .toggleHidden
        case ("list-apps", _): self = .listApps
        case let ("hide-app", bundle?): self = .hideApp(bundle)
        case let ("show-app", bundle?): self = .showApp(bundle)
        default: return nil
        }
    }
}
