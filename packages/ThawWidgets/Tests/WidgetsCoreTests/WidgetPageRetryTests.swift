//
//  WidgetPageRetryTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Synchronization
import Testing
@_spi(Testing) import ThawModuleKit
@testable import WidgetsCore

/// What the server, or the network before it, does with a request.
private enum Reply: Sendable {
    case text(String)
    case status(Int)
    case failure(URLError.Code)
    /// An error the system reports in another domain than its URL errors.
    case systemError(String, Int)
    /// The connection drops with the answer half sent.
    case cutShort
    /// Nothing comes, for as long as the request runs.
    case silence
    /// The server sends the request on, and this is what becomes of it there.
    indirect case redirect(then: Reply)
}

/// Stands in for the network: counts the requests and gives each the same reply.
private final class FakeNetwork: URLProtocol, @unchecked Sendable {
    static let reply = Mutex(Reply.text("42"))
    static let requests = Mutex(0)

    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.withLock { $0 += 1 }
        answer(Self.reply.withLock { $0 })
    }

    private func answer(_ reply: Reply) {
        switch reply {
        case let .text(body): respond(200, body)
        case let .status(status): respond(status, "slow down")
        case let .failure(code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
            return
        case let .systemError(domain, code):
            client?.urlProtocol(self, didFailWithError: NSError(domain: domain, code: code))
            return
        case .silence: return
        case let .redirect(next):
            guard let from = request.url, from.path != "/moved" else { return answer(next) }
            let response = HTTPURLResponse(url: from, statusCode: 302, httpVersion: nil, headerFields: ["Location": "/moved"])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: from.appending(path: "moved")), redirectResponse: response)
            return
        case .cutShort:
            respond(200, "4")
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    private func respond(_ status: Int, _ body: String) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
    }

    override func stopLoading() {}
}

private let address = "https://example.com"

private func pageWidget(_ address: String, every interval: Double) -> WidgetDefinition {
    WidgetDefinition(title: "W", nodes: [
        WidgetNode(id: "u", name: "Page", kind: .urlRequest(URLRequestSettings(url: address, intervalSeconds: interval))),
        WidgetNode(id: "t", name: "T", kind: .text(TextSettings()), inputs: ["u"]),
    ])
}

private func fakeSession(timeout: TimeInterval = WidgetNetwork.timeout) -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = timeout
    configuration.timeoutIntervalForResource = timeout
    configuration.protocolClasses = [FakeNetwork.self]
    return URLSession(configuration: configuration)
}

/// One widget with one Web page step, on a clock the test moves.
@MainActor
private final class Page {
    let sources: ExternalSources
    var widget: WidgetDefinition
    var now = Date(timeIntervalSinceReferenceDate: 1000)
    /// When each request was made, in seconds from the first look.
    private(set) var asks: [Double] = []
    /// How long the requests really took. That counts, and moves what comes after them, so a time is right to within this.
    private var spent = 0.5
    private let first = Date(timeIntervalSinceReferenceDate: 1000)
    /// A read that ends says so here.
    private var scheduleChanges = 0
    private let networkSwitch: Switch
    private let original = WidgetNetwork.shared

    private final class Switch: Sendable {
        let isOn = Mutex(true)
    }

    init(_ address: String = address, every interval: Double, timeout: TimeInterval = WidgetNetwork.timeout) {
        let networkSwitch = Switch()
        self.networkSwitch = networkSwitch
        sources = ExternalSources(networkSwitch: { networkSwitch.isOn.withLock { $0 } }, hostSuite: nil)
        widget = pageWidget(address, every: interval)
        FakeNetwork.requests.withLock { $0 = 0 }
        WidgetNetwork.replaceSharedSessionForTesting(fakeSession(timeout: timeout))
        sources.onScheduleChange = { [weak self] in self?.scheduleChanges += 1 }
    }

    isolated deinit {
        sources.stopAll()
        WidgetNetwork.replaceSharedSessionForTesting(original)
    }

