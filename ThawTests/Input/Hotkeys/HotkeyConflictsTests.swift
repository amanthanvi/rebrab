//
//  HotkeyConflictsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw
import ThawUI

/// HK-017: a combination saved in any of the four shortcut stores can't be recorded for another shortcut.
@MainActor
@Suite("One shortcut, one action")
struct HotkeyConflictsTests {
    private static let optionCommandK = KeyCombination(key: .k, modifiers: [.command, .option])
    private static let commandK = KeyCombination(key: .k, modifiers: .command)
    private static let optionCommandJ = KeyCombination(key: .j, modifiers: [.command, .option])

    /// One owner of each kind, keyed as its store keys it.
    private nonisolated static func owner(_ kind: HotkeyOwner.Kind) -> HotkeyOwner {
        switch kind {
        case .action: HotkeyOwner(kind: .action, id: HotkeyAction.toggleZenMode.rawValue)
        case .profile: HotkeyOwner(kind: .profile, id: "7D2C1B9E-3F4A-4E6B-9C1D-2A3B4C5D6E7F")
        case .item: HotkeyOwner(kind: .item, id: "com.example.app:Item-0")
        case .notch: HotkeyOwner(kind: .notch, id: "nowPlaying.playPause")
        }
    }

    private nonisolated static func pairs() -> [(HotkeyOwner.Kind, HotkeyOwner.Kind)] {
        HotkeyOwner.Kind.allCases.flatMap { holder in
            HotkeyOwner.Kind.allCases.filter { $0 != holder }.map { (holder, $0) }
        }
    }

    private func scratch(_ name: String = #function) throws -> UserDefaults {
        let suite = "HotkeyConflictsTests.\(name)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func save(_ combination: KeyCombination?, for owner: HotkeyOwner, in defaults: UserDefaults) throws {
        try owner.kind.store(defaults: defaults).set(combination, for: owner.id)
    }

    private func saved(_ owner: HotkeyOwner, in defaults: UserDefaults) throws -> KeyCombination? {
        try owner.kind.store(defaults: defaults).rawBindings()[owner.id].flatMap(HotkeyBindingStore.combination(from:))
    }

    /// A hotkey for owner that saves what it is given to its own store, as the app's hotkeys do.
    private func hotkey(_ owner: HotkeyOwner, in defaults: UserDefaults, holding combination: KeyCombination? = nil) -> Hotkey {
        let action: HotkeyAction = switch owner.kind {
        case .action: HotkeyAction(rawValue: owner.id) ?? .toggleZenMode
        case .profile: .profileApply
        case .item: .openMenuBarItem
        case .notch: .notchModuleAction
        }
        let hotkey = Hotkey(action: action, keyCombination: combination, owner: owner.kind == .action ? nil : owner)
        hotkey.keyCombinationDidChange = { [unowned hotkey] in
            try? owner.kind.store(defaults: defaults).set(hotkey.keyCombination, for: owner.id)
        }
        return hotkey
    }

    @Test("A combination one store holds is refused for a shortcut in another, which saves nothing", arguments: pairs())
    func eachPairOfStores(holderKind: HotkeyOwner.Kind, recorderKind: HotkeyOwner.Kind) throws {
        let defaults = try scratch("\(#function).\(holderKind).\(recorderKind)")
        let holder = Self.owner(holderKind)
        let recorder = Self.owner(recorderKind)
        try save(Self.optionCommandK, for: holder, in: defaults)
        let hotkey = hotkey(recorder, in: defaults)
        #expect(hotkey.owner == recorder)

        #expect(!hotkey.record(Self.optionCommandK, saved: HotkeyConflicts.saved(defaults: defaults)))
        #expect(hotkey.refusedFor == holder)
        #expect(hotkey.keyCombination == nil)
        #expect(try saved(recorder, in: defaults) == nil)
        #expect(try saved(holder, in: defaults) == Self.optionCommandK, "The binding that holds it is left alone")
    }

    @Test("Recording a shortcut's own combination again isn't a conflict", arguments: HotkeyOwner.Kind.allCases)
    func reRecordingItsOwn(kind: HotkeyOwner.Kind) throws {
        let defaults = try scratch("\(#function).\(kind)")
        let owner = Self.owner(kind)
        try save(Self.optionCommandK, for: owner, in: defaults)
        let hotkey = hotkey(owner, in: defaults, holding: Self.optionCommandK)

        #expect(hotkey.record(Self.optionCommandK, saved: HotkeyConflicts.saved(defaults: defaults)))
        #expect(hotkey.refusedFor == nil)
        #expect(hotkey.keyCombination == Self.optionCommandK)
    }

    @Test("A cleared shortcut frees its combination, and clearing is never refused")
    func clearingFreesIt() throws {
        let defaults = try scratch()
        let holder = Self.owner(.profile)
        let holding = hotkey(holder, in: defaults, holding: Self.optionCommandK)
        try save(Self.optionCommandK, for: holder, in: defaults)
        let recorder = hotkey(Self.owner(.item), in: defaults)
        #expect(!recorder.record(Self.optionCommandK, saved: HotkeyConflicts.saved(defaults: defaults)))

        #expect(holding.record(nil, saved: HotkeyConflicts.saved(defaults: defaults)))
        #expect(try saved(holder, in: defaults) == nil)
        #expect(recorder.record(Self.optionCommandK, saved: HotkeyConflicts.saved(defaults: defaults)))
        #expect(recorder.refusedFor == nil, "A later recording that goes through clears the refusal")
        #expect(try saved(Self.owner(.item), in: defaults) == Self.optionCommandK)
    }

