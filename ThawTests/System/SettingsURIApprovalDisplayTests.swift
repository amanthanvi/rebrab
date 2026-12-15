//
//  SettingsURIApprovalDisplayTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Testing
@testable import Thaw

/// What the dialog shows, and that nothing the sender wrote can reach its title or its text.
@MainActor
@Suite("Settings URI approval dialog text")
struct SettingsURIApprovalDisplayTests {
    typealias Display = SettingsURIApprovalAlert.Display

    private func labels(_ alert: NSAlert) -> [(label: String, value: NSTextField)] {
        guard let grid = alert.accessoryView as? NSGridView else { return [] }
        return (0 ..< grid.numberOfRows).compactMap { row in
            guard let key = grid.cell(atColumnIndex: 0, rowIndex: row).contentView as? NSTextField,
                  let value = grid.cell(atColumnIndex: 1, rowIndex: row).contentView as? NSTextField
            else { return nil }
            return (key.stringValue, value)
        }
    }

    private let marker = "ZQXMARKER"

    @Test("The title is fixed and has none of the sender's text; neither has the text")
    func noSenderTextInTitleOrText() {
        let hostile = Display(
            name: "\(marker)NAME” Allow “Rebrab", identifier: "com.\(marker).id Signed by: TEAMFAKE", path: "/tmp/\(marker)/x",
            teamIdentifier: nil, changedProgram: true
        )
        let alert = SettingsURIApprovalAlert.make(hostile)
        #expect(!alert.messageText.contains(marker))
        #expect(!alert.informativeText.contains(marker))
        #expect(!alert.informativeText.contains("TEAMFAKE"))
        #expect(!alert.messageText.contains("\n"))
        let plain = SettingsURIApprovalAlert.make(Display(name: "Other", identifier: "com.example.other", teamIdentifier: "TEAM123456"))
        #expect(alert.messageText == plain.messageText, "the same title whoever asks")
    }

    @Test("The sender's text is in single-line labels that cut long text in the middle")
    func labelsAreSingleLine() {
        let display = Display(name: String(repeating: "Name ", count: 60), identifier: "com.example." + String(repeating: "a", count: 300), path: "/Applications/" + String(repeating: "Folder/", count: 60) + "Tool", teamIdentifier: nil)
        let rows = labels(SettingsURIApprovalAlert.make(display))
        #expect(rows.map(\.label) == ["Program", "Identifier", "Path"])
        for row in rows {
            #expect(row.value.maximumNumberOfLines == 1, "\(row.label)")
            #expect(row.value.usesSingleLineMode, "\(row.label)")
            #expect(row.value.lineBreakMode == .byTruncatingMiddle, "\(row.label)")
            #expect(!row.value.stringValue.contains("\n"))
            #expect(row.value.toolTip != nil && !(row.value.toolTip ?? "").contains("\n"), "\(row.label) has the whole cleaned value in its tooltip")
        }
    }

    @Test("A long identifier containing 'Signed by:' can't start a line that looks trusted")
    func identifierCannotImitateALine() {
        let display = Display(name: "x", identifier: "com.example." + String(repeating: "a", count: 60) + " Signed by: TEAMFAKE", teamIdentifier: nil)
        let rows = labels(SettingsURIApprovalAlert.make(display))
        let identifier = rows.first { $0.label == "Identifier" }?.value.stringValue ?? ""
        #expect(!identifier.contains("Signed by"))
        #expect(!identifier.contains(" "))
        #expect(!identifier.contains(":"))
    }

    @Test("Quotes and invisibles in the name are gone from the label", arguments: ["Bad「app」", "Bad\"\u{FE0F}app", "Bad”\u{0301}app", "Bad\u{202E}app\u{2028}x"])
    func nameLabelIsClean(raw: String) {
        let rows = labels(SettingsURIApprovalAlert.make(Display(name: raw, identifier: "com.example.x", teamIdentifier: "TEAM123456")))
        let name = rows.first { $0.label == "Program" }?.value.stringValue ?? ""
        #expect(!name.unicodeScalars.contains { $0.properties.isQuotationMark || $0.properties.isDefaultIgnorableCodePoint })
        #expect(!name.contains("\u{2028}"))
    }

