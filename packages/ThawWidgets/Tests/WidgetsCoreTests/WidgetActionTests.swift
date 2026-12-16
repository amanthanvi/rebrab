//
//  WidgetActionTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing
@testable import WidgetsCore

@Suite("Keyboard shortcuts a widget may post")
struct KeyboardShortcutTests {
    @Test("A shortcut is read from its text and written back the same way", arguments: [
        "cmd+shift+4", "ctrl+opt+cmd+a", "cmd+space", "f5", "left", "shift+f12", "opt+left",
    ])
    func roundTrip(text: String) throws {
        let shortcut = try #require(KeyboardShortcut.parse(text))
        #expect(KeyboardShortcut.parse(shortcut.text) == shortcut)
    }

    @Test("A bare typing key, an unknown key or modifier, or a repeated modifier isn't a shortcut", arguments: [
        "a", "shift+a", "4", "space", "return", "cmd+", "cmd+nope", "hyper+a", "cmd+cmd+a", "", "+", "cmd+shift", "escape",
    ])
    func refused(text: String) {
        #expect(KeyboardShortcut.parse(text) == nil)
    }

    /// The key a shortcut resolves to on a real layout (tables read from the system: RealKeyboardLayouts).
    private func code(_ text: String, on layout: KeyboardLayoutTable) throws -> CGKeyCode? {
        try #require(KeyboardShortcut.parse(text)).keyCode(on: layout)
    }

    @Test("⇧ with a digit finds the digit's key on every real layout, with or without ⌘", arguments: [
        ("cmd+shift+4", 21), ("ctrl+shift+4", 21), ("opt+shift+4", 21), ("cmd+4", 21), ("ctrl+shift+1", 18),
    ])
    func shiftedDigitsOnUS(text: String, expected: Int) throws {
        // The US ⇧ layer types $, but the shortcut is read in its ⌘ state: ⌘ types the digit, and without ⌘ the plain layer does.
        #expect(try code(text, on: RealKeyboardLayouts.us) == CGKeyCode(expected))
        for layout in [RealKeyboardLayouts.german, RealKeyboardLayouts.russian, RealKeyboardLayouts.dvorakQwertyCommand, RealKeyboardLayouts.hebrew]
            where text.hasPrefix("cmd") || text.hasPrefix("ctrl") {
            #expect(try code(text, on: layout) == CGKeyCode(expected), "\(text)")
        }
    }

    @Test("AZERTY: its ⌘ layer types symbols on the digit row, so ⌘⇧4 and ⌘1 are found in the ⇧ layer")
    func azerty() throws {
        let french = RealKeyboardLayouts.french
        #expect(try code("cmd+shift+4", on: french) == 21)
        // ⌘1 is the key that types 1 with ⇧ and & without; it is posted without ⇧, as an AZERTY user presses it.
        #expect(try code("cmd+1", on: french) == 18)
        #expect(try #require(KeyboardShortcut.parse("cmd+1")).flags == .maskCommand)
        // On AZERTY ⌘A is the key at the US Q position: posting the US code would send ⌘Q and quit the front app.
        #expect(try code("cmd+a", on: french) == 12)
        #expect(try code("cmd+q", on: french) == 0)
        #expect(try code("cmd+w", on: french) == 6)
        // M is its own key on AZERTY (41), not the one at the US M position, which types a comma.
        #expect(try code("cmd+m", on: french) == 41)
        #expect(KeyboardShortcut.parse("cmd+,") == nil, "only letters and digits are shortcut keys")
    }

    @Test("Dvorak – QWERTY ⌘ and Russian: ⌘ shortcuts are matched in the ⌘ layer, ⌃ ones in the plain layer or the control layer")
    func commandLayerAndControlLayer() throws {
        let dvorak = RealKeyboardLayouts.dvorakQwertyCommand
        #expect(try code("cmd+o", on: dvorak) == 31)
        #expect(try code("cmd+q", on: dvorak) == 12)
        // Without ⌘ the plain Dvorak layer is used, where O is on the key a QWERTY keyboard calls S.
        #expect(try code("ctrl+o", on: dvorak) == 1)
        let russian = RealKeyboardLayouts.russian
        #expect(try code("cmd+o", on: russian) == 31)
        #expect(try code("cmd+a", on: russian) == 0)
        // Russian types no Latin letter plainly, so ⌃A is the key whose control layer types ^A.
        #expect(try code("ctrl+a", on: russian) == 0)
        #expect(try code("ctrl+o", on: russian) == 31)
        let hebrew = RealKeyboardLayouts.hebrew
        #expect(try code("ctrl+a", on: hebrew) == 0)
        #expect(try code("ctrl+z", on: hebrew) == 6)
        #expect(try code("cmd+s", on: hebrew) == 1)
        // German ⌘Y is the key at the US Z position.
        #expect(try code("cmd+y", on: RealKeyboardLayouts.german) == 6)
    }

    @Test("⌃M and ⌃I are the M and I keys, never Return or Tab, on layouts whose plain layers have no Latin letters")
    func controlLettersAreNotReturnOrTab() throws {
        for layout in [RealKeyboardLayouts.russian, RealKeyboardLayouts.hebrew, RealKeyboardLayouts.greek] {
            #expect(try code("ctrl+m", on: layout) == 46)
            #expect(try code("ctrl+shift+m", on: layout) == 46)
            #expect(try code("ctrl+opt+m", on: layout) == 46)
            #expect(try code("ctrl+i", on: layout) == 34)
        }
    }

