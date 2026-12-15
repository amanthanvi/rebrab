//
//  ArrivalInbox.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// MB-SEC-042: the new apps waiting for the user to say where their icons go.
///
/// Only an app's first icon is asked about, judged against the follower's baseline (NewIconArrivals), so an upgrade or a
/// first run asks about nothing and an app that only reappears isn't asked. While a question waits, the icon is where
/// MB-SEC-041 put it. A question no one answers lapses after `lifetime`, and an app that quits takes its question with it;
/// either way the icon stays where it is. The questions persist across relaunches, as identifiers with the time each
/// arrived, and Reset Settings clears them.
nonisolated struct ArrivalInbox: Codable, Equatable, Sendable {
    /// One app waiting for an answer.
    struct Question: Codable, Equatable, Sendable {
        /// The app's bundle identifier.
        let app: String
        /// Its first icon, by canonical identifier.
        let identifier: String
        let arrivedAt: Date
        /// The app's icons that arrived while its question waited, by canonical identifier: an answer takes them along.
        var later: [String] = []

        init(app: String, identifier: String, arrivedAt: Date, later: [String] = []) {
            self.app = app
            self.identifier = identifier
            self.arrivedAt = arrivedAt
            self.later = later
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            app = try container.decode(String.self, forKey: .app)
            identifier = try container.decode(String.self, forKey: .identifier)
            arrivedAt = try container.decode(Date.self, forKey: .arrivedAt)
            later = try container.decodeIfPresent([String].self, forKey: .later) ?? []
        }

        /// The app's icons the answer is for: its first, then the later ones.
        var identifiers: [String] {
            [identifier] + later
        }
    }

    /// Where the user said an app's icons go.
    enum Answer: String, Codable, CaseIterable, Sendable {
        case show
        case hide
        case alwaysHide

        var section: MenuBarSectionName {
            switch self {
            case .show: .visible
            case .hide: .hidden
            case .alwaysHide: .alwaysHidden
            }
        }
    }

    /// How long a question waits for an answer.
    static let lifetime: TimeInterval = 24 * 60 * 60
    /// At most this many apps wait at once; a new app past them isn't asked about, and a stored inbox keeps its oldest.
    static let capacity = 20
    /// Where the questions are kept.
    static let defaultsKey = "RebrabArrivalInbox"

    /// The questions, oldest first.
    private(set) var questions: [Question] = []

    var isEmpty: Bool {
        questions.isEmpty
    }

    /// Asks about a new app's first icon. An app already waiting isn't asked again; returns whether this asked.
    @discardableResult
    mutating func ask(about identifier: String, at now: Date) -> Bool {
        let canonical = MenuBarItemTag.canonicalPersistentIdentifier(identifier)
        guard let app = Self.app(of: canonical), questions.count < Self.capacity, !questions.contains(where: { $0.app == app })
        else { return false }
        questions.append(Question(app: app, identifier: canonical, arrivedAt: now))
        return true
    }

    /// An app's later icon, while its question waits: it goes with the answer. Returns whether it was added.
    @discardableResult
    mutating func noteLater(_ identifier: String) -> Bool {
        let canonical = MenuBarItemTag.canonicalPersistentIdentifier(identifier)
        guard let app = Self.app(of: canonical), let index = questions.firstIndex(where: { $0.app == app }),
              !questions[index].identifiers.contains(canonical)
        else { return false }
        questions[index].later.append(canonical)
        return true
    }

    /// A question taken to be answered whose answer was refused: back in its place by when it arrived, unless its app
    /// was asked about again meanwhile.
    mutating func putBack(_ question: Question) {
        guard !questions.contains(where: { $0.app == question.app }) else { return }
        let index = questions.firstIndex { $0.arrivedAt > question.arrivedAt } ?? questions.endIndex
        questions.insert(question, at: index)
    }

    /// Drops every question (the marker setting is back on), and returns them.
    @discardableResult
    mutating func dropAll() -> [Question] {
        defer { questions = [] }
        return questions
    }

    /// The app a canonical identifier's icon belongs to, when an app may be asked about: named, not "null", and neither
    /// Apple's nor Rebrab's own (its icon, dividers and stand-ins).
    static func app(of canonical: String, own: Set<String> = ThawMenuBarIdentity.ownedBundleIdentifiers) -> String? {
        guard let parts = MenuBarItemTag.persistentIdentifierParts(canonical) else { return nil }
        let app = parts.namespace
        guard !app.isEmpty, app != "null", !parts.title.isEmpty, parts.title != "null", !SharedConstants.isAppleBundleIdentifier(app),
              !own.contains(where: { app == $0 || app.hasPrefix("\($0).") })
        else { return nil }
        return app
    }

    /// Drops the questions older than lifetime, and those dated more than a lifetime ahead (the clock went back), and
    /// returns them: their icons stay where they are.
    @discardableResult
    mutating func lapse(at now: Date, lifetime: TimeInterval = Self.lifetime) -> [Question] {
        let lapsed = questions.filter { now.timeIntervalSince($0.arrivedAt) >= lifetime || $0.arrivedAt > now.addingTimeInterval(lifetime) }
        questions.removeAll { lapsed.contains($0) }
        return lapsed
    }

    /// Drops the questions of apps no longer running, and returns them.
    @discardableResult
    mutating func dropQuit(running: Set<String>) -> [Question] {
        let quit = questions.filter { !running.contains($0.app) }
        questions.removeAll { quit.contains($0) }
        return quit
    }

    /// The question about app, taken out of the inbox to be answered; nil when none waits.
    mutating func take(_ app: String) -> Question? {
        guard let index = questions.firstIndex(where: { $0.app == app }) else { return nil }
        return questions.remove(at: index)
    }

    /// When the oldest question lapses, for a timer; nil when none waits.
    /// The questions' clocks stood still for interval (#474): each waits that much longer, arriving no later than now.
    mutating func shiftClocks(by interval: TimeInterval, now: Date) {
        guard interval > 0 else { return }
        questions = questions.map {
            Question(app: $0.app, identifier: $0.identifier, arrivedAt: min($0.arrivedAt.addingTimeInterval(interval), now), later: $0.later)
        }
    }

    func nextLapse(lifetime: TimeInterval = Self.lifetime) -> Date? {
        questions.map(\.arrivedAt).min().map { $0.addingTimeInterval(lifetime) }
    }

    // MARK: Persistence

    /// The inbox saved in defaults, its questions checked (validated); empty when there is none, or it can't be read.
    static func load(from defaults: UserDefaults, now: Date = Date(), own: Set<String> = ThawMenuBarIdentity.ownedBundleIdentifiers) -> ArrivalInbox {
        guard let data = defaults.data(forKey: defaultsKey), let inbox = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return Self(questions: validated(inbox.questions, now: now, own: own))
    }

    private init(questions: [Question]) {
        self.questions = questions
    }

    init() {}

    /// The stored questions Rebrab would have asked: each icon's identifier canonical and in its own app's namespace, the
    /// app one ask(about:at:) asks about, one question per app, the oldest `capacity` of them, none dated after now. A
    /// later icon must be its app's too, and is kept once.
    static func validated(_ stored: [Question], now: Date, own: Set<String>) -> [Question] {
        var apps: Set<String> = []
        var kept: [Question] = []
        for question in stored.sorted(by: { $0.arrivedAt < $1.arrivedAt }) {
            let canonical = MenuBarItemTag.canonicalPersistentIdentifier(question.identifier)
            guard canonical == question.identifier, app(of: canonical, own: own) == question.app, apps.insert(question.app).inserted
            else { continue }
            var seen: Set<String> = [canonical]
            let later = question.later.filter { identifier in
                let canonical = MenuBarItemTag.canonicalPersistentIdentifier(identifier)
                return canonical == identifier && app(of: canonical, own: own) == question.app && seen.insert(canonical).inserted
            }
            kept.append(Question(app: question.app, identifier: canonical, arrivedAt: min(question.arrivedAt, now), later: later))
            if kept.count == capacity { break }
        }
        return kept
    }

    /// Saves the inbox, or removes it when empty.
    func save(to defaults: UserDefaults) {
        guard !isEmpty, let data = try? JSONEncoder().encode(self) else {
            defaults.removeObject(forKey: Self.defaultsKey)
            return
        }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