    @Test("A path over 400 characters keeps its end in the label, and the whole path is in the tooltip")
    func longPathLabel() {
        let path = "/Users/someone/" + String(repeating: "x", count: 395) + "/Evil.app"
        let rows = labels(SettingsURIApprovalAlert.make(Display(name: "x", identifier: "com.example.x", path: path, teamIdentifier: nil)))
        let value = rows.first { $0.label == "Path" }?.value
        #expect(value?.stringValue.hasSuffix("Evil.app") == true)
        #expect(value?.toolTip?.hasSuffix("Evil.app") == true)
        #expect((value?.toolTip?.count ?? 0) > (value?.stringValue.count ?? 0))
    }

    @Test("A sender without a team shows its path; one with a team shows who signed it and no path")
    func pathOnlyForUnsigned() {
        let unsigned = SettingsURIApprovalAlert.make(Display(name: "x", identifier: "com.example.x", path: "/Users/someone/bin/x", teamIdentifier: nil))
        #expect(labels(unsigned).map(\.label).contains("Path"))
        #expect(unsigned.informativeText.contains("not signed by a developer"))
        let signed = SettingsURIApprovalAlert.make(Display(name: "x", identifier: "com.example.x", path: "/tmp/x", teamIdentifier: "TEAM123456"))
        #expect(signed.informativeText.contains("Signed by: TEAM123456"))
        #expect(!labels(signed).map(\.label).contains("Path"))
    }

    @Test("A team-signed program whose pin changed shows its path too")
    func changedSignedProgramShowsPath() {
        let changed = SettingsURIApprovalAlert.make(Display(name: "x", identifier: "com.example.x", path: "/tmp/x", teamIdentifier: "TEAM123456", changedProgram: true))
        #expect(labels(changed).map(\.label).contains("Path"))
    }

    @Test("A different program is named by its identifier in a label, in fixed wording that has no names")
    func differentProgram() {
        let changed = SettingsURIApprovalAlert.make(Display(name: "tool", identifier: "com.example.tool", path: "/tmp/tool", teamIdentifier: nil, changedProgram: true))
        #expect(changed.informativeText.contains("This is not the program you approved"))
        #expect(!changed.informativeText.contains("tool"))
        #expect(labels(changed).first { $0.label == "Identifier" }?.value.stringValue == "com.example.tool")
        let ordinary = SettingsURIApprovalAlert.make(Display(name: "tool", identifier: "com.example.tool", path: "/tmp/tool", teamIdentifier: nil))
        #expect(!ordinary.informativeText.contains("This is not the program you approved"))
    }

    @Test("A command-line tool carries the line that any program you run can use it")
    func commandLineToolLine() {
        let tool = SettingsURIApprovalAlert.make(Display(name: "rebrabctl", identifier: "rebrabctl", path: "/tmp/rebrabctl", teamIdentifier: nil, isCommandLineTool: true))
        #expect(tool.informativeText.contains("Any program you run can use this tool"))
        let app = SettingsURIApprovalAlert.make(Display(name: "App", identifier: "com.example.app", path: "/Applications/App.app", teamIdentifier: nil))
        #expect(!app.informativeText.contains("Any program you run"))
    }

    @Test("The Shortcuts tool says any shortcut can use it, and not the line for any program")
    func shortcutsLine() {
        var sender = SettingsURISender(bundleIdentifier: "com.apple.shortcuts.ShortcutsCommandLine", teamIdentifier: nil, codeHash: "aa")
        sender.replyAddress.signingIdentifier = "com.apple.shortcuts.ShortcutsCommandLine"
        sender.replyAddress.bundleURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        sender.replyAddress.isPlatformBinary = true
        let alert = SettingsURIApprovalAlert.make(SettingsURIHandler.approvalDisplay(for: sender))
        #expect(alert.informativeText.contains("Any shortcut you run can use this"))
        #expect(!alert.informativeText.contains("Any program you run"))
    }