    @Test("Return, Tab and Space are never chosen for a character on any real layout, with any modifiers")
    func neverTheFixedKeys() throws {
        let layouts = [
            RealKeyboardLayouts.us, RealKeyboardLayouts.french, RealKeyboardLayouts.german, RealKeyboardLayouts.russian,
            RealKeyboardLayouts.dvorakQwertyCommand, RealKeyboardLayouts.hebrew, RealKeyboardLayouts.greek,
        ]
        let fixed = Set(KeyboardShortcut.fixedKeyCodes.values)
        for layout in layouts {
            for key in KeyboardShortcut.characterKeys.sorted() {
                for modifiers in ["cmd", "ctrl", "cmd+shift", "ctrl+shift", "ctrl+opt", "opt"] {
                    if let found = try? #require(KeyboardShortcut.parse("\(modifiers)+\(key)")).keyCode(on: layout) {
                        #expect(!fixed.contains(found), "\(modifiers)+\(key) gave \(found)")
                    }
                }
            }
        }
    }

    @Test("A ⌃ key that types another Latin letter plainly isn't taken for the letter its control character names")
    func controlLayerNamesOnlyUnclaimedKeys() throws {
        // Anjal types the control character of B on a key that types P: the key is P's, not B's.
        let table = KeyboardLayoutTable(layers: [
            .init(command: false, shift: false): [11: "p", 12: "ப"],
            .init(command: false, shift: true): [11: "p"],
            .init(command: false, shift: false, control: true): [11: "b", 12: "b"],
        ])
        #expect(try code("ctrl+b", on: table) == 12)
        let onlyClaimed = KeyboardLayoutTable(layers: [
            .init(command: false, shift: false): [11: "p"],
            .init(command: false, shift: false, control: true): [11: "b"],
        ])
        #expect(try code("ctrl+b", on: onlyClaimed) == nil)
    }

    @Test("Without ⌘ the ⌘ layer arbitrates: ⇧ and ⌃ candidates that type another character are dropped, on the layouts that put digits on ⇧ of a letter key or follow another map")
    func commandLayerArbitrates() throws {
        // Macedonian: ⇧ puts S on the Y key; the ⌃ layer's S is the S key.
        #expect(try code("ctrl+s", on: RealKeyboardLayouts.macedonian) == 1)
        // Lao: its ⇧ digits are scrambled across the digit row; ⌃5 is the key that types 5 with ⌘.
        #expect(try code("ctrl+5", on: RealKeyboardLayouts.lao) == 23)
        // The ISO §/± key (10) is not 0: ⌃0 is key 29.
        #expect(try code("ctrl+0", on: RealKeyboardLayouts.arabic) == 29)
        #expect(try code("ctrl+0", on: RealKeyboardLayouts.zhuyin) == 29)
        // 390 Hangul types digits on ⇧ of letter keys, which would be ⌃Return for ⌃1: the ⌘ layer's key is.
        #expect(try code("ctrl+1", on: RealKeyboardLayouts.hangul390) == 18)
        #expect(try code("ctrl+7", on: RealKeyboardLayouts.hangul390) == 26)
        // The layouts whose layers disagree keep the plain layer for ⌃ (see KeyboardLayoutTable).
        #expect(try code("cmd+o", on: RealKeyboardLayouts.tifinaghAzerty) != nil)
    }

    @Test("Across every installed layout, no ⌘ or ⌃ shortcut posts a key that types a different letter or digit")
    @MainActor
    func everyInstalledLayout() throws {
        // Read at test time, selecting and enabling nothing. The ⌘ layers are checked in the ⌘ layer, which is QWERTY on
        // Dvorak – QWERTY ⌘; the others in the plain and ⇧ layers.
        let filter = [kTISPropertyInputSourceType as String: kTISTypeKeyboardLayout as String] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource], !list.isEmpty else { return }
        let fixed = Set(KeyboardShortcut.fixedKeyCodes.values)
        var layouts = 0
        var resolved = 0
        var fixedHits = 0
        var differentLetter = 0
        var knownDisagreements = 0
        // Two layouts whose own layers disagree: Tifinagh – AZERTY (⌘ is AZERTY, ⌃ is QWERTY) and Hebrew – PC (⌃ swaps A and S).
        // The ⌃ layer is not asked there (documented in KeyboardLayoutTable and PERMISSIONS.md); the ⌘ layer still is.
        let disagreeing: Set<String> = ["com.apple.keylayout.Tifinagh-AZERTY", "com.apple.keylayout.Hebrew-PC"]
        func latin(_ text: String?) -> String? {
            guard let text, text.unicodeScalars.count == 1, let scalar = text.unicodeScalars.first, scalar.isASCII,
                  scalar.properties.isAlphabetic || (scalar.value >= 0x30 && scalar.value <= 0x39)
            else { return nil }
            return text
        }
        for source in list {
            guard let table = KeyboardLayoutTable.table(for: source) else { continue }
            layouts += 1
            let plain = KeyboardLayoutTable.Layer(command: false, shift: false)
            let command = KeyboardLayoutTable.Layer(command: true, shift: false)
            for key in KeyboardShortcut.characterKeys.sorted() {
                for modifiers in ["cmd", "cmd+shift", "ctrl", "ctrl+shift", "ctrl+opt"] {
                    guard let shortcut = KeyboardShortcut.parse("\(modifiers)+\(key)"), let found = shortcut.keyCode(on: table) else { continue }
                    resolved += 1
                    if fixed.contains(found) { fixedHits += 1 }
                    #expect(!fixed.contains(found), "\(modifiers)+\(key) gave a fixed key \(found)")
                    let usesCommand = modifiers.hasPrefix("cmd")
                    if usesCommand {
                        // ⌘ shortcuts are read in the ⌘ layer (unshifted, then ⇧), which is QWERTY on Dvorak – QWERTY ⌘.
                        for layer in [command, KeyboardLayoutTable.Layer(command: true, shift: true)] {
                            guard let typed = latin(table.layers[layer]?[found]) else { continue }
                            if typed != key { differentLetter += 1 }
                            #expect(typed == key, "\(layout(source)): \(modifiers)+\(key) posts key \(found), which types \(typed)")
                        }
                    } else if table.layers[plain]?[found] != key {
                        // A key found outside the plain layer has no ⌘ or ⌃ character that is a different letter or digit.
                        for layer in [command, KeyboardLayoutTable.Layer(command: false, shift: false, control: true)] {
                            guard let typed = latin(table.layers[layer]?[found]) else { continue }
                            if typed != key, layer.control, disagreeing.contains(layout(source)) {
                                knownDisagreements += 1
                                continue
                            }
                            if typed != key { differentLetter += 1 }
                            #expect(typed == key, "\(layout(source)): \(modifiers)+\(key) posts key \(found), whose \(layer) layer types \(typed)")
                        }
                        // And when the plain layer has no key for it and the ⌘ layer does, that is the key posted.
                        if table.layers[plain]?.values.contains(key) != true,
                           let commandKey = table.layers[command]?.filter({ $0.value == key }).keys.min()
                        {
                            #expect(found == commandKey, "\(layout(source)): \(modifiers)+\(key) posts \(found), not the ⌘ layer's key \(commandKey)")
                        }
                    }
                }
            }
        }
        print("ALL-LAYOUTS layouts=\(layouts) lookups=\(resolved) hitReturnTabSpace=\(fixedHits) hitDifferentLetterOrDigit=\(differentLetter) knownLayerDisagreements=\(knownDisagreements)")
        #expect(layouts > 0)
    }

    private func layout(_ source: TISInputSource) -> String {
        TISGetInputSourceProperty(source, kTISPropertyInputSourceID).map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String } ?? "?"
    }

    @Test("A shortcut is never found in another layer's key when its own layer has the character elsewhere")
    func unshiftedFirst() throws {
        let table = KeyboardLayoutTable(layers: [
            .init(command: false, shift: false): [5: "4"],
            .init(command: false, shift: true): [3: "4"],
        ])
        #expect(try code("ctrl+shift+4", on: table) == 5, "the unshifted layer is searched first")
        let onlyShifted = KeyboardLayoutTable(layers: [.init(command: false, shift: true): [3: "4"]])
        #expect(try code("ctrl+4", on: onlyShifted) == 3)
        #expect(try code("cmd+4", on: onlyShifted) == nil, "a character only in the other ⌘ state isn't borrowed")
    }

    @Test("The layout in use gives a key for a shifted digit and for the letters")
    @MainActor
    func currentLayoutShiftedDigit() throws {
        let table = try #require(KeyboardLayoutTable.current())
        #expect(KeyboardShortcut.parse("cmd+shift+4")?.keyCode(on: table) != nil)
        #expect(KeyboardShortcut.parse("ctrl+shift+4")?.keyCode(on: table) != nil)
        #expect(KeyboardShortcut.parse("cmd+a")?.keyCode(on: table) != nil)
    }

    @Test("A dead key is never the key for its character, a key of several characters isn't one, and ⌃ names its letter")
    func building() throws {
        let table = try #require(KeyboardLayoutTable.build { code, layer in
            switch code {
            case 10: nil // a dead key: UCKeyTranslate left a dead state
            case 11: "e"
            case 12: "ab"
            case 13: "a"
            case 14: layer.control ? "\u{5}" : "x"
            default: nil
            }
        })
        #expect(table.keyCode(forCharacter: "e", modifiers: [.command]) == 11)
        #expect(table.keyCode(forCharacter: "ab", modifiers: [.command]) == nil)
        #expect(table.keyCode(forCharacter: "a", modifiers: [.command]) == 13)
        // ^E is the control character U+0005: the ⌃ layer's key for it is the one that types E there.
        #expect(table.keyCode(forCharacter: "e", modifiers: [.control]) == 11, "the plain layer is searched first")
        #expect(table.layers[.init(command: false, shift: false, control: true)]?[14] == "e")
        #expect(KeyboardLayoutTable.build { _, _ in nil } == nil)
    }

    @Test("The modifier state is the Carbon one, shifted down a byte")
    func carbonState() {
        #expect(KeyboardLayoutTable.Layer(command: false, shift: false).carbonState == 0)
        #expect(KeyboardLayoutTable.Layer(command: true, shift: false).carbonState == UInt32(cmdKey >> 8))
        #expect(KeyboardLayoutTable.Layer(command: true, shift: true).carbonState == UInt32((cmdKey | shiftKey) >> 8))
        #expect(KeyboardLayoutTable.Layer(command: false, shift: false, control: true).carbonState == UInt32(controlKey >> 8))
    }

    @Test("Keys that aren't characters have the same code on every layout")
    func fixedKeys() throws {
        let screenshot = try #require(KeyboardShortcut.parse("cmd+shift+4"))
        #expect(screenshot.flags == [.maskCommand, .maskShift])
        #expect(screenshot.displayText == "⌘⇧4")
        for (text, code) in [("cmd+space", 49), ("f5", 96), ("opt+left", 123), ("ctrl+f12", 111)] {
            let shortcut = try #require(KeyboardShortcut.parse(text))
            #expect(shortcut.keyCode(on: RealKeyboardLayouts.french) == CGKeyCode(code))
            #expect(shortcut.keyCode(on: KeyboardLayoutTable(uniform: [:])) == CGKeyCode(code))
        }
        #expect(KeyboardShortcut.keyNames.allSatisfy(KeyboardShortcut.isKnownKey))
    }

    @Test("The layout table is read from the system, and types the letters")
    @MainActor
    func systemLayout() throws {
        let table = try #require(KeyboardLayoutTable.current())
        for letter in ["a", "s", "d", "q"] { #expect(table.keyCode(forCharacter: letter, modifiers: [.command]) != nil) }
    }
}

