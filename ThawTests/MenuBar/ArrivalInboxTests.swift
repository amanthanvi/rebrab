//
//  ArrivalInboxTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-042's inbox: who waits, the lapse, quitting, and the questions kept across relaunches.
@Suite("New items' inbox")
struct ArrivalInboxTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("A new app's first icon is asked about once; another icon of a waiting app isn't asked again")
    func asksOncePerApp() {
        var inbox = ArrivalInbox()
        let first = inbox.ask(about: "com.a:A1", at: start), again = inbox.ask(about: "com.a:A2", at: start + 5)
        let other = inbox.ask(about: "com.b:B", at: start + 10), unnamed = inbox.ask(about: "", at: start)
        #expect(first && other)
        #expect(!again, "its app already waits")
        #expect(!unnamed, "nothing to name, nothing asked")
        #expect(inbox.questions.map(\.app) == ["com.a", "com.b"])
        #expect(inbox.questions.first?.identifier == MenuBarItemTag.canonicalPersistentIdentifier("com.a:A1"))
    }

    @Test("A question no one answers lapses after a day; one dated a day ahead (the clock went back) lapses too")
    func lapses() {
        var inbox = ArrivalInbox()
        inbox.ask(about: "com.a:A", at: start)
        inbox.ask(about: "com.b:B", at: start + 3600)
        #expect(inbox.nextLapse() == start + ArrivalInbox.lifetime)
        let early = inbox.lapse(at: start + ArrivalInbox.lifetime - 1), due = inbox.lapse(at: start + ArrivalInbox.lifetime)
        #expect(early.isEmpty)
        #expect(due.map(\.app) == ["com.a"])
        #expect(inbox.questions.map(\.app) == ["com.b"])
        var ahead = ArrivalInbox()
        ahead.ask(about: "com.c:C", at: start + 2 * ArrivalInbox.lifetime)
        let back = ahead.lapse(at: start)
        #expect(back.map(\.app) == ["com.c"])
        var short = ArrivalInbox()
        short.ask(about: "com.d:D", at: start)
        let shortened = short.lapse(at: start + 61, lifetime: 60)
        #expect(shortened.map(\.app) == ["com.d"], "a Debug build's shortened lapse")
    }

    @Test("An app that quits takes its question with it")
    func quittingDropsTheQuestion() {
        var inbox = ArrivalInbox()
        inbox.ask(about: "com.a:A", at: start)
        inbox.ask(about: "com.b:B", at: start)
        let quit = inbox.dropQuit(running: ["com.b", "com.other"])
        #expect(quit.map(\.app) == ["com.a"])
        #expect(inbox.questions.map(\.app) == ["com.b"])
    }

    @Test("An answer takes the question out; an app that doesn't wait has none")
    func answerTakesIt() {
        var inbox = ArrivalInbox()
        inbox.ask(about: "com.a:A", at: start)
        let taken = inbox.take("com.a"), again = inbox.take("com.a")
        #expect(taken?.identifier == MenuBarItemTag.canonicalPersistentIdentifier("com.a:A"))
        #expect(inbox.isEmpty && again == nil)
        #expect(ArrivalInbox.Answer.allCases.map(\.section) == [.visible, .hidden, .alwaysHidden])
    }

    @Test("The questions persist across relaunches; an empty inbox leaves nothing behind, and an unreadable one reads empty")
    func persists() throws {
        let name = "ArrivalInboxTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var inbox = ArrivalInbox()
        inbox.ask(about: "com.a:A", at: start)
        inbox.save(to: defaults)
        #expect(ArrivalInbox.load(from: defaults, now: start + 10) == inbox)
        _ = inbox.take("com.a")
        inbox.save(to: defaults)
        #expect(defaults.object(forKey: ArrivalInbox.defaultsKey) == nil)
        defaults.set(Data("not json".utf8), forKey: ArrivalInbox.defaultsKey)
        #expect(ArrivalInbox.load(from: defaults).isEmpty)
    }

    @Test("Nothing is asked about an icon with no app or title, \"null\", Apple's or Rebrab's own; at most twenty apps wait")
    func whoMayBeAsked() {
        var inbox = ArrivalInbox()
        let own: Set<String> = ["com.rebrab"]
        for identifier in ["null:X", "com.a:null", "com.a:", ":A", "com.apple.controlcenter:WiFi"] {
            #expect(ArrivalInbox.app(of: identifier, own: own) == nil, "\(identifier)")
            let asked = inbox.ask(about: identifier, at: start)
            #expect(!asked, "\(identifier)")
        }
        #expect(ArrivalInbox.app(of: "com.rebrab:Icon", own: own) == nil && ArrivalInbox.app(of: "com.rebrab.extra-1:Item", own: own) == nil)
        #expect(ArrivalInbox.app(of: "com.rebrabber:Item", own: own) == "com.rebrabber", "another app whose name only starts like it")
        for index in 0 ..< ArrivalInbox.capacity {
            let asked = inbox.ask(about: "com.app\(index):Item", at: start)
            #expect(asked)
        }
        let past = inbox.ask(about: "com.one-too-many:Item", at: start)
        #expect(!past, "the twenty-first app isn't asked about")
        #expect(inbox.questions.count == ArrivalInbox.capacity)
    }

    @Test("An app's later icons go with its question, once each; a refused answer's question goes back in its place")
    func laterIconsAndPuttingBack() throws {
        var inbox = ArrivalInbox()
        inbox.ask(about: "com.a:A", at: start)
        inbox.ask(about: "com.b:B", at: start + 20)
        let noted = inbox.noteLater("com.a:A2"), twice = inbox.noteLater("com.a:A2"), firstAgain = inbox.noteLater("com.a:A")
        #expect(noted && !twice && !firstAgain)
        let otherApp = inbox.noteLater("com.c:C")
        #expect(!otherApp, "no question waits for its app")
        #expect(inbox.questions.first?.identifiers == ["com.a:A", "com.a:A2"])
        let took = inbox.take("com.a")
        let taken = try #require(took)
        inbox.ask(about: "com.c:C", at: start + 30)
        inbox.putBack(taken)
        #expect(inbox.questions.map(\.app) == ["com.a", "com.b", "com.c"], "by when it arrived: first")
        #expect(inbox.questions.first == taken, "its later icons with it")
        let tookMiddle = inbox.take("com.b")
        let middle = try #require(tookMiddle)
        inbox.putBack(middle)
        #expect(inbox.questions.map(\.app) == ["com.a", "com.b", "com.c"], "by when it arrived: between the others")
        inbox.putBack(ArrivalInbox.Question(app: "com.b", identifier: "com.b:B", arrivedAt: start))
        #expect(inbox.questions.map(\.app) == ["com.a", "com.b", "com.c"], "an app already waiting isn't put back twice")
        let dropped = inbox.dropAll()
        #expect(dropped.count == 3 && inbox.isEmpty)
    }

    @Test("Stored questions are checked as they load: canonical, their app's own, askable, one per app, twenty at most, none ahead of now")
    func loadValidates() throws {
        let name = "ArrivalInboxTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let placeholder = "com.knollsoft.Rectangle:_NS:8"
        try #require(MenuBarItemTag.canonicalPersistentIdentifier(placeholder) != placeholder)
        let now = start + 1000
        var stored = [
            ArrivalInbox.Question(app: "com.knollsoft.Rectangle", identifier: placeholder, arrivedAt: start),
            ArrivalInbox.Question(app: "com.a", identifier: "com.b:B", arrivedAt: start),
            ArrivalInbox.Question(app: "com.apple.controlcenter", identifier: "com.apple.controlcenter:WiFi", arrivedAt: start),
            ArrivalInbox.Question(app: "com.rebrab", identifier: "com.rebrab:Icon", arrivedAt: start),
            ArrivalInbox.Question(app: "com.rebrab.extra-1", identifier: "com.rebrab.extra-1:Item", arrivedAt: start),
            ArrivalInbox.Question(app: "null", identifier: "null:X", arrivedAt: start),
            ArrivalInbox.Question(app: "com.d", identifier: "com.d:D", arrivedAt: start + 5, later: ["com.d:D2", "com.d:D2", "com.e:E", "com.d:D"]),
            ArrivalInbox.Question(app: "com.d", identifier: "com.d:Again", arrivedAt: start + 6),
            ArrivalInbox.Question(app: "com.f", identifier: "com.f:F", arrivedAt: now + 5000),
        ]
        for index in 0 ..< 30 {
            stored.append(ArrivalInbox.Question(app: "com.many\(index)", identifier: "com.many\(index):Item", arrivedAt: start + 10 + Double(index)))
        }
        try defaults.set(JSONEncoder().encode(["questions": stored]), forKey: ArrivalInbox.defaultsKey)
        let loaded = ArrivalInbox.load(from: defaults, now: now, own: ["com.rebrab"])
        #expect(loaded.questions.count == ArrivalInbox.capacity)
        #expect(loaded.questions.first == ArrivalInbox.Question(app: "com.d", identifier: "com.d:D", arrivedAt: start + 5, later: ["com.d:D2"]))
        #expect(loaded.questions.dropFirst().map(\.app) == (0 ..< 19).map { "com.many\($0)" }, "the oldest twenty")
        #expect(!loaded.questions.contains { $0.app == "com.f" }, "past the twenty once it's dated now")
        let ahead = ArrivalInbox.validated([ArrivalInbox.Question(app: "com.f", identifier: "com.f:F", arrivedAt: now + 5000)], now: now, own: [])
        #expect(ahead.map(\.arrivedAt) == [now], "a question dated ahead (the clock went back) counts from now")
    }

    @Test("An inbox saved before later icons were kept still loads")
    func readsTheEarlierShape() throws {
        let json = #"{"questions":[{"app":"com.a","identifier":"com.a:A","arrivedAt":800000000}]}"#
        let inbox = try JSONDecoder().decode(ArrivalInbox.self, from: Data(json.utf8))
        #expect(inbox.questions.map(\.identifiers) == [["com.a:A"]])
    }
}
