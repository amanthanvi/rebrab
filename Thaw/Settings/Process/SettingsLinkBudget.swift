//
//  SettingsLinkBudget.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import OSLog

/// What became of a message its sender tried to send.
nonisolated enum SendResult: String, Equatable, Sendable {
    case sent
    /// Over the limit for its name, so nothing was written.
    case tooLarge
    /// The link is closed, or stopped sending, so nothing was written.
    case closed
    /// The payload could not be encoded, so there was no message to write.
    case unencodable

    /// The result's fixed name, safe for public logs.
    var logToken: String { rawValue }
}

/// How large a line may be, by what it carries.
///
/// One table names every message the link carries: its kind and name, which also say which way it goes. A request or a
/// command goes to the app, a status or a reply to the settings process, and each bare event the way its case says
/// (`settingsChanged` and `storeChanged` both). A reply is keyed by the name of the request it answers. An entry that
/// narrows a request is a bound the payload's type already gives; every other entry is the ceiling, the largest line a
/// process reads (`SettingsLinkMessage.maximumLineBytes`). Every send checks `limit`, clamped to the bound its sender
/// was built with, so a test that injects a small bound still means that bound.
nonisolated enum SettingsLinkBudget {
    enum Direction: Equatable, Hashable, Sendable {
        case toHost
        case toChild
    }

    enum Kind: String, Equatable, Hashable, Sendable {
        case request
        case reply
        case status
        case command
        case event

        /// The kind's fixed name, safe for public logs.
        var logToken: String { rawValue }
    }

    struct Key: Hashable, Sendable {
        let kind: Kind
        let name: String
    }

    struct Entry: Equatable, Sendable {
        let direction: Direction
        let key: Key
        let limit: Int
    }

    /// A name for a log: the registered one, or a fixed word when a frame brought a name of its own.
    struct Subject: Sendable {
        let logToken: String
    }

    /// Every table entry is at least this large, so a correlated failure reply always fits.
    static let floor = 1024
    static let ceiling = SettingsLinkMessage.maximumLineBytes

    /// Names the app sends the settings process as live state.
    static let statusNames = [
        "appearance.surroundings", "displays.activeProfile", "displays.spacingApply", "displays.spaces", "hotkeys.bindings",
        "items.cache", "items.colors", "items.hello", "items.pictures", "modules.state", "permissions.status",
        "profiles.applyNotice", "profiles.list", "profiles.syncStatus", "revealLock.relocked", "revealLock.revoked", "revealLock.state",
        "thawBar.replacedOriginals", "thawBar.switchedOffApps", "tools.answer", "tools.moves", "tools.status",
    ]

    /// Names of what the settings process has the app run.
    static let commandNames = [
        "appearance.look", "appearance.preview", "displays.reapplySpacing", "hotkeys.assign", "hotkeys.capture",
        "hotkeys.recording", "items.listen", "items.sampleColors", "modules.refresh", "modules.setEnabled", "modules.start",
        "permissions.readNow", "thawBar.open", "tools.perform", "tools.refresh", "tools.relaunch",
    ]

    /// Names of what the settings process asks the app and waits for. Each has a reply under the same name.
    static let requestNames = [
        "displays.commit", "displays.presentation", "modules.retryStop", "onboarding.finish", "permissions.requestGrant",
        "privacy.approvalsSnapshot", "privacy.editApprovals", "profiles.dismissApplyNotice", "profiles.importHandoff",
        "profiles.perform", "profiles.sync", "profiles.undo", "revealLock.confirm", "revealLock.set", "tools.settingsBackup",
        "tools.settingsTransfer",
    ]

    /// The bare events, and the way each goes.
    static let events: [(name: String, directions: [Direction])] = [
        ("show", [.toChild]), ("shownInApp", [.toChild]),
        ("openInApp", [.toHost]), ("pageChanged", [.toHost]), ("quit", [.toHost]),
        ("settingsChanged", [.toHost, .toChild]), ("storeChanged", [.toHost, .toChild]),
    ]

    /// Requests whose payload has a bound its type gives. Privacy's pair carries at most 8 KiB of decoded bytes, which is
    /// 10,924 bytes of base64, doubled for the worst escaping and with the envelope on top: under 32 KiB. The others carry
    /// one UUID or one `Bool`; an import's contents go through the handoff directory, so its request names only the file.
    private static let narrowedRequests: [String: Int] = [
        "privacy.editApprovals": 32 * 1024,
        "privacy.approvalsSnapshot": 32 * 1024,
        "profiles.undo": 4 * 1024,
        "profiles.dismissApplyNotice": 4 * 1024,
        "profiles.importHandoff": 4 * 1024,
        "tools.settingsTransfer": 4 * 1024,
        "revealLock.confirm": 4 * 1024,
    ]

    static let entries: [Entry] = {
        var all = [Entry]()
        for name in requestNames {
            let limit = narrowedRequests[name] ?? ceiling
            all.append(Entry(direction: .toHost, key: Key(kind: .request, name: name), limit: limit))
            all.append(Entry(direction: .toChild, key: Key(kind: .reply, name: name), limit: ceiling))
        }
        all += commandNames.map { Entry(direction: .toHost, key: Key(kind: .command, name: $0), limit: ceiling) }
        all += statusNames.map { Entry(direction: .toChild, key: Key(kind: .status, name: $0), limit: ceiling) }
        for (name, directions) in events {
            all += directions.map { Entry(direction: $0, key: Key(kind: .event, name: name), limit: ceiling) }
        }
        return all
    }()

    private static let limits = Dictionary(entries.map { ($0.key, $0.limit) }, uniquingKeysWith: min)

    /// The largest line, before its newline, a message of this kind and name may be, never more than `bound`. A name with
    /// no entry gets the ceiling, so a table that is behind a new name narrows nothing.
    static func limit(_ kind: Kind, _ name: String, bound: Int) -> Int {
        min(limits[Key(kind: kind, name: name)] ?? ceiling, bound)
    }

    /// The limit for a message, or `bound` when the message has no name of its own (a reply, which is named by its request).
    static func limit(for message: SettingsLinkMessage, bound: Int) -> Int {
        guard let key = key(of: message) else { return bound }
        return limit(key.kind, key.name, bound: bound)
    }

    /// True when a payload of this many bytes can't fit in `limit`, whatever the rest of the line is: it is base64 inside
    /// the line, so the line is at least four bytes for every three. Cheap, and checked before anything is encoded.
    static func exceeds(payloadBytes: Int, limit: Int) -> Bool {
        4 * ((payloadBytes + 2) / 3) > limit
    }

    /// A message's kind and name. A reply has none: its request's name is the caller's to give. A bare event is named by
    /// its case. No `default`: a new case must say here what it is.
    static func key(of message: SettingsLinkMessage) -> Key? {
        switch message {
        case let .request(_, name, _): Key(kind: .request, name: name)
        case let .command(name, _): Key(kind: .command, name: name)
        case let .status(topic, _): Key(kind: .status, name: topic)
        case .reply: nil
        case .show, .shownInApp, .settingsChanged, .storeChanged, .openInApp, .pageChanged, .quit:
            Key(kind: .event, name: eventName(message) ?? hostEventName(message) ?? "")
        }
    }

    private static func eventName(_ message: SettingsLinkMessage) -> String? {
        switch message {
        case .show: "show"
        case .shownInApp: "shownInApp"
        case .settingsChanged: "settingsChanged"
        case .storeChanged: "storeChanged"
        case .openInApp, .pageChanged, .quit, .request, .command, .status, .reply: nil
        }
    }

    private static func hostEventName(_ message: SettingsLinkMessage) -> String? {
        switch message {
        case .openInApp: "openInApp"
        case .pageChanged: "pageChanged"
        case .quit: "quit"
        case .show, .shownInApp, .settingsChanged, .storeChanged, .request, .command, .status, .reply: nil
        }
    }

    /// The message's line if it fits the limit for its name, clamped to `bound`; nil, and logged, if it doesn't. The cheap
    /// bound goes first, so a payload that can't fit is never encoded into a line.
    static func fittingLine(of message: SettingsLinkMessage, bound: Int) -> Data? {
        let key = key(of: message)
        let limit = limit(for: message, bound: bound)
        if let payloadBytes = message.payloadByteCount, exceeds(payloadBytes: payloadBytes, limit: limit) {
            log(.tooLarge, key: key, byteCount: payloadBytes)
            return nil
        }
        let line = message.line
        guard SettingsLinkMessage.fits(line, maximumLineBytes: limit) else {
            log(.tooLarge, key: key, byteCount: line.count - 1)
            return nil
        }
        return line
    }

    /// Whether a watcher has dealt with a status it tried to send, so the same payload isn't tried again: it went, or it
    /// can never go. A link that was closed took nothing, and an unencoded payload was never a status.
    static func settles(_ result: SendResult?) -> Bool {
        result == .sent || result == .tooLarge
    }

    // MARK: Logs

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.amanthanvi.rebrab",
        category: "SettingsLinkBudget"
    )

    /// The name to log for a key: only a registered one, since a frame can carry any string.
    static func subject(_ key: Key?) -> Subject {
        guard let key, limits[key] != nil else { return Subject(logToken: "unknown") }
        return Subject(logToken: key.name)
    }

    /// Logs a message that wasn't sent: its kind, its registered name, its size and why. Never the payload.
    static func log(_ result: SendResult, key: Key?, byteCount: Int) {
        let subject = subject(key)
        let kind = key?.kind ?? .reply
        switch result {
        case .sent:
            break
        case .closed:
            logger.debug("Settings link didn't send a \(kind.logToken, privacy: .public) \(subject.logToken, privacy: .public) (\(byteCount, privacy: .public) bytes): \(result.logToken, privacy: .public)")
        case .tooLarge, .unencodable:
            logger.error("Settings link didn't send a \(kind.logToken, privacy: .public) \(subject.logToken, privacy: .public) (\(byteCount, privacy: .public) bytes): \(result.logToken, privacy: .public)")
        }
    }
}

nonisolated extension SettingsLinkMessage {
    /// The least a line may be limited to: the correlated `frameTooLarge` failure reply, about 110 bytes, and every other
    /// fixed fallback, fits with room to spare.
    static let minimumLineBytes = 512

    /// The bytes of the payload the message carries, before they are encoded into the line.
    var payloadByteCount: Int? {
        switch self {
        case let .request(_, _, payload), let .command(_, payload), let .status(_, payload): payload.count
        case let .reply(_, payload, _): payload?.count
        default: nil
        }
    }
}
