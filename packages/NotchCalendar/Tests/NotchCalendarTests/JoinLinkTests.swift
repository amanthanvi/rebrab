//
//  JoinLinkTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import NotchCalendar
import Testing

@Suite("Join links: only safe https links to a video-call host are ever offered")
struct JoinLinkTests {
    private func url(_ text: String) throws -> URL {
        try #require(URL(string: text))
    }

    @Test("A link to a service on the Join list is accepted, with the service it names", arguments: [
        ("https://zoom.us/j/123456789?pwd=abc", JoinService.zoom),
        ("https://us02web.zoom.us/j/123456789", .zoom),
        ("https://rebrab.zoomgov.com/j/1", .zoom),
        ("https://meet.google.com/abc-defg-hij", .googleMeet),
        ("https://teams.microsoft.com/l/meetup-join/19%3ameeting", .microsoftTeams),
        ("https://teams.live.com/meet/9876", .microsoftTeams),
        ("https://acme.webex.com/meet/someone", .webex),
        ("https://global.gotomeeting.com/join/123", .goTo),
        ("https://whereby.com/room", .whereby),
        ("https://meet.jit.si/Room", .jitsi),
        ("https://discord.gg/abcdef", .discord),
        ("https://discord.com/events/123/456", .discord),
        ("https://discord.com/channels/123/456", .discord),
        ("https://facetime.apple.com/join#v=1&p=x", .faceTime),
        ("https://ZOOM.US/j/1", .zoom),
        ("https://zoom.us:443/j/1", .zoom),
    ])
    func accepted(text: String, service: JoinService) throws {
        let link = try #require(CalendarJoinURL(try url(text)))
        #expect(link.service == service)
    }

    @Test("A look-alike host, another scheme, credentials, a port, a private address or a hidden character is refused", arguments: [
        // Not https, or a scheme that opens an app.
        "http://zoom.us/j/1", "zoommtg://zoom.us/join?confno=1", "msteams://teams.microsoft.com/l/meetup-join/1", "ftp://zoom.us/j/1",
        "file:///Applications/Zoom.app", "javascript:alert(1)", "tel:+15551234567",
        // A host that only contains, starts with or ends in a service's name.
        "https://zoom.us.example.com/j/1", "https://notzoom.us/j/1", "https://zoom.us.evil.test/j/1", "https://evilzoom.us/j/1",
        "https://meet.google.com.attacker.example/abc", "https://example.com/zoom.us/j/1", "https://zoom-us.com/j/1",
        "https://teams.microsoft.com.evil.net/l/x", "https://xn--zoom-8cd.us/j/1",
        // Credentials, ports, hidden characters.
        "https://user:secret@zoom.us/j/1", "https://zoom.us@evil.example.com/j/1", "https://zoom.us:8443/j/1",
        "https://zoom.us/j/%0Ajoin", "https://zoom.us/%250Ajoin", "https://zoom.us/j/1\u{0}",
        // Addresses, not names.
        "https://127.0.0.1/join", "https://10.1.2.3/join", "https://192.168.1.1/join", "https://[::1]/join", "https://localhost/join",
        // A service the list doesn't have, or no longer has (BlueJeans was retired).
        "https://meet.example.com/join", "https://example.com/", "https://bluejeans.com/123/456",
        // A host that is a whole website or an open redirect: only its call paths count.
        "https://discord.com/", "https://discord.com/login", "https://discord.com/download", "https://discord.gg/",
        "https://meet.google.com/linkredirect?dest=https%3A%2F%2Fevil.example.com", "https://meet.google.com/linkredirect",
        "https://meet.google.com/LinkRedirect/x",
        // A path a server and this check could read differently: dot segments, empty segments, encoded slashes, semicolons.
        "https://meet.google.com/./linkredirect", "https://meet.google.com//linkredirect", "https://meet.google.com/x/../linkredirect",
        "https://meet.google.com/%2e%2e/linkredirect", "https://meet.google.com/abc-defg-hij/../linkredirect",
        "https://meet.google.com/linkredirect;x", "https://meet.google.com/abc-defg-hij%2f..%2flinkredirect",
        "https://meet.google.com/abc-defg-hij\\..\\linkredirect", "https://meet.google.com/abc-defg-hij;jsessionid=1",
        "https://discord.com/channels/1/2/../../login", "https://discord.com/channels/abc/def", "https://discord.com/events/1",
        "https://zoom.us/j/../../x", "https://zoom.us//j/1",
        // Not a meeting code.
        "https://meet.google.com/", "https://meet.google.com/abc", "https://meet.google.com/abcd-efgh-ijk",
    ])
    func refused(text: String) {
        #expect(URL(string: text).flatMap(CalendarJoinURL.init) == nil)
    }

