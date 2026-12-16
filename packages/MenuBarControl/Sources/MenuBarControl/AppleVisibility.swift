//
//  AppleVisibility.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControlCore

/// Only a verified write counts as concealed. A switch changed in System Settings stays out
/// until another explicit request, even if the recorded layout still asks to hide that item.
public struct AppleVisibilityOutcome: Sendable {
    public var hidden: Set<AppleMenuSwitch> = []
    public var leftAlone: Set<AppleMenuSwitch> = []
    public var failures: [String] = []
    public var accessLapsed = false
}

extension MenuBarController {
    /// Reconciles the five Control Center switches and the separate Input menu switch.
    /// A missing value is a system default. Only a drawn original can establish it was on.
    /// A restore touches only journaled switches, even when the desired set is empty.
    public func reconcileAppleItems(
        hiding: Set<AppleMenuSwitch>,
        observed: Set<AppleMenuSwitch> = [],
        only selected: Set<AppleMenuSwitch>? = nil,
        standard: Bool = false,
        restoringStandard: Set<AppleMenuSwitch> = [],
        authorizeBeforeWrite: (@Sendable () throws -> Void)? = nil
    ) throws -> AppleVisibilityOutcome {
        try journal.lock.withLock {
            let entries = try journal.load().appleHides
            var outcome = AppleVisibilityOutcome()
            guard !hiding.isEmpty || !entries.isEmpty else { return outcome }
            try requireWriteGrant(.tracked)
            for item in AppleMenuSwitch.allCases where entries[item] != nil || hiding.contains(item) {
                // Resolve provenance under the same lock as the write. A concurrent
                // switch to Per-app must never let a stale stop undo that mode's hide.
                let release = restoringStandard.contains(item) && entries[item]?.standard == true
                if let selected, !selected.contains(item), !release { continue }
                do {
                    let operation = AppleVisibilityOperation(
                        control: self,
                        item: item,
                        conceal: hiding.contains(item),
                        standard: standard,
                        observed: observed.contains(item),
                        authorize: authorizeBeforeWrite
                    )
                    let result = try withAccess(.tracked, authorizeBeforeRetry: authorizeBeforeWrite) { try operation.apply() }
                    switch result {
                    case .hidden: outcome.hidden.insert(item)
                    case .external: outcome.leftAlone.insert(item)
                    case .unchanged: break
                    }
                } catch {
                    if case PreferenceError.accessDenied = error { outcome.accessLapsed = true }
                    outcome.failures.append("Apple items: \(item.rawValue) could not be verified")
                }
            }
            return outcome
        }
    }
}

/// A single preference under the mechanism lock. An interrupted hide or restore always
/// leaves enough information to finish from a fresh read, including an absent original.
private struct AppleVisibilityOperation {
    enum Result { case hidden, external, unchanged }

    let control: MenuBarController
    let item: AppleMenuSwitch
    let conceal: Bool
    let standard: Bool
    let observed: Bool
    let authorize: (@Sendable () throws -> Void)?

    private var container: PreferenceContainer {
        let group = control.allowance.container
        return item == .textInput ? .textInputMenu(home: group.homeDirectory) : group
    }

    private var preferences: any PreferenceStore { control.allowance.preferences }

    func apply() throws -> Result {
        try authorize?()
        let current = try read()
        let entry = try control.journal.load().appleHides[item]
        if let entry, current != false {
            // An absent key cannot prove that an explicitly enabled original is restored.
            if current == nil, entry.original == true {
                throw WriteError.notApplied(key: item.rawValue, expected: .bool(true), found: nil)
            }
            // A changed switch is the user's. An interrupted attempt with no effect can be retried.
            if entry.confirmed || entry.original != current || !conceal {
                try retire()
                return entry.confirmed || entry.original != current ? .external : .unchanged
            }
        }
        if conceal {
            if current == false {
                guard let entry else { return .unchanged }
                if !entry.confirmed || (entry.standard == true) != standard { try confirm() }
                return .hidden
            }
            guard current == true || observed || entry != nil else { return .unchanged }
            // An imported assignment, or a pre-upgrade guess about an unnamed
            // extra, is not evidence of a live system item.
            guard !standard || observed || entry != nil else { return .unchanged }
            try preferences.requireWriteAccess(in: container)
            try authorize?()
            try control.journal.update { $0.recordAppleHide(item, original: current, standard: standard) }
            try change(from: current, to: false, createdIntent: entry == nil)
            try confirm()
            return .hidden
        }
        if let entry {
            try change(from: false, to: entry.original)
            try retire()
        }
        return .unchanged
    }

    private func change(from previous: Bool?, to desired: Bool?, createdIntent: Bool = false) throws {
        do {
            guard try read() == previous else { throw WriteError.externalTrackedChange(bundleID: item.rawValue) }
            try authorize?()
        } catch {
            // No setter ran. Undo only the intent created by this attempt, so an unrelated
            // off switch can never be mistaken for its result. Earlier uncertainty survives.
            if createdIntent { try control.journal.update { $0.removeAppleHide(item) } }
            throw error
        }
        // A setter can throw after changing the switch. Retain the entry from this point on.
        try preferences.write(desired.map(PlistValue.bool), forKey: item.rawValue, in: container)
        let result = try read()
        guard result == desired else {
            throw WriteError.notApplied(key: item.rawValue, expected: desired.map(PlistValue.bool), found: result.map(PlistValue.bool))
        }
    }

    private func read() throws -> Bool? {
        guard let value = try preferences.read(item.rawValue, in: container) else { return nil }
        guard case .bool(let flag) = value else { throw PreferenceError.conversion("expected an Apple menu bar switch") }
        return flag
    }

    private func confirm() throws {
        try authorize?()
        try control.journal.update { $0.confirmAppleHide(item, standard: standard) }
    }

    private func retire() throws {
        try authorize?()
        try control.journal.update { $0.removeAppleHide(item) }
    }
}