@Suite("Desktop icons keep and restore Finder's setting")
struct DesktopIconsPlanTests {
    typealias Plan = DesktopIconsPlan

    @Test("Hiding writes false and keeps what was there; showing puts exactly that back")
    func hideThenShow() {
        // The key was missing.
        let hide = Plan.plan(current: nil, backup: nil, change: .on)
        #expect(hide == .init(write: .set(.bool(false)), backup: .absent))
        #expect(Plan.plan(current: .bool(false), backup: hide.backup, change: .off) == .init(write: .remove, backup: nil))
        // The key was true.
        let hideTrue = Plan.plan(current: .bool(true), backup: nil, change: .toggle)
        #expect(hideTrue == .init(write: .set(.bool(false)), backup: .raw(.bool(true))))
        #expect(Plan.plan(current: .bool(false), backup: hideTrue.backup, change: .toggle) == .init(write: .set(.bool(true)), backup: nil))
    }

    @Test("A value of another type is read as Finder reads it, and restored as the type it was", arguments: [
        (DesktopIconsPlan.Raw.string("false"), true), (.string("NO"), true), (.string("0"), true), (.string("true"), false),
        (.number(0), true), (.number(1), false), (.bool(false), true), (.bool(true), false),
    ])
    func rawTypes(raw: DesktopIconsPlan.Raw, hidden: Bool) {
        #expect(Plan.isHidden(current: raw) == hidden)
    }