    @Test("An Apple program is not described as unsigned")
    func platformBinary() {
        let apple = SettingsURIApprovalAlert.make(Display(name: "shortcuts", identifier: "com.apple.shortcuts.ShortcutsCommandLine", teamIdentifier: nil, isPlatformBinary: true, isCommandLineTool: true))
        #expect(!apple.informativeText.contains("not signed by a developer"))
        #expect(apple.informativeText.contains("comes with macOS"))
    }

    @Test("What the dialog shows for a sender comes from its signature, path and pin")
    func displayFromSender() {
        var sender = SettingsURISender(bundleIdentifier: "com.example.tool", teamIdentifier: nil, codeHash: "aa", displayName: "Tool")
        sender.replyAddress.bundleURL = URL(fileURLWithPath: "/usr/local/bin/tool")
        sender.replyAddress.isPlatformBinary = false
        let display = SettingsURIHandler.approvalDisplay(for: sender)
        #expect(display.name == "Tool")
        #expect(display.identifier == "com.example.tool")
        #expect(display.path == "/usr/local/bin/tool")
        #expect(display.isCommandLineTool)
        #expect(!display.changedProgram)
    }

    @Test("The dialog's body lists the same five things in every language, and says Privacy, not Automation")
    func bodyParity() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Thaw/Resources/Localizable.xcstrings")
        let catalog = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: [String: Any]])
        let key = try #require(strings.keys.first { $0.hasPrefix("If granted, this app will be able to") })
        #expect(key.contains("Privacy settings"), "the list is under Privacy")
        let localizations = try #require(strings[key]?["localizations"] as? [String: [String: Any]])
        func lines(_ language: String) -> [String] {
            let value = ((localizations[language]?["stringUnit"] as? [String: Any])?["value"] as? String) ?? ""
            return value.split(separator: "\n").map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        }
        let english = lines("en")
        #expect(english.count == 7, "an introduction, five things and a closing line")
        for language in localizations.keys.sorted() {
            #expect(lines(language).count == english.count, "\(language) has \(lines(language).count) lines")
            let value = ((localizations[language]?["stringUnit"] as? [String: Any])?["value"] as? String) ?? ""
            #expect(!value.contains("Automation"), "\(language) still says Automation")
        }
        let japanese = (((localizations["ja"]?["stringUnit"] as? [String: Any])?["value"] as? String) ?? "")
        #expect(!japanese.contains("無能"), "the Japanese says off, not incompetent")
        #expect(japanese.contains("有効/無効"))
        let ukrainian = (((localizations["uk"]?["stringUnit"] as? [String: Any])?["value"] as? String) ?? "")
        #expect(!ukrainian.hasPrefix("If granted"), "the Ukrainian is translated")
    }

    @Test("The warning for a program with no developer signature is localized in every language")
    func unsignedWarningLocalized() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Thaw/Resources/Localizable.xcstrings")
        let catalog = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: [String: Any]])
        #expect(strings["Warning: This app is not code-signed."] == nil, "the old wording is gone")
        let localizations = try #require(strings["Warning: This app is not signed by a developer."]?["localizations"] as? [String: Any])
        #expect(localizations.count >= 19)
    }

    @Test("The new strings are localized in every shipped language")
    func localized() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Thaw/Resources/Localizable.xcstrings")
        let catalog = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: [String: Any]])
        let languages = ["cs", "de", "es", "fr", "hu", "id", "it", "ja", "ko", "nl", "pl", "pt-BR", "ru", "th", "tr", "uk", "vi", "zh-Hans", "zh-Hant"]
        for key in [
            "Allow a program to control %@ settings?", "Program", "Identifier", "Path", "Script hosts and pass-through tools can’t be approved",
            "This is a program that comes with macOS.", "Any program you run can use this tool to control %@.",
            "This is not the program you approved: it is using the identifier of one you did. Check where it is before you allow it.",
            "Any shortcut you run can use this to control %@.",
        ] {
            let localizations = try #require((strings[key]?["localizations"]) as? [String: Any], "\(key) has no translations")
            for language in languages {
                let value = ((localizations[language] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
                #expect(value != nil, "\(key) in \(language)")
                #expect(!(value ?? "").hasSuffix("\n") && !(value ?? "").hasPrefix("\n"), "\(key) in \(language) has a stray newline")
            }
        }
    }
}