    @Test("The same key with other modifiers, or another key with the same modifiers, isn't a conflict")
    func otherCombinations() throws {
        let defaults = try scratch()
        try save(Self.optionCommandK, for: Self.owner(.action), in: defaults)
        let hotkey = hotkey(Self.owner(.notch), in: defaults)

        #expect(hotkey.record(Self.commandK, saved: HotkeyConflicts.saved(defaults: defaults)))
        #expect(hotkey.record(Self.optionCommandJ, saved: HotkeyConflicts.saved(defaults: defaults)))
        #expect(try saved(Self.owner(.notch), in: defaults) == Self.optionCommandJ)
    }

    @Test("A refused recording keeps the shortcut it had, saved and shown")
    func refusalKeepsTheOldBinding() throws {
        let defaults = try scratch()
        let recorder = Self.owner(.item)
        try save(Self.optionCommandK, for: Self.owner(.action), in: defaults)
        try save(Self.commandK, for: recorder, in: defaults)
        let hotkey = hotkey(recorder, in: defaults, holding: Self.commandK)
        var changes = 0
        hotkey.keyCombinationDidChange = { changes += 1 }

        #expect(!hotkey.record(Self.optionCommandK, saved: HotkeyConflicts.saved(defaults: defaults)))
        #expect(hotkey.keyCombination == Self.commandK)
        #expect(try saved(recorder, in: defaults) == Self.commandK)
        #expect(changes == 0)

        hotkey.setRecording(true)
        #expect(hotkey.refusedFor == nil, "The next recording starts without the old refusal")
        hotkey.setRecording(false)
    }

    @Test("Where several hold a combination, the first by store and key is named")
    func stableHolder() throws {
        let defaults = try scratch()
        try save(Self.optionCommandK, for: Self.owner(.notch), in: defaults)
        try save(Self.optionCommandK, for: Self.owner(.profile), in: defaults)
        let saved = HotkeyConflicts.saved(defaults: defaults)
        #expect(HotkeyConflicts.owner(holding: Self.optionCommandK, otherThan: Self.owner(.item), in: saved) == Self.owner(.profile))
        #expect(HotkeyConflicts.owner(holding: Self.optionCommandK, otherThan: Self.owner(.profile), in: saved) == Self.owner(.notch))
        #expect(HotkeyConflicts.owner(holding: nil, otherThan: nil, in: saved) == nil)
    }

    @Test("A saved clash shows only on the shortcut that couldn't claim it, and not while it records")
    func savedClash() throws {
        let defaults = try scratch()
        let winner = Self.owner(.action)
        let loser = Self.owner(.profile)
        try save(Self.optionCommandK, for: winner, in: defaults)
        try save(Self.optionCommandK, for: loser, in: defaults)
        let saved = HotkeyConflicts.saved(defaults: defaults)
        let hotkey = hotkey(loser, in: defaults, holding: Self.optionCommandK)

        hotkey.isEnabledInApp = false
        #expect(hotkey.savedConflict(saved: saved) == winner)
        hotkey.setRecording(true)
        #expect(hotkey.savedConflict(saved: saved) == nil)
        hotkey.setRecording(false)
        hotkey.isEnabledInApp = true
        #expect(hotkey.savedConflict(saved: saved) == nil, "The one that holds the combination has nothing to say")
    }

    @Test("A note names the other shortcut as the Shortcuts pane does, and never names a locked item")
    func notes() throws {
        let names = HotkeyOwnerNames(
            profile: { $0 == Self.owner(.profile).id ? "Work" : nil },
            item: { _ in "Clock" },
            isScreened: { $0 == "com.example.app:Locked" },
            notch: { _ in nil }
        )
        #expect(names.name(of: HotkeyOwner(kind: .action, id: HotkeyAction.toggleHiddenSection.rawValue)) == "“Show or hide hidden items”")
        #expect(names.name(of: Self.owner(.profile)) == "“Work”")
        #expect(names.name(of: HotkeyOwner(kind: .profile, id: "gone")) == "a profile")
        #expect(names.name(of: Self.owner(.item)) == "“Clock”")
        #expect(names.name(of: HotkeyOwner(kind: .item, id: "com.example.app:Locked")) == "a menu bar item")
        #expect(names.name(of: Self.owner(.notch)) == "a Notch action")

        let defaults = try scratch()
        try save(Self.optionCommandK, for: Self.owner(.profile), in: defaults)
        let hotkey = hotkey(Self.owner(.action), in: defaults)
        hotkey.record(Self.optionCommandK, saved: HotkeyConflicts.saved(defaults: defaults))
        #expect(names.note(for: hotkey) == "Already used for “Work”.")
    }
}
