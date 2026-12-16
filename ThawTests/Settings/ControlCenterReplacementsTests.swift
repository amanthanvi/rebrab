//
//  ControlCenterReplacementsTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// Layout shows the replacement settings as one switch with a list of
/// items under it. These pin how both read the settings and what they
/// write back.
@MainActor
@Suite("Control Center replacements switch")
struct ControlCenterReplacementsTests {
    @Test("Off only when nothing is replaced")
    func offWhenNothingIsReplaced() {
        #expect(!ControlCenterReplacements(modules: false).isOn)
        #expect(ControlCenterReplacements(modules: true).isOn)
    }

    @Test("Turning it on replaces every listed module")
    func turningOnSetsAll() {
        var replacements = ControlCenterReplacements(modules: false)
        replacements.isOn = true
        #expect(replacements == ControlCenterReplacements(modules: true))
    }

    @Test("Turning it off brings the originals back")
    func turningOffClearsAll() {
        var replacements = ControlCenterReplacements(modules: true, skipped: [.focus])
        replacements.isOn = false
        #expect(replacements == ControlCenterReplacements(modules: false))
    }

    @Test("Each listed item reads as replaced only while it is")
    func listReadsEachItem() {
        let replacements = ControlCenterReplacements(modules: true, skipped: [.airDrop])
        #expect(replacements.isReplaced(.focus))
        #expect(!replacements.isReplaced(.airDrop))
    }

    @Test("Time Machine and the Input menu use original icons, never replacements")
    func timeMachineAndInputAreNotOffered() {
        #expect(ControlCenterReplacements.listed == ControlCenterReplacements.moduleItems)
        var replacements = ControlCenterReplacements(modules: false)
        replacements.isOn = true
        replacements.setReplaced(.timeMachine, true)
        replacements.setReplaced(.textInput, true)
        #expect(!replacements.isReplaced(.timeMachine))
        #expect(!replacements.isReplaced(.textInput))
        #expect(replacements == ControlCenterReplacements(modules: true))
    }

    @Test("Under the list, a notice says why Time Machine and the Input menu stay, and where to turn them off")
    func noticeExplainsWhatIsNotReplaced() throws {
        #expect(SystemExtraTakeoverNotice.text(isListShown: false) == nil)
        let notice = try #require(SystemExtraTakeoverNotice.text(isListShown: true))
        #expect(notice.contains("Time Machine") && notice.contains("Input menu"))
        #expect(notice.contains("either hiding method") && notice.contains("Input menu in Per-app"))
        #expect(notice.contains("Menu Bar"), "Time Machine's switch is in System Settings › Menu Bar")
        #expect(notice.contains("Keyboard"), "the Input menu's is in Keyboard › Text Input")
        #expect(!notice.contains("Control Center"), "macOS 27 calls the pane Menu Bar")
    }

    @Test("Old Time Machine and Input menu settings don’t turn the switch on", .scratchDefaults)
    func oldSettingsAreIgnored() {
        let settings = LayoutSettings()
        settings.enableModuleStandIns = false
        settings.enableTimeMachineTakeover = true
        settings.enableTextInputTakeover = true
        #expect(!settings.controlCenterReplacements.isOn)
    }

    @Test("Leaving one module out keeps the others replaced")
    func leavingOneModuleOut() {
        var replacements = ControlCenterReplacements(modules: true)
        replacements.setReplaced(.nowPlaying, false)
        #expect(replacements.modules)
        #expect(replacements.skipped == [.nowPlaying])
        #expect(replacements.isOn)
    }

    @Test("Leaving every module out turns the modules off and forgets the list")
    func leavingAllModulesOut() {
        var replacements = ControlCenterReplacements(modules: true)
        for module in ControlCenterReplacements.moduleItems {
            replacements.setReplaced(module, false)
        }
        #expect(replacements == ControlCenterReplacements(modules: false))
    }

    @Test("Picking one module while none are replaced replaces only that one")
    func pickingOneModule() {
        var replacements = ControlCenterReplacements(modules: false)
        replacements.setReplaced(.focus, true)
        #expect(replacements.isReplaced(.focus))
        #expect(!replacements.isReplaced(.airDrop))
        #expect(!replacements.isReplaced(.nowPlaying))
        #expect(!replacements.isReplaced(.userSwitcher))
    }

    @Test("Turning the switch on again starts from every item")
    func turningOnClearsTheList() {
        var replacements = ControlCenterReplacements(modules: true, skipped: [.focus])
        replacements.isOn = true
        #expect(ControlCenterReplacements.listed.allSatisfy { replacements.isReplaced($0) })
    }

    @Test("The module choice round-trips through the settings", .scratchDefaults)
    func storesTheChoice() {
        let settings = LayoutSettings()
        settings.controlCenterReplacements = ControlCenterReplacements(modules: true, skipped: [.userSwitcher])
        #expect(settings.skippedModuleStandIns == ["user"])
        #expect(settings.controlCenterReplacements.skipped == [.userSwitcher])
        #expect(Defaults.store.stringArray(forKey: "SkippedModuleStandIns") == ["user"])
    }
}
