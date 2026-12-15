//
//  ControlCommand.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

public enum ControlBuild: String, Sendable {
    case release = "com.amanthanvi.rebrab"
    case development = "com.amanthanvi.rebrab.dev"
}

public enum ControlField: String, Sendable {
    case key = "key"
    case value = "value"
    case display = "display"
    case bundle = "bundle"
    case itemID = "item-id"
    case build = "build"

    fileprivate func accepts(_ text: String) -> Bool {
        let limit = self == .key || self == .bundle ? 255 : 1024
        let controls = CharacterSet.controlCharacters.union(.newlines)
        guard !text.isEmpty, text.utf8.count <= limit,
              !text.unicodeScalars.contains(where: controls.contains) else { return false }
        switch self {
        case .display: return UUID(uuidString: text)?.uuidString == text
        case .build: return ControlBuild(rawValue: text) != nil
        default: return true
        }
    }
}

/// The v1 path uses the CLI spelling. Only the ordinary URL host differs for toggle-setting.
public enum ControlCommand: String, CaseIterable, Sendable {
    case toggleHidden = "toggle-hidden"
    case toggleAlwaysHidden = "toggle-always-hidden"
    case search = "search"
    case toggleThawBar = "toggle-thawbar"
    case toggleApplicationMenus = "toggle-application-menus"
    case toggleZenMode = "toggle-zen-mode"
    case toggleLayoutEditor = "toggle-layout-editor"
    case openSettings = "open-settings"
    case dumpItems = "dump-items"
    case set = "set"
    case toggleSetting = "toggle-setting"
    case authorize = "authorize"
    case restorePerAppHides = "restore-per-app-hides"
    case revealItem = "reveal-item"

    public var host: String { self == .toggleSetting ? "toggle" : rawValue }

    public struct Shape: Sendable {
        public let requirement: ControlReply.Requirement
        public let values: [ControlField]
        public let flags: [ControlField]
        public let exactlyOneOf: [ControlField]

        fileprivate init(
            _ requirement: ControlReply.Requirement,
            values: [ControlField] = [],
            optional: [ControlField] = [],
            exactlyOneOf: [ControlField] = []
        ) {
            self.requirement = requirement
            self.values = values
            self.flags = optional + exactlyOneOf
            self.exactlyOneOf = exactlyOneOf
        }

        /// Required values in table order, then any supplied flags in table order.
        public var fieldOrder: [ControlField] { values + flags }
    }

    public var shape: Shape {
        switch self {
        case .authorize: Shape(.authorize)
        case .set: Shape(.approvalRequired, values: [.key, .value], optional: [.display])
        case .toggleSetting: Shape(.approvalRequired, values: [.key], optional: [.display])
        case .revealItem: Shape(.approvalRequired, exactlyOneOf: [.bundle, .itemID])
        case .restorePerAppHides: Shape(.teamSignedCLI, exactlyOneOf: [.build])
        case .toggleThawBar, .dumpItems: Shape(.approvalRequired)
        case .toggleHidden, .toggleAlwaysHidden, .search, .toggleApplicationMenus,
             .toggleZenMode, .toggleLayoutEditor, .openSettings: Shape(.noApprovalRequired)
        }
    }
}

/// Validates syntax only. The host must still verify the target, setting, value and scope.
public struct ControlRequest: Equatable, Sendable {
    public let command: ControlCommand
    public let fields: [ControlField: String]
    public var requirement: ControlReply.Requirement { command.shape.requirement }
    public var namedBuild: ControlBuild? { fields[.build].flatMap(ControlBuild.init(rawValue:)) }

    init(command: ControlCommand, fields: [ControlField: String]) throws(ControlResult.SendFailure) {
        let shape = command.shape
        guard shape.values.allSatisfy(fields.keys.contains),
              fields.keys.allSatisfy(shape.fieldOrder.contains),
              shape.exactlyOneOf.isEmpty || shape.exactlyOneOf.count(where: fields.keys.contains) == 1
        else { throw .usage }
        if fields[.build] == "com.amanthanvi.rebrab-test" { throw .incompatibleBuild }
        guard fields.allSatisfy({ $0.key.accepts($0.value) }) else { throw .usage }
        self.command = command
        self.fields = fields
    }

    /// Command and operands only. Reject duplicates before they could overwrite an earlier value.
    public init(arguments: [String]) throws(ControlResult.SendFailure) {
        guard let first = arguments.first, first.utf8.count <= ControlURL.maximumBytes,
              let command = ControlCommand(rawValue: first)
        else { throw .usage }
        let shape = command.shape
        var rest = arguments.dropFirst()
        guard rest.count <= shape.values.count + 2 * shape.flags.count,
              rest.allSatisfy({ $0.utf8.count <= ControlURL.maximumBytes }) else { throw .usage }
        var fields = [ControlField: String]()
        while let token = rest.popFirst() {
            if token.utf8.first == UInt8(ascii: "-") {
                guard token.utf8.starts(with: "--".utf8),
                      let name = String(bytes: token.utf8.dropFirst(2), encoding: .utf8),
                      let flag = ControlField(rawValue: name), shape.flags.contains(flag), fields[flag] == nil,
                      let value = rest.popFirst(), !value.utf8.starts(with: "--".utf8)
                else { throw .usage }
                fields[flag] = value
            } else {
                try shape.readValue(token, into: &fields)
            }
        }
        try self.init(command: command, fields: fields)
    }
}

private extension ControlCommand.Shape {
    func readValue(_ token: String, into fields: inout [ControlField: String]) throws(ControlResult.SendFailure) {
        // Split on the ASCII byte even when the value starts with a combining mark.
        let pair = token.utf8.split(separator: UInt8(ascii: "="), maxSplits: 1, omittingEmptySubsequences: false)
        guard let name = String(bytes: pair[0], encoding: .utf8) else { throw .usage }
        if pair.count == 1 {
            guard values == [.key], fields[.key] == nil else { throw .usage }
            fields[.key] = name
            return
        }
        guard let value = String(bytes: pair[1], encoding: .utf8) else { throw .usage }
        if let field = ControlField(rawValue: name), values.contains(field) {
            guard fields[field] == nil else { throw .usage }
            fields[field] = value
        } else {
            guard values == [.key, .value], fields[.key] == nil, fields[.value] == nil else { throw .usage }
            fields[.key] = name
            fields[.value] = value
        }
    }
}