    @Test("A string \"true\" is backed up and restored as a string, not turned into a boolean or deleted")
    func stringBackup() {
        let hide = Plan.plan(current: .string("true"), backup: nil, change: .on)
        #expect(hide == .init(write: .set(.bool(false)), backup: .raw(.string("true"))))
        #expect(Plan.plan(current: .bool(false), backup: hide.backup, change: .off) == .init(write: .set(.string("true")), backup: nil))
        let number = Plan.plan(current: .number(1), backup: nil, change: .on)
        #expect(Plan.plan(current: .bool(false), backup: number.backup, change: .off).write == .set(.number(1)))
    }

    @Test("Hiding twice keeps the first backup, and a setting already as asked is left alone")
    func idempotent() {
        #expect(Plan.plan(current: .bool(false), backup: .raw(.bool(true)), change: .on) == .init(write: nil, backup: .raw(.bool(true))))
        #expect(Plan.plan(current: nil, backup: nil, change: .off) == .init(write: nil, backup: nil))
        #expect(!Plan.plan(current: nil, backup: nil, change: .off).restartsFinder)
    }

    @Test("Icons the person had hidden themselves are shown by removing the key")
    func hiddenByPerson() {
        #expect(Plan.plan(current: .bool(false), backup: nil, change: .off) == .init(write: .remove, backup: nil))
        #expect(Plan.plan(current: .string("false"), backup: nil, change: .off) == .init(write: .remove, backup: nil))
    }

    @Test("The backup survives being saved and read back")
    func backupCoding() throws {
        for backup in [DesktopIconsPlan.Backup.absent, .raw(.bool(true)), .raw(.number(2)), .raw(.string("true"))] {
            let data = try JSONEncoder().encode(backup)
            #expect(try JSONDecoder().decode(DesktopIconsPlan.Backup.self, from: data) == backup)
        }
    }
}

private final class ScriptFiles: ActionFileSystem, @unchecked Sendable {
    var files: [String: ScriptFile] = [:]
    func kind(at _: URL) -> ActionFileKind? { nil }
    func script(at url: URL) -> ScriptFile? { files[url.path] }
}

@Suite("What an action may do is decided by its kind and target")
struct ActionKindPolicyTests {
    private let good = ScriptFile(isRegular: true, isExecutable: true, isWritableByOthers: false, isOwnedByUserOrRoot: true, isInSafeFolder: true)

    @Test("A script must be an executable regular file that only its owner can write")
    func scripts() {
        let files = ScriptFiles()
        files.files = [
            "/Users/x/ok.sh": good,
            "/Users/x/plain.txt": .init(isRegular: true, isExecutable: false, isWritableByOthers: false, isOwnedByUserOrRoot: true, isInSafeFolder: true),
            "/Users/x/open.sh": .init(isRegular: true, isExecutable: true, isWritableByOthers: true, isOwnedByUserOrRoot: true, isInSafeFolder: true),
            "/Users/x/dir": .init(isRegular: false, isExecutable: true, isWritableByOthers: false, isOwnedByUserOrRoot: true, isInSafeFolder: true),
            "/Users/x/other-owner.sh": .init(isRegular: true, isExecutable: true, isWritableByOthers: false, isOwnedByUserOrRoot: false, isInSafeFolder: true),
            "/Users/x/shared/swappable.sh": .init(isRegular: true, isExecutable: true, isWritableByOthers: false, isOwnedByUserOrRoot: true, isInSafeFolder: false),
            "/Users/x/a.scpt": good,
            "/Users/x/a.applescript": good,
        ]
        func allowed(_ path: String) -> Bool { ActionPolicy.isAllowed(.init(kind: WidgetAction.runScript, target: path), fileSystem: files) }
        #expect(allowed("/Users/x/ok.sh"))
        #expect(!allowed("/Users/x/plain.txt"))
        #expect(!allowed("/Users/x/open.sh"))
        #expect(!allowed("/Users/x/dir"))
        #expect(!allowed("/Users/x/a.scpt"))
        #expect(!allowed("/Users/x/a.applescript"))
        #expect(!allowed("/Users/x/other-owner.sh"))
        #expect(!allowed("/Users/x/shared/swappable.sh"))
        #expect(!allowed("/Users/x/ok.sh\0.txt"))
        #expect(!allowed("/Users/x/missing.sh"))
        #expect(!allowed("relative.sh"))
        #expect(!allowed(""))
    }