    var requests: Int { FakeNetwork.requests.withLock { $0 } }
    func reply(_ reply: Reply) { FakeNetwork.reply.withLock { $0 = reply } }
    func turnSwitch(on: Bool) { networkSwitch.isOn.withLock { $0 = on } }

    func edit(_ address: String = address, every interval: Double) {
        widget.nodes[0].kind = .urlRequest(URLRequestSettings(url: address, intervalSeconds: interval))
    }

    /// One evaluation, as a tick makes. A request it starts is waited for.
    @discardableResult
    func look() async throws -> FlowValue? {
        let started = sources.startedReads
        let clock = ContinuousClock.now
        _ = sources.values(for: widget, now: now)
        if sources.startedReads > started {
            asks.append(now.timeIntervalSince(first))
            let before = scheduleChanges
            for _ in 0 ..< 2000 where scheduleChanges == before {
                try await Task.sleep(for: .milliseconds(10))
            }
            spent += (ContinuousClock.now - clock) / .seconds(1)
        }
        return sources.values(for: widget, now: now)["u"]
    }

    /// Checks how long it is until the next request is due.
    func expect(wait: Double, sourceLocation: SourceLocation = #_sourceLocation) {
        let due = sources.earliestDue?.timeIntervalSince(now)
        #expect(due.map { abs($0 - wait) <= spent } == true, "due in \(due ?? .nan) s, not \(wait), give or take \(spent)", sourceLocation: sourceLocation)
    }

    /// Checks when every request so far was made.
    func expect(asks times: [Double], sourceLocation: SourceLocation = #_sourceLocation) {
        let matches = asks.count == times.count && zip(asks, times).allSatisfy { abs($0 - $1) <= spent }
        #expect(matches, "asked at \(asks), not \(times), give or take \(spent) s", sourceLocation: sourceLocation)
    }

    /// Goes to the next due time, as the engine's timer does, and looks.
    @discardableResult
    func lookWhenDue() async throws -> FlowValue? {
        now = try #require(sources.earliestDue)
        return try await look()
    }
}

/// Inside the network suite, so nothing else swaps the shared session at the same time.
extension WidgetNetworkTests {
    @MainActor
    @Suite("A web page that got no answer is asked for again sooner than its interval")
    struct PageRetryTests {
        @Test("After 30, 60 and 120 seconds, in between the regular reads, which keep their beat", arguments: [
            Reply.failure(.notConnectedToInternet), .failure(.cannotFindHost), .failure(.dnsLookupFailed), .failure(.cannotConnectToHost),
            .failure(.timedOut), .failure(.secureConnectionFailed), .failure(.serverCertificateUntrusted), .cutShort,
            // A connection cut by a sleep, and a proxy that can't be reached.
            .systemError(NSPOSIXErrorDomain, 53), .systemError(kCFErrorDomainCFNetwork as String, 310),
        ])
        fileprivate func backsOff(failure: Reply) async throws {
            let page = Page(every: 300)
            page.reply(failure)
            try await page.look()
            for _ in 0 ..< 6 {
                #expect(try await page.lookWhenDue() == FlowValue.none)
            }
            page.expect(asks: [0, 30, 90, 210, 300, 600, 900])
            #expect(page.requests == 7)
            page.reply(.text("42"))
            #expect(try await page.lookWhenDue() == .text("42"))
            page.expect(wait: 300)
            // A later failure starts over from 30 seconds, and the regular read after a retry that worked is where it was.
            page.reply(failure)
            try await page.lookWhenDue()
            page.expect(wait: 30)
            page.reply(.text("43"))
            #expect(try await page.lookWhenDue() == .text("43"))
            page.expect(wait: 270)
            page.expect(asks: [0, 30, 90, 210, 300, 600, 900, 1200, 1500, 1530])
        }

