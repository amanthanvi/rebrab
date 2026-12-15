//
//  ThawCommands.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

/// The rebrab:// requests the module sends. See docs/URI_SCHEMES.md.
public enum ThawCommands {
    /// Keeps an item shown until ``release(itemID:)``.
    public static func hold(itemID: String) -> URL {
        url("reveal-item", ["item-id": itemID, "hold": "true"])
    }

    public static func release(itemID: String) -> URL {
        url("release-item", ["item-id": itemID])
    }

    /// Asks for the menu bar items; Thaw answers by opening
    /// `<callbackScheme>://list-items?data=<json>`.
    public static func listItems(callbackScheme: String, requestID: String) -> URL {
        url("list-items", ["callback": "\(callbackScheme)://list-items", "requestId": requestID])
    }

    /// Asks for the saved profiles; Rebrab answers by opening
    /// `<callbackScheme>://list-profiles?data=<json>`.
    public static func listProfiles(callbackScheme: String, requestID: String) -> URL {
        url("list-profiles", ["callback": "\(callbackScheme)://list-profiles", "requestId": requestID])
    }

    /// Switches to a saved profile; Rebrab answers by opening `<callbackScheme>://apply-profile?data=<json>`.
    public static func applyProfile(profileID: UUID, callbackScheme: String, requestID: String, episodeGeneration: UUID? = nil, restoringRequest: UUID? = nil) -> URL {
        var parameters = [
            "profile-id": profileID.uuidString,
            "callback": "\(callbackScheme)://apply-profile",
            "requestId": requestID,
        ]
        parameters["profile-episode"] = episodeGeneration?.uuidString
        parameters["trigger-restore-request"] = restoringRequest?.uuidString
        return url("apply-profile", parameters)
    }

    /// The authenticated socket reports the result. A callback URL could reopen a module that just quit.
    static func restoreOnQuit(_ profileID: UUID, owner: UUID, request: UUID) -> URL {
        url("apply-profile", [
            "profile-id": profileID.uuidString,
            "profile-episode": UUID().uuidString,
            "requestId": request.uuidString,
            "trigger-restore-request": owner.uuidString,
        ])
    }

    /// Keeps the hidden section open until ``releaseHiddenSection()``.
    public static func holdHiddenSection() -> URL {
        url("reveal-section", ["section": "hidden", "hold": "true"])
    }

    public static func releaseHiddenSection() -> URL {
        url("release-section", ["section": "hidden"])
    }

    /// Asks Rebrab to post the Spaces report now and after each change, until ``unwatchSpaces()``. Rebrab checks
    /// the sender like it does for a hold.
    public static func watchSpaces() -> URL {
        url("watch-spaces", [:])
    }

    public static func unwatchSpaces() -> URL {
        url("unwatch-spaces", [:])
    }

    private static func url(_ host: String, _ parameters: [String: String]) -> URL {
        var components = URLComponents()
        components.scheme = "rebrab"
        components.host = host
        components.queryItems = parameters.isEmpty ? nil : parameters.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components.url else {
            preconditionFailure("rebrab://\(host) with these parameters is always a valid URL")
        }
        return url
    }
}