    @Test("Hosts matched by subdomain are matched by whole labels")
    func wholeLabels() {
        #expect(JoinService.service(forHost: "zoom.us") == .zoom)
        #expect(JoinService.service(forHost: "a.b.zoom.us") == .zoom)
        #expect(JoinService.service(forHost: "xzoom.us") == nil)
        #expect(JoinService.service(forHost: "zoom.us.") == nil)
        #expect(JoinService.service(forHost: "zoom.usa") == nil)
        #expect(JoinService.service(forHost: "meet.google.com") == .googleMeet)
        #expect(JoinService.service(forHost: "google.com") == nil)
        #expect(JoinService.service(forHost: "docs.google.com") == nil)
    }

    @Test("The safety check from the earlier tree still refuses what it did", arguments: [
        "https://localhost/join", "https://calendar.local/join", "https://127.0.0.1/join", "https://0x7f.0x0.0x0.0x1/join",
        "https://0x7f.1/join", "https://10.1.2.3/join", "https://172.16.0.1/join", "https://192.168.1.1/join",
        "https://169.254.1.1/join", "https://[::1]/join", "https://[fc00::1]/join", "https://meet.example.com/%0Ajoin",
        "https://meet.example.com/%250Ajoin", "https://[64:ff9b::7f00:1]/join", "https://[::ffff:10.0.0.1]/join",
    ])
    func safety(text: String) throws {
        #expect(!JoinLinkSafety.isSafe(try url(text)))
    }

    @Test("A public https link on the default port is safe")
    func publicHostIsSafe() throws {
        #expect(JoinLinkSafety.isSafe(try url("https://meet.example.com:443/join?token=opaque")))
        #expect(!JoinLinkSafety.isSafe(try url("https://meet.example.com:8443/join")))
        #expect(!JoinLinkSafety.isSafe(try url("https://user:secret@meet.example.com/join")))
        #expect(!JoinLinkSafety.isSafe(try url("http://meet.example.com/join")))
    }

    @Test("A link longer than 2 KiB is refused")
    func tooLong() throws {
        let long = "https://zoom.us/j/1?x=" + String(repeating: "a", count: 2100)
        #expect(CalendarJoinURL(try url(long)) == nil)
    }

    // MARK: Extraction

    @Test("The event's URL comes first, then the location, then the notes")
    func order() throws {
        let urlField = try url("https://zoom.us/j/1")
        let fromURL = JoinLinkExtractor.link(url: urlField, location: "https://meet.google.com/aaa-bbbb-ccc", notes: "https://webex.com/x")
        #expect(fromURL?.url == urlField)
        let fromLocation = JoinLinkExtractor.link(url: nil, location: "Room 4 or https://meet.google.com/aaa-bbbb-ccc", notes: "https://zoom.us/j/9")
        #expect(fromLocation?.service == .googleMeet)
        let fromNotes = JoinLinkExtractor.link(url: nil, location: "Room 4", notes: "Agenda attached.\nJoin: https://zoom.us/j/555?pwd=x\nThanks")
        #expect(fromNotes?.service == .zoom)
        // An event URL that isn't a Join link doesn't stop the search.
        let page = try url("https://example.com/event/1")
        #expect(JoinLinkExtractor.link(url: page, location: nil, notes: "https://meet.jit.si/Room")?.service == .jitsi)
        #expect(JoinLinkExtractor.link(url: nil, location: nil, notes: nil) == nil)
    }

    @Test("A bad link in the text doesn't hide a good one after it, and only https links count")
    func textScanning() {
        let text = "First http://zoom.us/j/1 then https://zoom.us.evil.example.com/j/2 then https://teams.microsoft.com/l/meetup-join/xyz ok"
        #expect(JoinLinkExtractor.link(inText: text)?.service == .microsoftTeams)
        #expect(JoinLinkExtractor.link(inText: "zoommtg://zoom.us/join?confno=1") == nil)
        #expect(JoinLinkExtractor.link(inText: "no links here") == nil)
        #expect(JoinLinkExtractor.link(inText: "") == nil)
        #expect(JoinLinkExtractor.link(inText: "Join: HTTPS://ZOOM.US/j/1")?.service == .zoom, "the scheme in any letter case")
        #expect(JoinLinkExtractor.link(inText: String(repeating: "x ", count: 40_000) + "https://zoom.us/j/1") == nil, "notes past the limit aren't searched")
    }

