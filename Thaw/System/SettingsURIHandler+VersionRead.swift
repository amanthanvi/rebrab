//
//  SettingsURIHandler+VersionRead.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension SettingsURIHandler {
    /// Entry-gate dependencies for `AppDelegate.handleSettingsURL` so tests exercise the feature switch without live defaults.
    struct EntryGate {
        var isEnabled: @MainActor () -> Bool = { SettingsURIHandler.isEnabled() }
        var isBuiltInTrusted: @MainActor (SettingsURISender?) -> Bool = { SettingsURIHandler.isBuiltInTrustedSender($0) }
        static let live = EntryGate()
    }

    /// Current app version metadata returned by `rebrab://get?key=version`.
    static func versionPayload() -> [String: String] {
        [
            "value": Bundle.main.versionString ?? "unknown",
            "build": Bundle.main.buildString ?? "unknown",
        ]
    }

    /// Full version JSON payload for callback delivery.
    static func versionResponse(requestId: String) -> [String: Any] {
        var data: [String: Any] = versionPayload()
        data["type"] = "string"
        return [
            "requestId": requestId,
            "status": "success",
            "key": "version",
            "data": data,
        ]
    }

    /// Broadcast acknowledgment payload; only `key=version` includes `appVersion`.
    static func broadcastAckResponse(forKey key: String?, requestId: String) -> [String: Any] {
        var ackResponse: [String: Any] = [
            "requestId": requestId,
            "status": "ack",
            "message": "Use callback URL to receive full settings data",
        ]
        if let key, canonicalKey(key) == "version" {
            ackResponse["appVersion"] = versionPayload()
        }
        return ackResponse
    }

    /// Handles public `rebrab://get?key=version` without whitelist approval while refusing anonymous,
    /// unapprovable, impersonated, off-machine, or non-declared-scheme callback targets.
    ///
    /// When `query.callback` is provided, callback delivery takes precedence; a refused callback
    /// never silently falls through to broadcast.
    static func handleVersionRead(
        query: SettingsURIGetQuery,
        sender: SettingsURISender?,
        ownBundleID: String? = Bundle.main.bundleIdentifier,
        builtInTrust: @MainActor (SettingsURISender) -> Bool = { isBuiltInTrustedSender($0) },
        ownScheme: String = Constants.urlScheme
    ) -> Bool {
        let responseId = query.requestId ?? UUID().uuidString

        if let callback = query.callback {
            guard let sender,
                  sender.replyAddress.processIdentifier != nil,
                  sender.replyAddress.bundleURL != nil
            else {
                diagLog.warning("Settings URI Version: Refused callback without verified live sender")
                return false
            }
            guard !sender.isUnapprovable else {
                diagLog.warning("Settings URI Version: Refused callback from unapprovable sender")
                return false
            }
            if SettingsURIApprovalGate.claimsToBeRebrab(sender.bundleIdentifier, ownBundleIdentifier: ownBundleID),
               !builtInTrust(sender)
            {
                diagLog.warning("Settings URI Version: Refused callback from untrusted Rebrab-claimed sender")
                return false
            }
            return sendCallbackResponse(
                response: versionResponse(requestId: responseId),
                callback: callback,
                recipient: sender,
                refuseOffMachineSchemes: true,
                policy: .sendingCopyOnly,
                ownScheme: ownScheme
            )
        }

        guard query.broadcast else {
            diagLog.warning("Settings URI Version: No response mechanism provided")
            return false
        }
        return sendBroadcastResponse(response: broadcastAckResponse(forKey: "version", requestId: responseId))
    }
}
