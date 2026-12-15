//
//  SettingsURIHandler.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import MenuBarModel
import Security
import ThawModuleKit

/// Handles settings manipulation via rebrab:// URLs with whitelist-based security.
@MainActor
enum SettingsURIHandler {
    static let diagLog = DiagLog(category: "SettingsURIHandler")

    /// Tests use a private center so fixture writes cannot reach the running app's settings models.
    static var settingsChangeNotificationCenter = NotificationCenter.default

    /// Tests swap these so a response never opens a URL or reaches another process.
    /// A response for a sender opens only with that sender's own app; see CallbackRecipient.
    static var openCallbackURL: (URL, SettingsURISender, CallbackRecipient.DeliveryPolicy) -> Bool = { CallbackRecipient.open($0, answering: $1, policy: $2) }
    static var postBroadcastJSON: (String) -> Void = { json in
        DistributedNotificationCenter.default().postNotificationName(
            .settingsURIGetResponse,
            object: nil,
            userInfo: ["json": json],
            deliverImmediately: true
        )
    }

    /// Keep global allow-lists, Defaults.Key mappings, and bounds together to prevent drift.
    /// Per-display settings live in DisplaySettingsManager and PerDisplayURIKeys instead.
    struct SettingURIEntry {
        /// How a setting's value is stored and parsed.
        enum Kind {
            case boolean
            case double(min: Double, max: Double)
            case integer(min: Int, max: Int)
            /// An integer-backed enum validated by name: RehideStrategy
            /// or SettingsAppearance.
            case enumeration
            case string
        }

        let defaultsKey: Defaults.Key
        let kind: Kind
        let isWritable: Bool

        var isBoolean: Bool {
            if case .boolean = kind {
                return true
            }
            return false
        }
    }

    /// Unset keys read registered Defaults values; SettingsURIKeyTableTests ensures every global table key is registered.
    static let keyTable: [String: SettingURIEntry] = generalKeyTable.merging([
        // MARK: - Advanced

        "enableAlwaysHiddenSection": SettingURIEntry(defaultsKey: .enableAlwaysHiddenSection, kind: .boolean, isWritable: true),
        "showAllSectionsOnUserDrag": SettingURIEntry(defaultsKey: .showAllSectionsOnUserDrag, kind: .boolean, isWritable: true),
        "hideApplicationMenus": SettingURIEntry(defaultsKey: .hideApplicationMenus, kind: .boolean, isWritable: true),
        "enableSecondaryContextMenu": SettingURIEntry(defaultsKey: .enableSecondaryContextMenu, kind: .boolean, isWritable: true),
        "showMenuBarTooltips": SettingURIEntry(defaultsKey: .showMenuBarTooltips, kind: .boolean, isWritable: true),
        "showOnHoverDelay": SettingURIEntry(defaultsKey: .showOnHoverDelay, kind: .double(min: 0, max: 5), isWritable: true),
        "tooltipDelay": SettingURIEntry(defaultsKey: .tooltipDelay, kind: .double(min: 0, max: 5), isWritable: true),
        "iconRefreshInterval": SettingURIEntry(defaultsKey: .iconRefreshInterval, kind: .double(min: 0, max: 5), isWritable: true),
        "menuBarOrderFulfillmentTimeout": SettingURIEntry(defaultsKey: .menuBarOrderFulfillmentTimeout, kind: .double(min: 1, max: 15), isWritable: true),
        "autoZenWhileSharingScreen": SettingURIEntry(defaultsKey: .autoZenWhileSharingScreen, kind: .boolean, isWritable: true),
        "enableDiagnosticLogging": SettingURIEntry(defaultsKey: .enableDiagnosticLogging, kind: .boolean, isWritable: true),
        "enableExperimentalSystemItemHiding": SettingURIEntry(defaultsKey: .enableExperimentalSystemItemHiding, kind: .boolean, isWritable: false),
        "enableExperimentalOverflowPrevention": SettingURIEntry(defaultsKey: .enableExperimentalOverflowPrevention, kind: .boolean, isWritable: true),
        "alwaysUseAppIconForMenuBarItems": SettingURIEntry(defaultsKey: .alwaysUseAppIconForMenuBarItems, kind: .boolean, isWritable: true),
        "enableMenuBarItemDescenders": SettingURIEntry(defaultsKey: .enableMenuBarItemDescenders, kind: .boolean, isWritable: true),
        "enableSwapBar": SettingURIEntry(defaultsKey: .enableSwapBar, kind: .boolean, isWritable: true),
        "swapOnThawIconClick": SettingURIEntry(defaultsKey: .swapOnThawIconClick, kind: .boolean, isWritable: true),
        "showAlwaysHiddenOnIconDoubleClick": SettingURIEntry(defaultsKey: .showAlwaysHiddenOnIconDoubleClick, kind: .boolean, isWritable: true),
        "enableControlItemPanel": SettingURIEntry(defaultsKey: .enableControlItemPanel, kind: .boolean, isWritable: true),
        "fetchReleaseNotes": SettingURIEntry(defaultsKey: .fetchReleaseNotes, kind: .boolean, isWritable: true),
        "showReleaseNotesAfterUpdate": SettingURIEntry(defaultsKey: .showReleaseNotesAfterUpdate, kind: .boolean, isWritable: true),
        "showSpaceIndicator": SettingURIEntry(defaultsKey: .showSpaceIndicator, kind: .boolean, isWritable: true),
        "enableRecordingWatch": SettingURIEntry(defaultsKey: .enableRecordingWatch, kind: .boolean, isWritable: true),
        "zenModeWhileRecording": SettingURIEntry(defaultsKey: .zenModeWhileRecording, kind: .boolean, isWritable: true),
        "enableDesktopMenuHiding": SettingURIEntry(defaultsKey: .enableDesktopMenuHiding, kind: .boolean, isWritable: true),
    ]) { general, _ in general }