    @Test("Text that names none of the listed hosts is skipped before the link detector runs; any that does isn't, with or without a scheme")
    func prefilter() {
        #expect(!JoinLinkExtractor.mayHoldLink("Weekly sync, room 4, bring the notes"))
        #expect(!JoinLinkExtractor.mayHoldLink("see https://example.com/page and http://example.org"))
        #expect(JoinLinkExtractor.mayHoldLink("see https://zoom.us/j/1"))
        #expect(JoinLinkExtractor.mayHoldLink("SEE HTTPS://ZOOM.US/j/1"))
        #expect(JoinLinkExtractor.mayHoldLink("meet.google.com/abc-defg-hij"), "no scheme")
    }

    @Test("A scheme-less Meet or Zoom address is a Join link outright: the system's link detector gives it https")
    func schemeLess() {
        let meet = JoinLinkExtractor.link(inText: "meet.google.com/abc-defg-hij")
        #expect(meet?.service == .googleMeet, "the detector gave \(Self.detected("meet.google.com/abc-defg-hij"))")
        #expect(meet?.url.scheme == "https")
        #expect(
            JoinLinkExtractor.link(inText: "Call: zoom.us/j/123456789")?.service == .zoom,
            "the detector gave \(Self.detected("Call: zoom.us/j/123456789"))"
        )
        #expect(JoinLinkExtractor.link(url: nil, location: "meet.google.com/abc-defg-hij", notes: nil)?.service == .googleMeet)
    }

    @Test("An address written without a scheme is read as https, whatever scheme the detector gives it")
    func schemeLessIsHTTPS() throws {
        let meet = JoinLinkExtractor.link(detected: try #require(URL(string: "http://meet.google.com/abc-defg-hij")), from: "meet.google.com/abc-defg-hij")
        #expect(meet?.url.absoluteString == "https://meet.google.com/abc-defg-hij", "macOS 27.0's detector gives http")
        #expect(meet?.service == .googleMeet)
        let zoom = JoinLinkExtractor.link(detected: try #require(URL(string: "http://zoom.us/j/123456789")), from: "zoom.us/j/123456789")
        #expect(zoom?.url.absoluteString == "https://zoom.us/j/123456789")
        let https = try #require(URL(string: "https://meet.google.com/abc-defg-hij"))
        #expect(JoinLinkExtractor.link(detected: https, from: "meet.google.com/abc-defg-hij")?.url == https, "macOS 27.2's gives https")
    }

    @Test("An address written with http is refused; one written with https is kept as written")
    func spelledOutScheme() throws {
        let http = try #require(URL(string: "http://meet.google.com/abc-defg-hij"))
        #expect(JoinLinkExtractor.link(detected: http, from: "http://meet.google.com/abc-defg-hij") == nil)
        #expect(JoinLinkExtractor.link(detected: http, from: "HTTP://meet.google.com/abc-defg-hij") == nil)
        #expect(JoinLinkExtractor.link(inText: "Join: http://meet.google.com/abc-defg-hij") == nil)
        let https = "https://meet.google.com/abc-defg-hij"
        #expect(JoinLinkExtractor.link(detected: try #require(URL(string: https)), from: Substring(https))?.url.absoluteString == https)
        #expect(JoinLinkExtractor.link(inText: "Join: \(https)")?.url.absoluteString == https)
    }

    @Test("Read as https, an address still passes every other check: a host off the list, or a port, is refused")
    func schemeLessStillChecked() throws {
        for (detected, source) in [
            ("http://example.org/j/123", "example.org/j/123"),
            ("http://zoom.us.attacker.com/j/1", "zoom.us.attacker.com/j/1"),
            ("http://zoom.us:80/j/1", "zoom.us:80/j/1"),
            ("http://zoom.us", "zoom.us"),
        ] {
            #expect(JoinLinkExtractor.link(detected: try #require(URL(string: detected)), from: Substring(source)) == nil, "\(source)")
        }
    }

    /// The links the system's link detector finds in text, for a failure's message: what it gives a scheme-less address
    /// differs between macOS releases.
    static func detected(_ text: String) -> [String] {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let matches = detector?.matches(in: text, options: [], range: NSRange(text.startIndex..., in: text)) ?? []
        return matches.map { $0.url?.absoluteString ?? "no URL" }
    }

    @Test("A bare host with no path is a website, not a meeting")
    func bareHost() {
        for text in ["https://zoom.us", "https://zoom.us/", "https://teams.microsoft.com", "https://whereby.com/", "https://meet.jit.si"] {
            #expect(URL(string: text).flatMap(CalendarJoinURL.init) == nil, "\(text)")
        }
    }
}