    @Test("The utilities take only the targets they know")
    func utilities() {
        func allowed(_ kind: String, _ target: String) -> Bool { ActionPolicy.isAllowed(.init(kind: kind, target: target)) }
        for target in ["dark", "light", "toggle", ""] { #expect(allowed(WidgetAction.appearance, target)) }
        #expect(!allowed(WidgetAction.appearance, "purple"))
        for target in ["mute", "unmute", "toggle", ""] { #expect(allowed(WidgetAction.mute, target)) }
        #expect(!allowed(WidgetAction.mute, "loud"))
        for target in ["hide", "show", "toggle", ""] { #expect(allowed(WidgetAction.desktopIcons, target)) }
        #expect(!allowed(WidgetAction.desktopIcons, "delete"))
        for kind in [WidgetAction.openTrash, WidgetAction.emptyTrash, WidgetAction.lockScreen, WidgetAction.beep] {
            #expect(allowed(kind, ""))
        }
        #expect(allowed(WidgetAction.performShortcut, "cmd+shift+4"))
        #expect(!allowed(WidgetAction.performShortcut, "a"))
        #expect(!allowed("runShellCommand", "rm -rf /"))
    }

    @Test("Every kind the editor lists is one the policy knows, and has a title")
    func editorKinds() {
        for kind in WidgetAction.runnableKinds {
            #expect(WidgetAction.title(forKind: kind) != kind)
        }
        #expect(WidgetAction.warning(forKind: WidgetAction.performShortcut)?.contains("keyboard events") == true)
        #expect(WidgetAction.warning(forKind: WidgetAction.beep) == nil)
    }
}

@MainActor
final class FakeEnvironment: ActionEnvironment {
    var calls: [String] = []
    var confirmAnswer = true
    var appleEvent = AppleEventResult.done
    var canPost = true
    var frontmost = false
    var postResult = ShortcutPost.posted
    var createDesktop: DesktopIconsPlan.Raw?
    var finderRestarts = true
    var desktopIconsBackup: DesktopIconsPlan.Backup?
    var muteWorks = true
    var scripts: [String] = []
    var programWorks = true

    func open(_ url: URL) -> Bool { calls.append("open \(url.absoluteString)"); return true }
    func beep() { calls.append("beep") }
    func openTrash() -> Bool { calls.append("openTrash"); return true }
    func startScreenSaver() -> Bool { calls.append("screensaver"); return true }
    var canLock = true
    func lockImmediately() -> Bool { calls.append("lock"); return canLock }
    func setMuted(_ change: UtilityChange) -> Bool { calls.append("mute \(change)"); return muteWorks }
    var authorization = AppleEventResult.done
    var timeouts: [TimeInterval] = []
    func authorizeControl(of bundleID: String) async -> AppleEventResult { calls.append("authorize \(bundleID)"); return authorization }
    func runAppleScript(_ source: String, timeout: TimeInterval) async -> AppleEventResult {
        timeouts.append(timeout)
        scripts.append(source)
        calls.append("applescript")
        return appleEvent
    }

    var consent = ControlConsent.granted
    func controlConsent(of bundleID: String) async -> ControlConsent { calls.append("consent \(bundleID)"); return consent }

    func canPostEvents() -> Bool { canPost }
    func isFrontmost() -> Bool { frontmost }
    func post(_ shortcut: KeyboardShortcut) -> ShortcutPost { calls.append("post \(shortcut.text)"); return postResult }
    func readCreateDesktop() -> DesktopIconsPlan.Raw? { createDesktop }
    func writeCreateDesktop(_ write: DesktopIconsPlan.Write) {
        calls.append("write \(write)")
        switch write {
        case let .set(value): createDesktop = value
        case .remove: createDesktop = nil
        }
    }

    /// With the gate on, the restart waits until `releaseFinder()`, so a test can overlap two changes.
    var finderGate = false
    private(set) var finderWaiting = false
    private var finderRelease: CheckedContinuation<Void, Never>?

    func releaseFinder() {
        finderRelease?.resume()
        finderRelease = nil
    }

    func restartFinder() async -> Bool {
        calls.append("restartFinder")
        if finderGate {
            await withCheckedContinuation { continuation in
                finderRelease = continuation
                finderWaiting = true
            }
        }
        return finderRestarts
    }
    func confirm(title _: String, message _: String, confirmTitle _: String) -> Bool { calls.append("confirm"); return confirmAnswer }
    func runProgram(_ path: String, timeout _: TimeInterval) async -> Bool { calls.append("run \(path)"); return programWorks }
}

@MainActor
@Suite("Actions are run through the environment, and send nothing when they are refused")
struct ActionRunnerTests {
    private func run(_ kind: String, _ target: String = "", env: FakeEnvironment, files: (any ActionFileSystem)? = nil) async -> ActionOutcome {
        await ActionRunner.run(.init(kind: kind, target: target), in: env, fileSystem: files ?? DiskFileSystem())
    }

    @Test("An immediate lock requires confirmation every time and never falls back to a screen saver")
    func lock() async {
        let env = FakeEnvironment()
        env.confirmAnswer = false
        #expect(await run(WidgetAction.lockImmediately, env: env) == .cancelled)
        #expect(env.calls == ["confirm"])
        env.confirmAnswer = true
        #expect(await run(WidgetAction.lockImmediately, env: env) == .ran)
        env.canLock = false
        guard case .failed = await run(WidgetAction.lockImmediately, env: env) else {
            Issue.record("A missing immediate lock command must fail")
            return
        }
        #expect(env.calls == ["confirm", "confirm", "lock", "confirm", "lock"])
        #expect(!ActionPolicy.isAllowed(.init(kind: WidgetAction.lockImmediately, target: "no-confirm")))
        #expect(await run("lockScreen", env: env) == .ran)
        #expect(env.calls.last == "screensaver", "The saved action keeps its old behavior")
    }

    @Test("Empty Trash asks first, and sends nothing when the answer is no")
    func emptyTrashConfirms() async {
        let refused = FakeEnvironment()
        refused.confirmAnswer = false
        let outcome = await run(WidgetAction.emptyTrash, env: refused)
        #expect(outcome == .cancelled, "a quiet no: nothing is said and nothing was deleted")
        #expect(refused.calls == ["confirm"])  // not even macOS is asked
        let agreed = FakeEnvironment()
        #expect(await run(WidgetAction.emptyTrash, env: agreed) == .ran)
        #expect(agreed.calls == ["confirm", "authorize com.apple.finder", "applescript"])
        #expect(agreed.timeouts == [ActionRunner.emptyTrashTimeout])
        #expect(agreed.scripts == ["tell application \"Finder\" to empty trash"])
    }

    @Test("When macOS won't let the module control the app, the action says so and sends nothing more")
    func notAuthorized() async {
        let env = FakeEnvironment()
        env.appleEvent = .notAuthorized
        guard case let .refused(message) = await run(WidgetAction.appearance, "dark", env: env) else {
            Issue.record("a refusal should be reported")
            return
        }
        #expect(message.contains("Automation"))
        #expect(env.calls == ["authorize com.apple.systemevents", "applescript"])
    }

    @Test("When the question to macOS is answered no, the request itself is never sent")
    func authorizationRefused() async {
        let env = FakeEnvironment()
        env.authorization = .notAuthorized
        guard case .refused = await run(WidgetAction.appearance, "dark", env: env) else {
            Issue.record("a refusal should be reported")
            return
        }
        #expect(env.calls == ["authorize com.apple.systemevents"])
    }

    @Test("A Trash that is still being emptied isn't reported as an app that didn't answer")
    func emptyTrashTimeout() async {
        let env = FakeEnvironment()
        env.appleEvent = .timedOut
        guard case let .failed(message) = await run(WidgetAction.emptyTrash, env: env) else {
            Issue.record("a timeout should be reported")
            return
        }
        #expect(message.contains("still emptying"))
    }

    @Test("Light or Dark sends one bounded request to System Events")
    func appearance() async {
        let env = FakeEnvironment()
        #expect(await run(WidgetAction.appearance, "dark", env: env) == .ran)
        #expect(await run(WidgetAction.appearance, "toggle", env: env) == .ran)
        #expect(env.scripts == [
            "tell application \"System Events\" to tell appearance preferences to set dark mode to true",
            "tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode",
        ])
        #expect(AppleScripts.bounded("x", timeout: 5) == "with timeout of 5 seconds\nx\nend timeout")
    }

    @Test("A shortcut posts nothing without Accessibility, and says what to turn on")
    func shortcutNeedsAccessibility() async {
        let env = FakeEnvironment()
        env.canPost = false
        guard case let .refused(message) = await run(WidgetAction.performShortcut, "cmd+shift+4", env: env) else {
            Issue.record("a refusal should be reported")
            return
        }
        #expect(message.contains("Accessibility"))
        #expect(env.calls.isEmpty)
        env.canPost = true
        #expect(await run(WidgetAction.performShortcut, "cmd+shift+4", env: env) == .ran)
        #expect(env.calls == ["post cmd+shift+4"])
    }

    @Test("A shortcut is never posted while the module is the front app, or for a key the layout doesn't have")
    func shortcutGuards() async {
        let env = FakeEnvironment()
        env.frontmost = true
        guard case let .refused(message) = await run(WidgetAction.performShortcut, "cmd+a", env: env) else {
            Issue.record("a refusal should be reported")
            return
        }
        #expect(message.contains("in front"))
        #expect(env.calls.isEmpty)
        env.frontmost = false
        env.postResult = .noSuchKey("m")
        guard case let .refused(missing) = await run(WidgetAction.performShortcut, "cmd+m", env: env) else {
            Issue.record("a key the layout lacks should be refused")
            return
        }
        #expect(missing.contains("no key"))
        env.postResult = .needsShift("9")
        guard case let .refused(shift) = await run(WidgetAction.performShortcut, "ctrl+9", env: env) else {
            Issue.record("a digit that needs ⇧ should be refused")
            return
        }
        #expect(shift.contains("⌃9"), "names the shortcut as written")
        #expect(shift.contains("⌃⇧9"), "and offers it with ⇧")
        #expect(shift.contains("Nothing was posted"))
    }

    @Test("Hiding the desktop icons keeps Finder's value, and showing them puts it back and restarts Finder each time")
    func desktopIcons() async {
        let env = FakeEnvironment()
        env.createDesktop = .bool(true)
        #expect(await run(WidgetAction.desktopIcons, "hide", env: env) == .ran)
        #expect(env.createDesktop == .bool(false))
        #expect(env.desktopIconsBackup == .raw(.bool(true)))
        #expect(await run(WidgetAction.desktopIcons, "hide", env: env) == .ran)
        #expect(env.desktopIconsBackup == .raw(.bool(true)))
        #expect(await run(WidgetAction.desktopIcons, "show", env: env) == .ran)
        #expect(env.createDesktop == .bool(true))
        #expect(env.desktopIconsBackup == nil)
        #expect(env.calls == ["write set(WidgetsCore.DesktopIconsPlan.Raw.bool(false))", "restartFinder",
                              "write set(WidgetsCore.DesktopIconsPlan.Raw.bool(true))", "restartFinder"])
    }

    @Test("A key Finder never had is removed again, not left set")
    func desktopIconsAbsent() async {
        let env = FakeEnvironment()
        _ = await run(WidgetAction.desktopIcons, "toggle", env: env)
        _ = await run(WidgetAction.desktopIcons, "toggle", env: env)
        #expect(env.createDesktop == nil)
        #expect(env.calls.contains("write remove"))
    }

    @Test("A string value Finder had comes back as that string")
    func desktopIconsString() async {
        let env = FakeEnvironment()
        env.createDesktop = .string("true")
        _ = await run(WidgetAction.desktopIcons, "hide", env: env)
        _ = await run(WidgetAction.desktopIcons, "show", env: env)
        #expect(env.createDesktop == .string("true"))
    }

    @Test("If Finder doesn't come back the action says so, and the setting and its backup are already saved")
    func finderDoesNotReturn() async {
        let env = FakeEnvironment()
        env.createDesktop = .bool(true)
        env.finderRestarts = false
        guard case let .failed(message) = await run(WidgetAction.desktopIcons, "hide", env: env) else {
            Issue.record("a Finder that doesn't return should be reported")
            return
        }
        #expect(message.contains("Finder"))
        #expect(env.desktopIconsBackup == .raw(.bool(true)))
    }

    @Test("The harmless actions run, and mute reports an output that can't be muted")
    func harmless() async {
        let env = FakeEnvironment()
        #expect(await run(WidgetAction.beep, env: env) == .ran)
        #expect(await run(WidgetAction.openTrash, env: env) == .ran)
        #expect(await run(WidgetAction.lockScreen, env: env) == .ran)
        #expect(await run(WidgetAction.mute, "toggle", env: env) == .ran)
        env.muteWorks = false
        guard case .failed = await run(WidgetAction.mute, "mute", env: env) else {
            Issue.record("an output that can't be muted should fail")
            return
        }
        #expect(env.calls == ["beep", "openTrash", "screensaver", "mute toggle", "mute on"])
    }

    @Test("Run a script starts the program it names, and says so when it fails or takes too long")
    func runScriptOutcomes() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "RunScriptTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appending(path: "run.sh")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)

        let works = FakeEnvironment()
        #expect(await run(WidgetAction.runScript, script.path, env: works) == .ran)
        #expect(works.calls.count == 1 && works.calls[0].hasSuffix("/run.sh"))

        let fails = FakeEnvironment()
        fails.programWorks = false
        guard case let .failed(message) = await run(WidgetAction.runScript, script.path, env: fails) else {
            Issue.record("a script that fails should be reported as failed")
            return
        }
        #expect(message.contains("failed"))
        #expect(fails.calls.count == 1 && fails.calls[0].hasPrefix("run "))
    }

    @Test("Anything the policy refuses never reaches the Mac")
    func refusals() async {
        let env = FakeEnvironment()
        guard case .refused = await run("runShellCommand", "rm -rf /", env: env) else {
            Issue.record("an unknown kind should be refused")
            return
        }
        guard case .refused = await run(WidgetAction.performShortcut, "a", env: env) else {
            Issue.record("a bare key should be refused")
            return
        }
        guard case .refused = await run(WidgetAction.runScript, "/no/such/script", env: env) else {
            Issue.record("a missing script should be refused")
            return
        }
        #expect(env.calls.isEmpty)
    }
}

