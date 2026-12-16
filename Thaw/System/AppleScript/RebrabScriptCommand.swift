//
//  RebrabScriptCommand.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

/// The entire Apple Event interface. There are no object specifiers, script bodies or URLs to evaluate.
enum RebrabScriptCommand: Equatable {
    case section(SectionAction)
    case search(String)
    case listItems(includingIcons: Bool)
    case identifiers
    case showItem(String)
    case press(String, Click)
    case listProfiles
    case applyProfile(UUID)
    case settings

    enum SectionAction {
        case toggle, toggleAlways, show, hide

        /// An explicit show or hide is idempotent. During Zen only a close can change anything.
        func needsToggle(isHidden: Bool, zen: Bool) throws -> Bool {
            if self == .hide, isHidden { return false }
            if self == .show, !isHidden { return false }
            if zen, isHidden { throw RebrabScriptError.zenActive }
            return true
        }
    }

    enum Event: String, CaseIterable {
        case toggle = "Togl"
        case toggleAlways = "Toga"
        case show = "Show"
        case hide = "Hide"
        case search = "Find"
        case listItems = "List"
        case identifiers = "Idls"
        case showItem = "Peek"
        case press = "Open"
        case listProfiles = "Prfs"
        case applyProfile = "Aply"
        case settings = "Pref"

        var code: AEEventID { fourBytes(rawValue) }
    }

    enum Click: String, CaseIterable {
        case left = "Rbpl"
        case right = "Rbpr"
        case optionLeft = "Rbol"
        case optionRight = "Rbor"

        var code: OSType { fourBytes(rawValue) }
    }

    static let suite = fourBytes("Rbrb")
    static let clickKey = fourBytes("Rbck")
    static let iconKey = fourBytes("Rbic")

    private static func fourBytes(_ code: String) -> OSType {
        code.utf8.reduce(0) { ($0 << 8) | OSType($1) }
    }

    static func parse(_ event: NSAppleEventDescriptor) throws -> Self {
        guard event.eventClass == suite, let action = Event.allCases.first(where: { $0.code == event.eventID }) else {
            throw RebrabScriptError.invalidArgument
        }
        let direct = event.paramDescriptor(forKeyword: keyDirectObject)
        let click = event.paramDescriptor(forKeyword: clickKey)
        let icons = event.paramDescriptor(forKeyword: iconKey)
        let supplied = [direct, click, icons].compactMap { $0 }.count
        guard supplied == event.numberOfItems, click == nil || action == .press, icons == nil || action == .listItems else {
            throw RebrabScriptError.invalidArgument
        }
        switch action {
        case .search:
            return try .search(direct.map { try text($0, allowsEmpty: true) } ?? "")
        case .showItem:
            return try .showItem(text(direct))
        case .press:
            return try .press(text(direct), parseClick(click))
        case .applyProfile:
            guard let id = try UUID(uuidString: text(direct)) else { throw RebrabScriptError.invalidArgument }
            return .applyProfile(id)
        default:
            guard direct == nil else { throw RebrabScriptError.invalidArgument }
            return try simple(action, icons: icons)
        }
    }

    private static func simple(_ action: Event, icons: NSAppleEventDescriptor?) throws -> Self {
        switch action {
        case .toggle: .section(.toggle)
        case .toggleAlways: .section(.toggleAlways)
        case .show: .section(.show)
        case .hide: .section(.hide)
        case .listItems: try .listItems(includingIcons: includeIcons(icons))
        case .identifiers: .identifiers
        case .listProfiles: .listProfiles
        case .settings: .settings
        default: throw RebrabScriptError.invalidArgument
        }
    }

    private static func text(_ value: NSAppleEventDescriptor?, allowsEmpty: Bool = false) throws -> String {
        let types = [typeUnicodeText, typeUTF8Text, typeUTF16ExternalRepresentation, typeChar]
        guard let value, types.contains(value.descriptorType),
              let text = value.stringValue, text.utf8.count <= 16_384, !text.utf8.contains(0),
              allowsEmpty || !text.isEmpty
        else { throw RebrabScriptError.invalidArgument }
        return text
    }

    private static func includeIcons(_ value: NSAppleEventDescriptor?) throws -> Bool {
        guard let value else { return false }
        guard [typeTrue, typeFalse, typeBoolean].contains(value.descriptorType) else { throw RebrabScriptError.invalidArgument }
        return value.booleanValue
    }

    private static func parseClick(_ value: NSAppleEventDescriptor?) throws -> Click {
        guard let value else { return .left }
        guard value.descriptorType == typeEnumerated,
              let click = Click.allCases.first(where: { $0.code == value.enumCodeValue })
        else { throw RebrabScriptError.invalidArgument }
        return click
    }
}

/// Replies never include arguments, paths, script text or system diagnostics.
nonisolated enum RebrabScriptError: Error {
    case invalidArgument
    case disabled
    case denied
    case notReady
    case zenActive
    case missingAccessibility
    case unavailable
    case failed

    var code: Int32 {
        switch self {
        case .invalidArgument: Int32(errAECoercionFail)
        case .disabled, .denied, .zenActive, .missingAccessibility: Int32(errAEEventNotPermitted)
        case .unavailable: Int32(errAENoSuchObject)
        case .notReady, .failed: Int32(errAEEventNotHandled)
        }
    }

    var message: String {
        switch self {
        case .invalidArgument: String(localized: "Check the command and its arguments in Rebrab’s scripting dictionary.")
        case .disabled: String(localized: "Turn on “Let apps change settings” in Rebrab’s Privacy settings to use this command.")
        case .denied: String(localized: "Rebrab didn’t receive permission for this request. Wait before trying again.")
        case .notReady: String(localized: "Rebrab isn’t ready. Finish setup and try again.")
        case .zenActive: String(localized: "Zen Mode is on. Turn it off before running this command.")
        case .missingAccessibility: String(localized: "Rebrab needs Accessibility to use the menu bar.")
        case .unavailable: String(localized: "This menu bar item, section or profile isn’t available.")
        case .failed: String(localized: "Rebrab couldn’t complete the command.")
        }
    }
}