        @Test("No outage, however long, shows for longer than without retries, also on a Mac that sleeps", arguments: [30.0, 45, 60, 90, 300, 1800, 3600], [0.005, 2, 10])
        func neverLater(interval: Double, takes: Double) throws {
            let start = Date(timeIntervalSinceReferenceDate: 1000)
            // Asleep from 12 s on until one of these, so that what was due is made late: just before, in and after the 30 s
            // ahead of a regular read. The first doesn't sleep at all.
            let wakes = [0, 31, 59, interval - 31, interval - 29.9, interval - 29, interval - 1, interval + 1, interval + 20, 2 * interval - 1]
            for wake in wakes.map(start.addingTimeInterval) {
                let asleep = start.addingTimeInterval(12)
                func made(_ due: Date) -> Date { asleep < due && due < wake ? wake : due }
                // Without retries, and with them, while nothing answers.
                var plain = [start]
                while plain.count < 5 { plain.append(made(plain[plain.count - 1].addingTimeInterval(takes + interval))) }
                var pace = PagePace(), asks: [Date] = [], now = start
                while now < plain[4].addingTimeInterval(1) {
                    if pace.holds(at: now) {
                        now = made(pace.due(at: now))
                    } else {
                        pace.ask("page", now: now)
                        asks.append(now)
                        now = made(pace.end(at: now.addingTimeInterval(takes), answered: false, every: interval))
                    }
                }
                let woke = "awake at \(wake.timeIntervalSince(start)) s"
                // Every request there would have been is still made then, so the first after any outage is never later.
                for regular in plain {
                    #expect(asks.contains { (-0.01 ... 0.3).contains($0.timeIntervalSince(regular)) }, "at \(regular.timeIntervalSince(start)) s, \(woke)")
                }
                #expect(zip(asks.dropFirst(), asks).allSatisfy { $0.timeIntervalSince($1) > 29.999 }, "\(woke)")
                // A page that keeps failing settles at its interval after the first one.
                if wake == start { #expect(asks.count { $0 > plain[1].addingTimeInterval(1) } == 3) }
            }
        }

        @Test("A retry that is overdue is made at once, but not in the 30 seconds before a regular read", arguments: [
            (60, 45, [0, 60]), (300, 280, [0, 300]), (300, 200, [0, 200, 260, 300]),
        ] as [(Double, Double, [Double])])
        func overdue(interval: Double, wakes: Double, asks: [Double]) async throws {
            let page = Page(every: interval)
            page.reply(.failure(.notConnectedToInternet))
            try await page.look()
            page.now += wakes
            try await page.look()
            while page.asks.count < asks.count { try await page.lookWhenDue() }
            page.expect(asks: asks)
        }

        @Test("A retry is made only if it leaves the next regular read 30 seconds", arguments: [
            (30, [0, 30, 60, 90]), (40, [0, 40, 80, 120]), (60, [0, 30, 60, 120]), (90, [0, 30, 90, 180]),
        ] as [(Double, [Double])])
        func shortIntervals(interval: Double, asks: [Double]) async throws {
            let page = Page(every: interval)
            page.reply(.failure(.notConnectedToInternet))
            try await page.look()
            for _ in 0 ..< 3 { try await page.lookWhenDue() }
            page.expect(asks: asks)
        }

        @Test("An answer that isn't a value waits for the next regular read, so a server that asks for fewer requests gets no more", arguments: [
            Reply.status(404), .status(429), .status(500), .status(503), .text(String(repeating: "x", count: WidgetNetwork.sizeLimit + 1)),
            // What the system makes an error of although the server answered, or a rule here did, and what it can't name.
            .failure(.httpTooManyRedirects), .failure(.redirectToNonExistentLocation), .failure(.badServerResponse), .failure(.cannotParseResponse),
            .failure(.cannotDecodeRawData), .failure(.cannotDecodeContentData), .failure(.zeroByteResource), .failure(.dataLengthExceedsMaximum),
            .failure(.userAuthenticationRequired), .failure(.userCancelledAuthentication), .failure(.clientCertificateRequired),
            .failure(.clientCertificateRejected), .failure(.appTransportSecurityRequiresSecureConnection), .failure(.unknown),
            .systemError(kCFErrorDomainCFNetwork as String, 311),
        ])
        fileprivate func errorAnswers(answer: Reply) async throws {
            let page = Page(every: 300)
            page.reply(answer)
            #expect(try await page.look() == FlowValue.none)
            page.expect(wait: 300)
            // The same after a page that couldn't be reached: the answer ends the retries, and the regular read comes next.
            page.reply(.failure(.timedOut))
            try await page.lookWhenDue()
            try await page.lookWhenDue()
            page.expect(wait: 60)
            page.reply(answer)
            try await page.lookWhenDue()
            try await page.lookWhenDue()
            page.expect(asks: [0, 300, 330, 390, 600])
            page.expect(wait: 300)
        }

        @Test("Time that runs out after a redirect is an answer, as in a slow redirect loop, and a connection that drops after one isn't")
        func redirected() async throws {
            let page = Page(every: 300, timeout: 3)
            page.reply(.redirect(then: .text("42")))
            #expect(try await page.look() == .text("42"))
            page.reply(.redirect(then: .silence))
            #expect(try await page.lookWhenDue() == FlowValue.none)
            page.expect(wait: 300)
            page.reply(.redirect(then: .failure(.networkConnectionLost)))
            try await page.lookWhenDue()
            page.expect(wait: 30)
            // Each was sent on once.
            #expect(page.requests == 6)
        }

        @Test("An address that is never asked for isn't tried again sooner")
        func refusedAddress() async throws {
            let page = Page("http://example.com", every: 300)
            try await page.look()
            page.expect(wait: 300)
            #expect(page.requests == 0)
        }

        @Test("An interval edited during the wait sends nothing within 30 seconds, and doesn't put the retry off")
        func intervalEdit() async throws {
            let page = Page(every: 3600)
            page.reply(.failure(.notConnectedToInternet))
            try await page.look()
            let due = try #require(page.sources.earliestDue)
            for interval in [300.0, 30, 7200, 60, 3600] {
                page.now += 5
                page.edit(every: interval)
                try await page.look()
                #expect(abs(try #require(page.sources.earliestDue).timeIntervalSince(due)) < 0.001, "every \(interval) s")
            }
            #expect(page.requests == 1)
            // Further on, an interval that is already over brings the regular read 30 seconds after the last request.
            for _ in 0 ..< 3 { try await page.lookWhenDue() }
            page.expect(wait: 240)
            page.edit(every: 60)
            try await page.look()
            page.expect(wait: 30)
            page.edit(every: 3600)
            try await page.look()
            page.expect(wait: 240)
            #expect(page.requests == 4)
        }

        /// What drops a step, which leaves it due at once.
        enum Interruption: CaseIterable, Sendable { case switchOffAndOn, newAddress, itemsHiddenAndShown, widgetOffAndOn }

        /// What became of the last request before that.
        enum Last: CaseIterable, Sendable { case answered, unanswered, running }

        @Test("Nothing brings a second request within 30 seconds of the last", arguments: Interruption.allCases, Last.allCases)
        func floor(interruption: Interruption, last: Last) async throws {
            let page = Page(every: 3600)
            switch last {
            case .answered: page.reply(.text("42"))
            case .unanswered: page.reply(.failure(.notConnectedToInternet))
            case .running: page.reply(.silence)
            }
            if last == .running {
                #expect(page.sources.values(for: page.widget, now: page.now).isEmpty)
                for _ in 0 ..< 2000 where page.requests == 0 {
                    try await Task.sleep(for: .milliseconds(10))
                }
            } else {
                try await page.look()
            }
            let first = page.now
            page.now += 5
            let edited = interruption == .newAddress ? address + "/other" : address
            switch interruption {
            case .switchOffAndOn:
                page.turnSwitch(on: false)
                // One evaluation, as a change of the switch makes.
                #expect(page.sources.values(for: page.widget, now: page.now).isEmpty)
                page.turnSwitch(on: true)
            case .newAddress: page.edit(edited, every: 3600)
            case .itemsHiddenAndShown: page.sources.stopAll()
            case .widgetOffAndOn: page.sources.forget(widgetID: page.widget.id)
            }
            let shown = try await page.look()
            switch interruption {
            // The switch going off, and an address that is no longer the step's, leave nothing to show.
            case .switchOffAndOn, .newAddress: #expect(shown == nil)
            case .itemsHiddenAndShown, .widgetOffAndOn: #expect(shown == [.answered: .text("42"), .unanswered: FlowValue.none][last])
            }
            #expect(page.requests == 1)
            // The step waits for the 30 seconds alone, whatever its interval becomes meanwhile.
            page.edit(edited, every: 7200)
            page.now = first.addingTimeInterval(29.9)
            try await page.look()
            #expect(page.requests == 1)
            #expect(page.sources.earliestDue == first.addingTimeInterval(30))
            if last == .running { page.reply(.text("42")) }
            #expect(try await page.lookWhenDue() == (last == .unanswered ? FlowValue.none : .text("42")))
            #expect(page.requests == 2)
            // It starts over: its whole interval, or the first retry.
            page.expect(wait: last == .unanswered ? 30 : 7200)
        }

        @Test("A deleted widget's page is forgotten at the next request of another, once its 30 seconds are over")
        func pruned() async throws {
            let page = Page(every: 300)
            page.reply(.text("42"))
            try await page.look()
            page.sources.forget(widgetID: page.widget.id)
            page.widget = pageWidget(address, every: 30)
            page.now += 10
            try await page.look()
            #expect(page.sources.heldPageCount == 2)
            try await page.lookWhenDue()
            #expect(page.requests == 3)
            #expect(page.sources.heldPageCount == 1)
        }

        @Test("Another page's request leaves the first page's 30 seconds as they were")
        func twoPages() async throws {
            let page = Page(every: 300)
            page.reply(.text("42"))
            try await page.look()
            let first = page.widget
            page.now += 10
            page.widget = pageWidget(address, every: 300)
            try await page.look()
            #expect(page.requests == 2)
            page.sources.stopAll()
            page.widget = first
            page.now += 10
            #expect(try await page.look() == .text("42"))
            #expect(page.requests == 2)
            page.expect(wait: 10)
        }

        @Test("A clock set back doesn't hold a step until it catches up")
        func clockSetBack() async throws {
            let page = Page(every: 300)
            page.reply(.text("42"))
            try await page.look()
            page.sources.stopAll()
            page.now -= 3600
            try await page.look()
            #expect(page.requests == 2)
        }

        @Test("The switch going off stops a retry that waits: nothing is due and nothing is asked")
        func switchOff() async throws {
            let page = Page(every: 300)
            page.reply(.failure(.notConnectedToInternet))
            try await page.look()
            page.expect(wait: 30)
            page.turnSwitch(on: false)
            for later in [5.0, 25, 30, 3600] {
                page.now += later
                #expect(try await page.look() == nil)
                #expect(page.sources.earliestDue == nil)
            }
            #expect(page.requests == 1)
            page.turnSwitch(on: true)
            try await page.look()
            #expect(page.requests == 2)
        }

        @Test("A Mac that slept through the retry asks once when it wakes, not once for each it missed")
        func sleep() async throws {
            let page = Page(every: 300)
            page.reply(.failure(.notConnectedToInternet))
            try await page.look()
            page.now += 3600
            try await page.look()
            try await page.look()
            #expect(page.requests == 2)
            page.expect(wait: 60)
            page.reply(.text("42"))
            #expect(try await page.lookWhenDue() == .text("42"))
        }

        @Test("Weather keeps to its 30 minutes, also in a step that takes the id of a deleted page")
        func weather() async throws {
            let page = Page(every: 300)
            page.reply(.failure(.notConnectedToInternet))
            try await page.look()
            try await page.lookWhenDue()
            page.expect(asks: [0, 30])
            // It asks when it starts, as it always has, and a failure waits for the next half hour.
            page.now += 10
            page.widget.nodes[0].kind = .weather(WeatherSettings(place: WeatherPlace(latitude: "0", longitude: "0")))
            try await page.look()
            page.expect(wait: 1800)
            try await page.lookWhenDue()
            page.expect(wait: 1800)
            page.now += 10
            page.sources.stopAll()
            try await page.look()
            page.expect(asks: [0, 30, 40, 1840, 1850])
        }

        @Test("The engine sets its timer for the retry, and stops it when the switch's default is turned off")
        func engineFollows() async throws {
            let suite = "WidgetPageRetry-\(UUID().uuidString)"
            defer { UserDefaults().removePersistentDomain(forName: suite) }
            let host = try #require(UserDefaults(suiteName: suite))
            host.set(true, forKey: WidgetNetwork.accessKey)
            let original = WidgetNetwork.shared
            WidgetNetwork.replaceSharedSessionForTesting(fakeSession())
            defer { WidgetNetwork.replaceSharedSessionForTesting(original) }
            FakeNetwork.requests.withLock { $0 = 0 }
            FakeNetwork.reply.withLock { $0 = .failure(.notConnectedToInternet) }
            let store = MemoryLibrary()
            store.library = WidgetLibrary(widgets: [pageWidget(address, every: 300)])
            let sources = ExternalSources(networkSwitch: nil, hostSuite: suite)
            let engine = WidgetEngine(store: store, publisher: QuietPublisher(), readings: QuietReadings(), external: sources)
            let start = Date()
            engine.start()
            defer { engine.stop() }
            for _ in 0 ..< 2000 where !engine.isTimerRunning {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(engine.isTimerRunning)
            // 30 seconds after the request ended, which was between the start and now.
            let due = try #require(sources.earliestDue)
            #expect(due >= start.addingTimeInterval(30) && due <= Date().addingTimeInterval(30))
            host.set(false, forKey: WidgetNetwork.accessKey)
            for _ in 0 ..< 2000 where engine.isTimerRunning {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(!engine.isTimerRunning)
            #expect(sources.earliestDue == nil)
            #expect(FakeNetwork.requests.withLock { $0 } == 1)
        }
    }
}

extension ProgramTests {
    @MainActor
    @Suite("A script that fails isn't run again sooner, since it can have side effects")
    struct ScriptRetryTests {
        @Test("A program that fails, and one that is gone, wait out the whole interval", arguments: [true, false])
        func waitsItsInterval(exists: Bool) async throws {
            let folder = FileManager.default.temporaryDirectory.appending(path: "WidgetScriptRetry-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let script = folder.appending(path: "fails.sh")
            try Data("#!/bin/sh\nexit 1\n".utf8).write(to: script)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            var settings = ScriptSettings(intervalSeconds: 3600)
            settings.chooseProgram(script)
            try #require(settings.hasCurrentSelection)
            if !exists { try FileManager.default.removeItem(at: script) }
            let widget = WidgetDefinition(title: "S", nodes: [
                WidgetNode(id: "s", name: "Script", kind: .script(settings)),
                WidgetNode(id: "t", name: "T", kind: .text(TextSettings()), inputs: ["s"]),
            ])
            let sources = ExternalSources(networkSwitch: { true }, hostSuite: nil)
            defer { sources.stopAll() }
            let start = Date(timeIntervalSinceReferenceDate: 1000)
            _ = sources.values(for: widget, now: start)
            for _ in 0 ..< 2000 where sources.earliestDue == nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(try #require(sources.earliestDue).timeIntervalSince(start) >= 3600)
            _ = sources.values(for: widget, now: start.addingTimeInterval(3599))
            #expect(sources.startedReads == 1)
        }
    }
}

@MainActor
private final class QuietPublisher: WidgetItemPublishing {
    func apply(_: WidgetPresentation, for _: WidgetDefinition) { /* The test looks at the requests. */ }
    func remove(widget _: WidgetDefinition, permanently _: Bool) { /* Nothing to take down. */ }
}

@MainActor
private final class QuietReadings: ReadingsProviding {
    func read(needs _: SourceNeeds, now _: Date) -> SourceReadings { SourceReadings() }
    func stop() { /* Nothing is held. */ }
}

private final class MemoryLibrary: WidgetLibraryStoring {
    var library = WidgetLibrary()
    func load() -> WidgetLibrary { library }
    func save(_: WidgetLibrary) { /* Not kept. */ }
}