@Suite("A script file is judged by its mode, its owner and its folder, on a real disk too")
struct ScriptFileTests {
    private let user = getuid()

    @Test("The answers come off the modes and the owner")
    func fromModes() {
        func file(_ mode: mode_t, owner: uid_t? = nil, parent: mode_t = 0o755, parentOwner: uid_t? = nil, executable: Bool = true) -> ScriptFile {
            ScriptFile.from(mode: mode, owner: owner ?? user, parentMode: parent, parentOwner: parentOwner ?? user, isExecutable: executable, user: user)
        }
        #expect(file(S_IFREG | 0o755).isAcceptable)
        #expect(file(S_IFREG | 0o700).isAcceptable)
        #expect(!file(S_IFREG | 0o775).isAcceptable)
        #expect(!file(S_IFREG | 0o757).isAcceptable)
        #expect(!file(S_IFREG | 0o755, executable: false).isAcceptable)
        #expect(!file(S_IFDIR | 0o755).isAcceptable)
        #expect(file(S_IFREG | 0o755, owner: 0).isAcceptable)
        #expect(!file(S_IFREG | 0o755, owner: user + 1).isAcceptable)
        // A folder others can write to lets them swap the file, unless it is sticky like /tmp.
        #expect(!file(S_IFREG | 0o755, parent: 0o777).isAcceptable)
        #expect(!file(S_IFREG | 0o755, parent: 0o775).isAcceptable)
        #expect(file(S_IFREG | 0o755, parent: 0o1777).isAcceptable)
        // The folder is owned by the user or root: anyone else's can be changed by its owner.
        #expect(file(S_IFREG | 0o755, parentOwner: 0).isAcceptable)
        #expect(!file(S_IFREG | 0o755, parentOwner: user + 1).isAcceptable)
        #expect(!file(S_IFREG | 0o755, parent: 0o1777, parentOwner: user + 1).isAcceptable)
    }