    /// Derived from keyTable so the allow-lists can never disagree with it.
    static var supportedBooleanKeys: [String] {
        keyTable.compactMap { $0.value.isBoolean ? $0.key : nil }.sorted()
    }

    static var doubleKeys: [String] {
        keyTable.compactMap { entry in
            if case .double = entry.value.kind {
                return entry.key
            }
            return nil
        }.sorted()
    }

    static var enumKeys: [String] {
        keyTable.compactMap { entry in
            if case .enumeration = entry.value.kind {
                return entry.key
            }
            return nil
        }.sorted()
    }

    // MARK: - Security

    /// Apps from the same developer that may control settings without the authorization prompt.
    /// Any app can claim a bundle ID, so the app must also carry this app's team ID.
    static let builtInTrustedBundleIDs: Set<String> = ["com.thaw.floe"]

    /// Whether a sender is trusted without asking: a built-in bundle ID signed by this app's team.
    /// An unsigned build of either side has no team and is never trusted this way.
    static func isBuiltInTrusted(
        bundleId: String,
        senderTeamID: String?,
        ownTeamID: String?,
        ownBundleID: String? = Bundle.main.bundleIdentifier
    ) -> Bool {
        guard isBuiltInBundleID(bundleId, ownBundleID: ownBundleID),
              let senderTeamID, let ownTeamID
        else { return false }
        return senderTeamID == ownTeamID
    }

    /// A partner app from the list, or one of this Thaw's own modules, which
    /// are named after its bundle ID: com.amanthanvi.rebrab.module.triggers.
    static func isBuiltInBundleID(_ bundleId: String, ownBundleID: String?) -> Bool {
        if builtInTrustedBundleIDs.contains(bundleId) {
            return true
        }
        guard let ownBundleID else { return false }
        let prefix = ownBundleID + ModuleLaunchEnvironment.moduleBundleSeparator
        let name = bundleId.dropFirst(prefix.count)
        return bundleId.hasPrefix(prefix) && !name.isEmpty && !name.contains(".")
    }

    /// Whether the sender is a built-in trusted sender, judged by its own signature.
    /// Such a sender also works while the Settings URI feature is switched off.
    /// The own team lookup is a parameter so the rule can be tested without a signed build.
    static func isBuiltInTrustedSender(
        _ sender: SettingsURISender?,
        ownTeamID: () -> String? = { teamIdentifier(ofAppAt: Bundle.main.bundleURL, logName: "this app") }
    ) -> Bool {
        guard let sender, isBuiltInBundleID(sender.bundleIdentifier, ownBundleID: Bundle.main.bundleIdentifier) else {
            return false
        }
        return isBuiltInTrusted(
            bundleId: sender.bundleIdentifier,
            senderTeamID: sender.teamIdentifier,
            ownTeamID: ownTeamID()
        )
    }

    /// The team identifier in the code signature of the app at appURL.
    static func teamIdentifier(ofAppAt appURL: URL, logName bundleId: String) -> String? {
        var staticCode: SecStaticCode?
        let createStatus = SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode)
        guard createStatus == errSecSuccess, let code = staticCode else {
            diagLog.debug("Settings URI: Failed to create static code: status=\(createStatus)")
            return nil
        }

