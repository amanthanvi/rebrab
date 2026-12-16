//
//  NotchSuiteController+Profiles.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
import ThawModuleKit

extension NotchSuiteController {
    /// Each offered module's declared profile keys, by module ID.
    var profileModuleKeys: [String: [String]] {
        Dictionary(modules.map { ($0.id.rawValue, $0.type.profileKeys) }, uniquingKeysWith: { first, _ in first })
    }

    /// The notch arrangement now, for a profile.
    func notchProfilePart() -> NotchProfilePart {
        .capture(from: settings.store, moduleKeys: profileModuleKeys)
    }

    /// Why a profile switch may not turn `id` on, or nil when it may. A switch never raises a
    /// permission prompt. Only access needed at startup counts. Optional network and
    /// user-initiated controls retain their own authorization checks.
    func profileMayNotTurnOn(_ id: ModuleID) -> String? {
        guard let entry = entry(id) else { return nil }
        let name = String(localized: entry.name)
        if id == "clipboard" || id == "agents" {
            return String(localized: "Turn on \(name) yourself in Notch settings.")
        }
        if safeMode.isKeptOff(id.rawValue) || failedModules.contains(id) {
            return String(localized: "\(name) wasn't turned on: it stays off after a crash.")
        }
        if !entry.type.worksWithoutNetwork, !NotchNetworkAccess.isAllowed(id, store: settings.store) {
            return String(localized: "\(name) wasn't turned on: its network access is off.")
        }
        // Making a module reads nothing, so its permissions can be read before it starts.
        let permissions = running[id]?.permissionsAtStart ?? entry.make().permissionsAtStart
        if permissions.contains(where: { permissionStatus($0) != .granted }) {
            return String(localized: "\(name) wasn't turned on: it needs a permission \(Constants.displayName) hasn't been given.")
        }
        return nil
    }

    /// Applies a profile's notch part: its
    /// settings, then its modules through the Settings switch, so safe mode and admission apply
    /// as they do to a click there. Returns what a switch couldn't turn on, and why.
    @discardableResult
    func applyNotchProfilePart(_ part: NotchProfilePart) -> [String] {
        guard registry.isAvailable else { return [] }
        let part = part.restricted(toModuleKeys: profileModuleKeys)
        let store = settings.store
        applySuiteValues(part, to: store)
        var changed = Set<ModuleID>()
        for (module, values) in part.modules {
            for (key, value) in values {
                let defaultsKey = NotchProfilePart.moduleDefaultsKey(module, key)
                guard store.object(forKey: defaultsKey).flatMap(NotchProfileValue.init(plist:)) != value else { continue }
                store.set(value.plist, forKey: defaultsKey)
                changed.insert(ModuleID(rawValue: module))
            }
        }
        settings.reload()
        // A module reads its settings as it starts: one whose settings changed starts again.
        for id in changed where running[id] != nil {
            stopModule(id)
        }
        var skipped: [String] = []
        if let wanted = part.suite[NotchProfilePart.enabledModulesKey]?.strings.map({ Set($0.map(ModuleID.init(rawValue:))) }) {
            for entry in modules where wanted.contains(entry.id) != settings.isModuleEnabled(entry.id) {
                let turningOn = wanted.contains(entry.id)
                if turningOn, let reason = profileMayNotTurnOn(entry.id) {
                    skipped.append(reason)
                    continue
                }
                settings.setModule(entry.id, enabled: turningOn)
            }
        }
        apply()
        return skipped
    }

    private func applySuiteValues(_ part: NotchProfilePart, to store: UserDefaults) {
        for (key, value) in part.suite where key != NotchProfilePart.enabledModulesKey {
            if NotchProfilePart.pageHolds.contains(key) {
                if value == NotchProfilePart.followsTray {
                    store.removeObject(forKey: key)
                    continue
                }
                guard case let .number(seconds) = value, NotchSettings.hotkeyHolds.contains(seconds) else { continue }
            }
            store.set(value.plist, forKey: key)
        }
    }

    /// Applies the profile's notch part, if it has one; a profile without leaves the notch alone.
    @discardableResult
    func applyNotchPart(of profile: Profile) -> [String] {
        profile.notch.map(applyNotchProfilePart) ?? []
    }
}