    @Test("On the real disk a link or alias is judged as its target, a writable folder refuses, and NUL does")
    func realDisk() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ScriptFiles-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appending(path: "ok.sh")
        try Data("#!/bin/sh\necho 1\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        func allowed(_ path: String) -> Bool { ActionPolicy.isAllowed(.init(kind: WidgetAction.runScript, target: path)) }
        #expect(allowed(script.path))
        // A link to it is the same script; a link to an unsafe one is that one.
        let link = folder.appending(path: "link.sh")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: script)
        #expect(allowed(link.path))
        let loose = folder.appending(path: "loose.sh")
        try Data("#!/bin/sh\n".utf8).write(to: loose)
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: loose.path)
        let toLoose = folder.appending(path: "to-loose.sh")
        try FileManager.default.createSymbolicLink(at: toLoose, withDestinationURL: loose)
        #expect(!allowed(loose.path))
        #expect(!allowed(toLoose.path))
        // A Finder alias to the loose one is refused too.
        let alias = folder.appending(path: "alias.sh")
        try URL.writeBookmarkData(try loose.bookmarkData(options: .suitableForBookmarkFile), to: alias)
        #expect(!allowed(alias.path))
        // A folder others can write to, without the sticky bit, refuses everything in it.
        let open = FileManager.default.temporaryDirectory.appending(path: "ScriptFilesOpen-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: open, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: open.path)
        defer { try? FileManager.default.removeItem(at: open) }
        let swappable = open.appending(path: "swappable.sh")
        try Data("#!/bin/sh\n".utf8).write(to: swappable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: swappable.path)
        #expect(!allowed(swappable.path))
        #expect(!allowed(script.path + "\0.txt"))
        // ".." is applied after links are followed: a link to the folder, then back out of it, lands in the real parent.
        let up = folder.appending(path: "up")
        try FileManager.default.createSymbolicLink(at: up, withDestinationURL: folder)
        #expect(allowed(up.path + "/ok.sh"))
    }
}