        var signingInfo: CFDictionary?
        let infoStatus = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &signingInfo)
        guard infoStatus == errSecSuccess, let info = signingInfo as? [String: Any] else {
            diagLog.debug("Settings URI: Failed to get signing info: status=\(infoStatus)")
            return nil
        }

        if let teamId = info[kSecCodeInfoTeamIdentifier as String] as? String {
            return teamId
        }

        diagLog.debug("Settings URI: No team identifier found")
        return nil
    }

    static func loadIdentityMap(_ key: Defaults.Key) -> [String: String] {
        guard let data = Defaults.data(forKey: key),
              let identities = try? JSONDecoder().decode([String: String].self, from: data)
        else {
            return [:]
        }
        return identities
    }

    private static func saveIdentityMap(_ identities: [String: String], key: Defaults.Key) {
        if let data = try? JSONEncoder().encode(identities) {
            Defaults.set(data, forKey: key)
        }
    }

    /// Checks that the sender is approved and is the same code it was approved as.
    static func isWhitelisted(
        sender: SettingsURISender?,
        builtInTrust: (SettingsURISender) -> Bool = { isBuiltInTrustedSender($0) }
    ) -> Bool {
        guard let sender, !sender.bundleIdentifier.isEmpty else {
            diagLog.warning("Settings URI: No sender identity provided")
            return false
        }
        let bundleId = sender.bundleIdentifier

        if builtInTrust(sender) {
            diagLog.debug("Settings URI: Authorized built-in sender")
            return true
        }

        // A grant to a script host or a proxy is refused, whenever it was made: it approves whatever it is fed.
        guard !sender.isUnapprovable else { return false }

        let whitelist = Defaults.stringArray(forKey: .settingsURIWhitelist) ?? []
        guard whitelist.contains(bundleId) else {
            diagLog.debug("Settings URI: Unauthorized sender")
            return false
        }

        let storedTeamId = loadIdentityMap(.settingsURISigningIdentities)[bundleId]
        let storedCodeHash = loadIdentityMap(.settingsURICodeHashes)[bundleId]
        guard sender.matchesGrant(storedTeamIdentifier: storedTeamId, storedCodeHash: storedCodeHash) else {
            diagLog.warning("Settings URI: Sender code signature does not match its approval")
            return false
        }

        diagLog.debug("Settings URI: Authorized sender")
        return true
    }

    /// Removes a bundle ID from the whitelist.
    static func removeFromWhitelist(bundleId: String) {
        var whitelist = Defaults.stringArray(forKey: .settingsURIWhitelist) ?? []
        whitelist.removeAll { $0 == bundleId }
        Defaults.set(whitelist, forKey: .settingsURIWhitelist)

        var identities = loadIdentityMap(.settingsURISigningIdentities)
        identities.removeValue(forKey: bundleId)
        saveIdentityMap(identities, key: .settingsURISigningIdentities)

        var codeHashes = loadIdentityMap(.settingsURICodeHashes)
        codeHashes.removeValue(forKey: bundleId)
        saveIdentityMap(codeHashes, key: .settingsURICodeHashes)

        diagLog.info("Settings URI: Removed sender from whitelist")
        ApprovalsSettingsLink.notifyListChanged()
    }

    static func getAppName(for bundleId: String) -> String? {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first {
            return app.localizedName
        }

        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId),
           let bundle = Bundle(url: url)
        {
            return bundle.object(forInfoDictionaryKey: kCFBundleNameKey as String) as? String
        }

        return nil
    }

    static func getAppIcon(for bundleId: String) -> NSImage? {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return nil
    }

    // MARK: - Validation

    /// Accept Ice parameter aliases for script compatibility; output uses current names.
    private static let legacyKeyAliases: [String: String] = [
        "useIceBar": "useThawBar",
        "useIceBarOnlyOnNotchedDisplay": "useThawBarOnlyOnNotchedDisplay",
        "customIceIconIsTemplate": "customThawIconIsTemplate",
        "showIceIcon": "showThawIcon",
        "iceBarLocationOnHotkey": "thawBarLocationOnHotkey",
        "iceBarLocation": "thawBarLocation",
        "iceBarLayout": "thawBarLayout",
    ]

    static func canonicalKey(_ key: String) -> String {
        legacyKeyAliases[key] ?? key
    }

    /// Checks if a settings key is supported for URI manipulation.
    static func isValidSettingsKey(_ key: String) -> Bool {
        let key = canonicalKey(key)
        return keyTable[key] != nil || perDisplayKeys.contains(key)
    }

    /// Unset keys use shipped defaults registered through object(forKey:).
    private static func effectiveBool(for entry: SettingURIEntry) -> Bool {
        computedBooleans[entry.defaultsKey]?() ?? (Defaults.object(forKey: entry.defaultsKey) as? Bool) ?? false
    }

    /// Reads a double setting's effective value, with the same registered-default
    /// lookup as effectiveBool(for:).
    private static func effectiveDouble(for entry: SettingURIEntry) -> Double {
        (Defaults.object(forKey: entry.defaultsKey) as? Double) ?? 0
    }

    static func parseBool(_ value: String) -> Bool? {
        let lowercased = value.lowercased()
        if lowercased == "true" || lowercased == "1" || lowercased == "yes" {
            return true
        } else if lowercased == "false" || lowercased == "0" || lowercased == "no" {
            return false
        }
        return nil
    }

    static func parseDouble(_ value: String) -> Double? {
        return Double(value)
    }

    // MARK: - Execution

    /// Handles "rebrab://set?key=X&value=Y&type=bool" URLs.
    /// Returns true if setting was changed successfully.
    static func handleSet(key: String, value: String, sender: String?, displayUUID: String? = nil) -> Bool {
        let key = canonicalKey(key)
        diagLog.debug("Settings URI: route=set key=\(allowlistedKeyToken(key)) hasDisplay=\(displayUUID != nil)")

        guard isValidSettingsKey(key) else {
            diagLog.warning("Settings URI: route=set reason=invalid-key")
            return false
        }

        if perDisplayKeys.contains(key) {
            return handlePerDisplaySet(key: key, value: value, displayUUID: displayUUID)
        }

        guard let entry = keyTable[key] else {
            diagLog.error("Settings URI: route=set key=\(allowlistedKeyToken(key)) reason=unmapped-key")
            return false
        }

        guard entry.isWritable else {
            diagLog.warning("Settings URI: route=set key=\(allowlistedKeyToken(key)) reason=read-only")
            return false
        }

        switch entry.kind {
        case .boolean:
            guard let boolValue = parseBool(value) else {
                diagLog.warning("Settings URI: route=set key=\(allowlistedKeyToken(key)) reason=invalid-boolean")
                return false
            }

            guard applyBooleanSetting(boolValue, key: key, entry: entry) else { return false }

            diagLog.info("Settings URI: Set \(allowlistedKeyToken(key)) = \(boolValue)")

            return true

        case .double:
            return handleDoubleSet(key: key, value: value, entry: entry)

        case .enumeration:
            return key == "settingsAppearance" ? handleAppearanceSet(value) : handleEnumSet(key: key, value: value, entry: entry)

        case .integer, .string:
            // No global integer or string setting is published yet.
            diagLog.warning("Settings URI: route=set key=\(allowlistedKeyToken(key)) reason=unsupported-kind")
            return false
        }
    }

    /// Handles setting a double/numeric value with range validation.
    private static func handleDoubleSet(key: String, value: String, entry: SettingURIEntry) -> Bool {
        guard let doubleValue = parseDouble(value) else {
            diagLog.warning("Settings URI: route=set key=\(allowlistedKeyToken(key)) reason=invalid-double")
            return false
        }

        // Reject non-finite values (NaN, Infinity)
        guard doubleValue.isFinite else {
            diagLog.warning("Settings URI: route=set key=\(allowlistedKeyToken(key)) reason=non-finite-double")
            return false
        }

        guard case let .double(minDouble, maxDouble) = entry.kind else {
            return false
        }

        let clampedDouble = Swift.max(minDouble, Swift.min(doubleValue, maxDouble))

        if clampedDouble != doubleValue {
            diagLog.debug("Settings URI: Clamped \(allowlistedKeyToken(key)) from \(doubleValue) to \(clampedDouble) (range: \(minDouble)-\(maxDouble))")
        }

        Defaults.set(clampedDouble, forKey: entry.defaultsKey)

        postSettingsDidChangeNotification(key: key, doubleValue: clampedDouble)

        diagLog.info("Settings URI: Set \(allowlistedKeyToken(key)) = \(clampedDouble)")

        return true
    }

    private static func handleEnumSet(key: String, value: String, entry: SettingURIEntry) -> Bool {
        guard key == "rehideStrategy", let strategy = RehideStrategy.fromString(value) else {
            diagLog.warning("Settings URI: route=set key=\(allowlistedKeyToken(key)) reason=invalid-enum")
            return false
        }

        Defaults.set(strategy.rawValue, forKey: entry.defaultsKey)
        postSettingsDidChangeNotification(key: key, rawEnumValue: strategy.rawValue)
        diagLog.info("Settings URI: Set \(allowlistedKeyToken(key)) = \(strategy.rawValue)")
        return true
    }

    // MARK: - Reveal Item Resolution

    /// Require exactly one of bundle or itemID; canonicalize itemID directly.
    /// Reject bundle requests unless the bundleID: prefix matches exactly one assigned identifier.
    static func resolveRevealItemIdentifier(
        bundle: String?,
        itemID: String?,
        sectionAssignment: [String: MenuBarSection.Name]
    ) -> String? {
        resolveRevealItemIdentifier(bundle: bundle, itemID: itemID, candidates: Array(sectionAssignment.keys))
    }

    /// Resolves bundle or item-id against the given item identifiers, such as
    /// the assigned items for a reveal or the held ones for a release.
    static func resolveRevealItemIdentifier(bundle: String?, itemID: String?, candidates: [String]) -> String? {
        let hasBundle = !(bundle?.isEmpty ?? true)
        let hasItemID = !(itemID?.isEmpty ?? true)

        guard hasBundle != hasItemID else {
            diagLog.warning("Settings URI: route=reveal-item reason=ambiguous-parameters hasBundle=\(hasBundle) hasItemID=\(hasItemID)")
            return nil
        }

        if hasItemID, let itemID {
            return MenuBarItemTag.canonicalPersistentIdentifier(itemID)
        }

        guard let bundle else { return nil }

        let prefix = "\(bundle):"
        let matches = candidates.filter { $0.hasPrefix(prefix) }
        guard let match = matches.first, matches.count == 1 else {
            diagLog.warning("Settings URI: route=reveal-item reason=ambiguous-bundle-match matches=\(matches.count)")
            return nil
        }

        return match
    }

    /// Set and toggle share scope validation: nonempty UUIDs must name known displays; omitted UUIDs use the key's default scope.
    static func resolvePerDisplayScope(key: String, displayUUID: String?) -> PerDisplayScope? {
        if let uuid = displayUUID, !uuid.isEmpty {
            guard UUID(uuidString: uuid) != nil else {
                diagLog.warning("Settings URI: reason=invalid-display-uuid")
                return nil
            }
            // Connected displays and displays with a persisted config both count.
            guard getDisplayConfiguration(forUUID: uuid) != nil else {
                diagLog.warning("Settings URI: reason=unknown-display-uuid")
                return nil
            }
            return .specificDisplay(uuid: uuid)
        }

        return PerDisplayURIKeys.key(key)?.defaultScope
    }

    /// Per-display settings keys, stored in DisplaySettingsManager rather than Defaults.
    static var perDisplayKeys: [String] {
        PerDisplayURIKeys.all.map(\.name)
    }

    /// Validates the value against the key's entry and forwards it to the display settings.
    static func handlePerDisplaySet(key: String, value: String, displayUUID: String?) -> Bool {
        guard let entry = PerDisplayURIKeys.key(key), let scope = resolvePerDisplayScope(key: key, displayUUID: displayUUID) else {
            return false
        }

        switch entry.kind {
        case .flag:
            guard let boolValue = parseBool(value) else {
                diagLog.warning("Settings URI: route=set key=\(allowlistedKeyToken(key)) reason=invalid-boolean")
                return false
            }
            postPerDisplaySettingsDidChangeNotification(key: key, value: boolValue, scope: scope)
        case let .value(accept, _, _):
            guard let forwarded = accept(value) else {
                diagLog.warning("Settings URI: route=set key=\(allowlistedKeyToken(key)) reason=invalid-value")
                return false
            }
            postPerDisplaySettingsDidChangeNotification(key: key, stringValue: forwarded, scope: scope)
        }
        diagLog.info("Settings URI: Set \(allowlistedKeyToken(key)) on \(scope.logDescription)")
        return true
    }

    /// Handles "rebrab://toggle?key=X" URLs.
    /// Returns true if setting was toggled successfully.
    static func handleToggle(key: String, sender: String?, displayUUID: String? = nil) -> Bool {
        let key = canonicalKey(key)
        diagLog.debug("Settings URI: route=toggle key=\(allowlistedKeyToken(key)) hasDisplay=\(displayUUID != nil)")

        guard isValidSettingsKey(key) else {
            diagLog.warning("Settings URI: route=toggle reason=invalid-key")
            return false
        }

        if perDisplayKeys.contains(key) {
            return handlePerDisplayToggle(key: key, displayUUID: displayUUID)
        }

        guard let entry = keyTable[key], entry.isBoolean else {
            diagLog.warning("Settings URI: route=toggle key=\(allowlistedKeyToken(key)) reason=non-boolean")
            return false
        }

        guard entry.isWritable else {
            diagLog.warning("Settings URI: route=toggle key=\(allowlistedKeyToken(key)) reason=read-only")
            return false
        }

        let previousBool = effectiveBool(for: entry)
        let updatedBool = !previousBool

        guard applyBooleanSetting(updatedBool, key: key, entry: entry) else { return false }

        diagLog.info("Settings URI: Toggled \(allowlistedKeyToken(key)) from \(previousBool) to \(updatedBool)")

        return true
    }

    /// Handles toggling a per-display configuration value.
    /// Supports the Boolean per-display keys.
    private static func handlePerDisplayToggle(key: String, displayUUID: String?) -> Bool {
        guard PerDisplayURIKeys.key(key)?.isFlag == true else {
            diagLog.warning("Settings URI: route=toggle key=\(allowlistedKeyToken(key)) reason=unsupported")
            return false
        }

        guard let scope = resolvePerDisplayScope(key: key, displayUUID: displayUUID) else {
            return false
        }

        postPerDisplaySettingsDidChangeNotification(key: key, toggle: true, scope: scope)
        diagLog.info("Settings URI: Toggled \(allowlistedKeyToken(key)) on \(scope.logDescription)")
        return true
    }

    /// Posts a notification that a setting was changed externally via Settings URI.
    static func postSettingsDidChangeNotification(key: String, value: Bool) {
        settingsChangeNotificationCenter.post(
            name: .settingsDidChangeViaURI,
            object: nil,
            userInfo: [
                "key": key,
                "value": value,
            ]
        )
    }

    private static func postSettingsDidChangeNotification(key: String, doubleValue: Double) {
        settingsChangeNotificationCenter.post(
            name: .settingsDidChangeViaURI,
            object: nil,
            userInfo: [
                "key": key,
                "doubleValue": doubleValue,
            ]
        )
    }

    static func postSettingsDidChangeNotification(key: String, rawEnumValue: Int) {
        settingsChangeNotificationCenter.post(
            name: .settingsDidChangeViaURI,
            object: nil,
            userInfo: [
                "key": key,
                "rawEnumValue": rawEnumValue,
            ]
        )
    }

    static func postPerDisplaySettingsDidChangeNotification(
        key: String,
        value: Bool? = nil,
        stringValue: String? = nil,
        toggle: Bool = false,
        scope: PerDisplayScope
    ) {
        var userInfo: [String: Any] = [
            "key": key,
            "scope": scope.rawValue,
        ]
        if let value {
            userInfo["value"] = value
        }
        if let stringValue {
            userInfo["stringValue"] = stringValue
        }
        if toggle {
            userInfo["toggle"] = true
        }

        settingsChangeNotificationCenter.post(
            name: .perDisplaySettingsDidChangeViaURI,
            object: nil,
            userInfo: userInfo
        )
    }

    /// Scope for per-display setting application.
    enum PerDisplayScope: Equatable {
        case activeDisplay
        case allEnabledDisplays
        case allNonThawBarDisplays
        case specificDisplay(uuid: String)

        /// String representation for notification userInfo
        var rawValue: String {
            switch self {
            case .activeDisplay: return "active"
            case .allEnabledDisplays: return "allEnabled"
            case .allNonThawBarDisplays: return "allNonThawBar"
            case let .specificDisplay(uuid): return "specific:\(uuid)"
            }
        }

        /// Human-readable scope for log messages.
        var logDescription: String {
            switch self {
            case .activeDisplay: return "active display"
            case .allEnabledDisplays: return "all enabled displays"
            case .allNonThawBarDisplays: return "all non-ThawBar displays"
            case .specificDisplay: return "specific display"
            }
        }

        var specificUUID: String? {
            if case let .specificDisplay(uuid) = self {
                return uuid
            }
            return nil
        }
    }

    static func getWhitelist() -> [String] {
        return Defaults.stringArray(forKey: .settingsURIWhitelist) ?? []
    }

    static func isEnabled() -> Bool {
        return Defaults.bool(forKey: .settingsURIEnabled)
    }

    // MARK: - Getters (Read Operations)

    /// Handles "rebrab://get?key=X&callback=Y" URLs.
    /// Returns settings values via callback URL or distributed notification.
    static func handleGet(
        key: String?,
        displayUUID: String?,
        callback: String?,
        broadcast: Bool,
        requestId: String?,
        recipient: SettingsURISender?
    ) -> Bool {
        let responseId = requestId ?? UUID().uuidString

        guard callback != nil || broadcast else {
            diagLog.warning("Settings URI Get: No response mechanism provided - provide callback=<url> or broadcast=true")
            return false
        }

        let response: [String: Any] = if let singleKey = key {
            handleSingleKeyGet(key: singleKey, displayUUID: displayUUID, requestId: responseId)
        } else {
            createErrorResponse(requestId: responseId, error: "No key specified", details: "Provide key=<name>")
        }

        if let callbackURL = callback {
            guard let recipient else {
                diagLog.warning("Settings URI Get: Refused callback without identified sender")
                return false
            }
            return sendCallbackResponse(response: response, callback: callbackURL, recipient: recipient)
        } else if broadcast {
            // Broadcast acknowledgments only to avoid exposing settings data to other listeners.
            return sendBroadcastResponse(response: broadcastAckResponse(forKey: key, requestId: responseId))
        }

        return false
    }

    private static func handleSingleKeyGet(key: String, displayUUID: String?, requestId: String) -> [String: Any] {
        let key = canonicalKey(key)
        switch key {
        case "all":
            return getAllSettings(requestId: requestId)
        case "displays":
            return getAllDisplays(requestId: requestId)
        case "display":
            if let uuid = displayUUID {
                return getSpecificDisplay(uuid: uuid, requestId: requestId)
            } else {
                return createErrorResponse(requestId: requestId, error: "Display UUID required", details: "Provide display=<uuid> when key=display")
            }
        case "version":
            return versionResponse(requestId: requestId)
        default:
            if let value = getSettingValue(key: key, displayUUID: displayUUID) {
                return [
                    "requestId": requestId,
                    "status": "success",
                    "key": key,
                    "data": value,
                ]
            } else {
                return createErrorResponse(requestId: requestId, error: "Setting not found or invalid key", details: "Key: \(key)")
            }
        }
    }

    /// Gets a single setting value with metadata.
    private static func getSettingValue(key: String, displayUUID: String?) -> [String: Any]? {
        if let perDisplay = PerDisplayURIKeys.key(key) {
            // An unknown display UUID has no configuration to read.
            return getDisplayConfiguration(forUUID: displayUUID).map(perDisplay.reading)
        }

        guard let entry = keyTable[key] else { return nil }

        switch entry.kind {
        case .boolean:
            return [
                "value": effectiveBool(for: entry),
                "type": "boolean",
            ]

        case let .double(min, max):
            return [
                "value": effectiveDouble(for: entry),
                "type": "double",
                "range": ["min": min, "max": max],
            ]

        case .enumeration:
            let rawValue = (Defaults.object(forKey: entry.defaultsKey) as? Int) ?? 0

            if key == "rehideStrategy", let strategy = RehideStrategy(rawValue: rawValue) {
                return [
                    "value": String(describing: strategy),
                    "rawValue": rawValue,
                    "type": "enum",
                    "validValues": ["smart": 0, "timed": 1, "focusedApp": 2],
                ]
            }

            return key == "settingsAppearance" ? SettingsAppearance.stored().uriValue : [
                "rawValue": rawValue,
                "type": "enum",
            ]

        case .integer, .string:
            return nil
        }
    }

    /// Gets all settings including per-display configurations.
    private static func getAllSettings(requestId: String) -> [String: Any] {
        var globalSettings: [String: [String: Any]] = [:]

        for key in supportedBooleanKeys where !perDisplayKeys.contains(key) {
            if let value = getSettingValue(key: key, displayUUID: nil) {
                globalSettings[key] = value
            }
        }

        for key in doubleKeys {
            if let value = getSettingValue(key: key, displayUUID: nil) {
                globalSettings[key] = value
            }
        }

        for key in enumKeys {
            if let value = getSettingValue(key: key, displayUUID: nil) {
                globalSettings[key] = value
            }
        }

        var displaysData: [String: [String: Any]] = [:]
        for screen in NSScreen.managedScreens {
            guard let uuid = Bridging.getDisplayUUIDString(for: screen.displayID) else { continue }
            displaysData[uuid] = getDisplayInfo(screen: screen, uuid: uuid)
        }

        let shortVersion = Bundle.main.versionString ?? "unknown"
        let buildVersion = Bundle.main.buildString ?? "unknown"

        return [
            "requestId": requestId,
            "status": "success",
            "data": [
                "appVersion": [
                    "value": shortVersion,
                    "build": buildVersion,
                ],
                "global": globalSettings,
                "displays": displaysData,
            ],
        ]
    }

    /// Gets the display configuration for a specific UUID, or the active display if nil.
    /// Returns nil if a specific UUID is provided but doesn't match any connected or persisted display.
    private static func getDisplayConfiguration(forUUID uuid: String?) -> DisplayThawBarConfiguration? {
        let configurations = Defaults.data(forKey: .displayThawBarConfigurations)
            .flatMap { try? JSONDecoder().decode([String: DisplayThawBarConfiguration].self, from: $0) }
            ?? [:]
        let globalConfiguration = Defaults.data(forKey: .globalDisplayConfiguration)
            .flatMap { try? JSONDecoder().decode(DisplayThawBarConfiguration.self, from: $0) }
            ?? .defaultConfiguration

        if let uuid {
            let connectedUUIDs = NSScreen.managedScreens.compactMap { Bridging.getDisplayUUIDString(for: $0.displayID) }
            let isConnected = connectedUUIDs.contains(uuid)
            let hasPersisted = configurations[uuid] != nil

            guard isConnected || hasPersisted else {
                return nil
            }
            return configurations[uuid] ?? globalConfiguration
        }

        guard let activeDisplayID = Bridging.getActiveMenuBarDisplayID(),
              let activeUUID = Bridging.getDisplayUUIDString(for: activeDisplayID)
        else {
            return globalConfiguration
        }
        return configurations[activeUUID] ?? globalConfiguration
    }

    private static func getDisplayInfo(screen: NSScreen, uuid: String) -> [String: Any] {
        let config = getDisplayConfiguration(forUUID: uuid) ?? .defaultConfiguration

        let displayID = screen.displayID
        let isConnected = CGDisplayIsActive(displayID) != 0

        return [
            "name": screen.localizedName,
            "isConnected": isConnected,
            "isPrimary": screen == NSScreen.main,
            "hasNotch": screen.hasNotch,
            "resolution": "\(Int(screen.frame.width))x\(Int(screen.frame.height))",
        ].merging(PerDisplayURIKeys.values(of: config)) { _, value in value }
    }

    private static func getAllDisplays(requestId: String) -> [String: Any] {
        var displays: [[String: Any]] = []

        for screen in NSScreen.managedScreens {
            guard let uuid = Bridging.getDisplayUUIDString(for: screen.displayID) else { continue }
            var info = getDisplayInfo(screen: screen, uuid: uuid)
            info["uuid"] = uuid
            displays.append(info)
        }

        return [
            "requestId": requestId,
            "status": "success",
            "data": ["displays": displays],
        ]
    }

    private static func getSpecificDisplay(uuid: String, requestId: String) -> [String: Any] {
        for screen in NSScreen.managedScreens {
            guard let screenUUID = Bridging.getDisplayUUIDString(for: screen.displayID),
                  screenUUID == uuid else { continue }

            var info = getDisplayInfo(screen: screen, uuid: uuid)
            info["uuid"] = uuid

            return [
                "requestId": requestId,
                "status": "success",
                "data": info,
            ]
        }

        // Check if we have config for disconnected display
        if let configs = Defaults.data(forKey: .displayThawBarConfigurations)
            .flatMap({ try? JSONDecoder().decode([String: DisplayThawBarConfiguration].self, from: $0) }),
           let config = configs[uuid]
        {
            return [
                "requestId": requestId,
                "status": "success",
                "data": [
                    "uuid": uuid,
                    "name": "Disconnected Display",
                    "isConnected": false,
                ].merging(PerDisplayURIKeys.values(of: config)) { _, value in value },
            ]
        }

        return createErrorResponse(requestId: requestId, error: "Display not found", details: "UUID: \(uuid)")
    }

    private static func createErrorResponse(requestId: String, error: String, details: String? = nil) -> [String: Any] {
        var response: [String: Any] = [
            "requestId": requestId,
            "status": "error",
            "error": error,
        ]
        if let details {
            response["details"] = details
        }
        return response
    }

    /// Schemes no callback opens with.
    private nonisolated static let blockedCallbackSchemes: Set<String> = ["file", "javascript", "data", "about", "blob", "rebrab", "rebrab-test"]

    /// Whether scheme is globally blocked on every outbound callback URL.
    nonisolated static func isBlockedCallbackScheme(_ scheme: String, ownScheme: String = Constants.urlScheme) -> Bool {
        let lowered = scheme.lowercased()
        return blockedCallbackSchemes.contains(lowered) || lowered == ownScheme.lowercased() || lowered.hasPrefix("x-apple-")
    }

    /// Sends response via callback URL to a verified recipient.
    static func sendCallbackResponse(
        response: [String: Any],
        callback: String,
        recipient: SettingsURISender,
        refuseOffMachineSchemes: Bool = false,
        policy: CallbackRecipient.DeliveryPolicy = .sendingCopyOrSignedHandler,
        ownScheme: String = Constants.urlScheme
    ) -> Bool {
        guard var components = URLComponents(string: callback) else {
            diagLog.error("Settings URI: route=callback reason=invalid-format")
            return false
        }

        guard let scheme = components.scheme?.lowercased(), !scheme.isEmpty else {
            diagLog.error("Settings URI: route=callback reason=missing-scheme")
            return false
        }

        if isBlockedCallbackScheme(scheme, ownScheme: ownScheme) || (refuseOffMachineSchemes && ItemEnumerationDump.refusedCallbackSchemes.contains(scheme)) {
            diagLog.error("Settings URI: route=callback reason=scheme-not-allowed")
            return false
        }

        guard let jsonData = try? JSONSerialization.data(withJSONObject: response, options: .sortedKeys),
              let jsonString = String(data: jsonData, encoding: .utf8)
        else {
            diagLog.error("Settings URI: route=callback reason=encode-failed")
            return false
        }

        var queryItems = components.queryItems ?? []
        queryItems.append(URLQueryItem(name: "data", value: jsonString))
        components.queryItems = queryItems

        guard let callbackURL = components.url else {
            diagLog.error("Settings URI: route=callback reason=compose-failed")
            return false
        }

        let success = openCallbackURL(callbackURL, recipient, policy)
        if success {
            diagLog.info("Settings URI: route=callback outcome=sent")
        } else {
            diagLog.error("Settings URI: route=callback reason=open-failed")
        }
        return success
    }

    /// Sends response via distributed notification.
    static func sendBroadcastResponse(response: [String: Any]) -> Bool {
        guard let jsonData = try? JSONSerialization.data(withJSONObject: response, options: .sortedKeys),
              let jsonString = String(data: jsonData, encoding: .utf8)
        else {
            diagLog.error("Settings URI Get: Failed to encode broadcast response")
            return false
        }

        postBroadcastJSON(jsonString)

        diagLog.info("Settings URI Get: Broadcasted response via distributed notification")
        return true
    }
}

// MARK: - Notification Names

extension Notification.Name {
    /// Posted when a setting is changed externally via Settings URI scheme.
    static let settingsDidChangeViaURI = Notification.Name("com.amanthanvi.rebrab.settingsDidChangeViaURI")

    /// Posted when a per-display setting is changed externally via Settings URI scheme.
    static let perDisplaySettingsDidChangeViaURI = Notification.Name("com.amanthanvi.rebrab.perDisplaySettingsDidChangeViaURI")

    /// Posted when a get request response is broadcast via distributed notification.
    static let settingsURIGetResponse = Notification.Name("com.amanthanvi.rebrab.settingsURIGetResponse")

    /// Posted when the Settings URI whitelist changes.
    static let settingsURIWhitelistDidChange = Notification.Name("com.amanthanvi.rebrab.settingsURIWhitelistDidChange")
}