@MainActor
private final class FakeFinder: FinderProcessControlling {
    var running: Set<pid_t>
    /// Which processes quit when asked, and which only when forced.
    var quitsWhenAsked: Set<pid_t>
    var quitsWhenForced: Set<pid_t>
    var launchStartsNewOne = true
    var restartedByItself = false
    var events: [String] = []
    private var nextPID: pid_t = 900

    init(running: Set<pid_t>, quitsWhenAsked: Set<pid_t>? = nil, quitsWhenForced: Set<pid_t>? = nil) {
        self.running = running
        self.quitsWhenAsked = quitsWhenAsked ?? running
        self.quitsWhenForced = quitsWhenForced ?? running
    }

    func runningProcessIDs() -> Set<pid_t> { running }

    func terminate(_ pid: pid_t) {
        events.append("terminate \(pid)")
        if quitsWhenAsked.contains(pid) { running.remove(pid) }
    }

    func forceTerminate(_ pid: pid_t) {
        events.append("force \(pid)")
        if quitsWhenForced.contains(pid) { running.remove(pid) }
        if restartedByItself { running.insert(nextPID); nextPID += 1 }
    }

    func launch() async {
        events.append("launch")
        if launchStartsNewOne { running.insert(nextPID); nextPID += 1 }
    }
}

@MainActor
@Suite("Restarting Finder waits for the processes that were running, and never says it worked when it didn't")
struct FinderRestartTests {
    private let instantly: (Duration) async -> Void = { _ in }

    @Test("The old Finder quits, then a new one is started")
    func quitsThenLaunches() async {
        let finder = FakeFinder(running: [100])
        #expect(await FinderRestart.run(finder, pause: instantly))
        #expect(finder.events == ["terminate 100", "launch"])
        #expect(!finder.running.contains(100) && finder.running.count == 1)
    }

    @Test("An original that won't quit when asked is forced, and the restart goes on")
    func forcesAStubbornOne() async {
        let finder = FakeFinder(running: [100], quitsWhenAsked: [])
        #expect(await FinderRestart.run(finder, pause: instantly))
        #expect(finder.events == ["terminate 100", "force 100", "launch"])
    }

    @Test("An original that won't quit even when forced is a failure, with no new one started")
    func neverSaysItWorked() async {
        let finder = FakeFinder(running: [100], quitsWhenAsked: [], quitsWhenForced: [])
        #expect(await FinderRestart.run(finder, pause: instantly) == false)
        #expect(finder.events == ["terminate 100", "force 100"])
        #expect(finder.running == [100])
    }

    @Test("A Finder the launch agent already started again is enough, and none is opened on top of it")
    func launchAgentRestartedIt() async {
        let finder = FakeFinder(running: [100], quitsWhenAsked: [], quitsWhenForced: [100])
        finder.restartedByItself = true
        #expect(await FinderRestart.run(finder, pause: instantly))
        #expect(!finder.events.contains("launch"))
    }

    @Test("When nothing starts a new Finder, the restart fails")
    func nothingStarts() async {
        let finder = FakeFinder(running: [100])
        finder.launchStartsNewOne = false
        #expect(await FinderRestart.run(finder, pause: instantly) == false)
    }

    @Test("A Finder that wasn't running is just started")
    func notRunning() async {
        let finder = FakeFinder(running: [])
        #expect(await FinderRestart.run(finder, pause: instantly))
        #expect(finder.events == ["launch"])
    }
}

@MainActor
@Suite("Desktop icons keep the type of Finder's setting and are never changed twice at once")
struct DesktopIconsStabilityTests {
    @Test("A whole number is kept and put back as a whole number, and 0 reads as hidden")
    func integer() {
        let hide = DesktopIconsPlan.plan(current: .integer(1), backup: nil, change: .on)
        #expect(hide == .init(write: .set(.bool(false)), backup: .raw(.integer(1))))
        let show = DesktopIconsPlan.plan(current: .bool(false), backup: .raw(.integer(1)), change: .off)
        #expect(show == .init(write: .set(.integer(1)), backup: nil))
        #expect(DesktopIconsPlan.isHidden(current: .integer(0)))
        #expect(!DesktopIconsPlan.isHidden(current: .integer(2)))
        // The backup survives being saved and read.
        let saved = try? JSONEncoder().encode(DesktopIconsPlan.Backup.raw(.integer(1)))
        #expect(saved.flatMap { try? JSONDecoder().decode(DesktopIconsPlan.Backup.self, from: $0) } == .raw(.integer(1)))
    }

    @Test("A second change while one is going is refused and touches nothing")
    func serialized() async {
        let env = FakeEnvironment()
        env.finderGate = true
        async let first = ActionRunner.run(WidgetAction(kind: WidgetAction.desktopIcons, target: "hide"), in: env)
        for _ in 0 ..< 100 where !env.finderWaiting { try? await Task.sleep(for: .milliseconds(10)) }
        let second = await ActionRunner.run(WidgetAction(kind: WidgetAction.desktopIcons, target: "show"), in: env)
        guard case .refused = second else {
            Issue.record("the second change should be refused")
            env.releaseFinder()
            _ = await first
            return
        }
        #expect(env.calls.filter { $0.hasPrefix("write") }.count == 1)
        env.releaseFinder()
        #expect(await first == .ran)
    }
}
