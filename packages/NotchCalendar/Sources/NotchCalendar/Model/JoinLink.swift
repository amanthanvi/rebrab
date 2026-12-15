//
//  JoinLink.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation

// The check on a meeting link is Rebrab's own earlier code (the legacy tree, `CalendarJoinURL`, released by its
// owner under the Apache License and relicensed under GPL-3.0-only, ADR 0016 §6), made failable. The legacy code had no
// list of hosts: the list below is Atoll's, without BlueJeans (retired) and with three more (zoomgov.com,
// teams.live.com, gotomeet.me). Matching a host is exact or by subdomain, never by "contains": zoom.us.example.com is
// not Zoom.
//
// The extraction, `JoinLinkExtractor`, follows Atoll's `extractConferenceURL` and `extractURLFromText` in
// `DynamicIsland/Providers/CalendarServiceProviding.swift` (lines 300-351 at commit c0dbaee2fc): the event's URL first,
// then its location, then its notes, with the system's link detector over the text. Atoll is Copyright (C) 2024-2026
// Atoll Contributors (its file says it began in the boring.notch project) and GPL-3.0-or-later, which is compatible with
// Rebrab's GPL-3.0-only; it is credited in NOTICE. Nothing in this module comes from Calendr.
//
// Modified for Rebrab, 2026-11: a link is accepted by `CalendarJoinURL` (https only, a listed host matched whole or as a
// subdomain, a plain path of the right shape) instead of Atoll's `host.contains(...)`, and the text searched is capped at
// 64 KB and prefiltered before the link detector runs. 2026-12: an address written without a scheme is read as https
// whatever scheme the detector gives it.

/// A link Rebrab will open for a Join button: public https, no credentials, the default port, no hidden
/// control characters, and a host from the video-call list. Rebrab never fetches it; it only hands it to
/// `NSWorkspace.open`. Anything else is not a Join link and is never opened.
public struct CalendarJoinURL: Equatable, Hashable, Sendable {
    public let url: URL
    public let service: JoinService

    /// Nil unless `url` is a safe link to a host in the Join list.
    public init?(_ url: URL) {
        guard JoinLinkSafety.isSafe(url), let host = url.host(percentEncoded: false)?.lowercased(),
              let service = JoinService.service(forHost: host),
              service.allows(host: host, path: url.path(percentEncoded: false), encodedPath: url.path(percentEncoded: true))
        else { return nil }
        self.url = url
        self.service = service
    }
}

/// The video-call services a Join button is shown for.
public enum JoinService: String, CaseIterable, Sendable {
    case zoom
    case googleMeet
    case microsoftTeams
    case webex
    case goTo
    case whereby
    case jitsi
    case discord
    case faceTime

    /// The registrable domains of the service. A host matches when it is one of them or a subdomain of one.
    var domains: [String] {
        switch self {
        case .zoom: ["zoom.us", "zoomgov.com"]
        case .googleMeet: ["meet.google.com"]
        case .microsoftTeams: ["teams.microsoft.com", "teams.live.com"]
        case .webex: ["webex.com"]
        case .goTo: ["gotomeeting.com", "gotomeet.me"]
        case .whereby: ["whereby.com"]
        case .jitsi: ["meet.jit.si"]
        case .discord: ["discord.gg", "discord.com"]
        case .faceTime: ["facetime.apple.com"]
        }
    }

    /// The name on the Join button's help.
    public var displayName: String {
        switch self {
        case .zoom: "Zoom"
        case .googleMeet: "Google Meet"
        case .microsoftTeams: "Microsoft Teams"
        case .webex: "Webex"
        case .goTo: "GoTo"
        case .whereby: "Whereby"
        case .jitsi: "Jitsi Meet"
        case .discord: "Discord"
        case .faceTime: "FaceTime"
        }
    }

    /// The service whose domain the host is, or is a subdomain of. A lower-case host with no trailing dot.
    public static func service(forHost host: String) -> JoinService? {
        allCases.first { service in
            service.domains.contains { host == $0 || host.hasSuffix("." + $0) }
        }
    }

    /// Whether this service's link on `host` may have this path, and the path is plain: no empty, "." or ".." segment, no
    /// backslash, semicolon or encoded slash, which a server and this check could read differently. Most services' hosts only
    /// ever carry meeting links, so any plain path does. Three have their own shape, allowed by shape rather than by what is
    /// refused: Google Meet's link is a meeting code (or a `lookup` id), since `linkredirect` forwards to any address;
    /// discord.com is a whole website, of which only an event or a channel (the voice-link paths) is a call; and a discord.gg
    /// link is an invite code.
    func allows(host: String, path: String, encodedPath: String = "") -> Bool {
        // A bare host with no path, or only a slash, is a website, not a meeting.
        guard path.count > 1, JoinService.isPlain(path: path, encodedPath: encodedPath) else { return false }
        let segments = path.lowercased().split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        switch self {
        case .googleMeet:
            if segments.count == 1 { return Self.isMeetCode(segments[0]) }
            return segments.count == 2 && segments[0] == "lookup" && segments[1].allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        case .discord:
            if host == "discord.gg" || host.hasSuffix(".discord.gg") {
                return segments.count == 1 && segments[0].allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
            }
            return segments.count == 3 && ["events", "channels"].contains(segments[0])
                && segments[1...].allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }
        default:
            return true
        }
    }

    /// Google Meet's meeting code: three letters, four letters, three letters.
    private static func isMeetCode(_ segment: String) -> Bool {
        let parts = segment.split(separator: "-", omittingEmptySubsequences: false)
        return parts.count == 3 && parts.map(\.count) == [3, 4, 3] && parts.allSatisfy { $0.allSatisfy { $0.isASCII && $0.isLetter } }
    }

    /// Whether a path is plain: only ordinary segments, with at most a trailing slash.
    static func isPlain(path: String, encodedPath: String) -> Bool {
        let lowered = encodedPath.lowercased()
        guard !path.contains("\\"), !path.contains(";"), !lowered.contains("%2f"), !lowered.contains("%5c"), !lowered.contains("%3b")
        else { return false }
        let segments = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        // The first is the empty one before the leading slash; the last may be empty for a trailing slash.
        for (index, segment) in segments.enumerated() {
            if index == 0 { continue }
            if segment == "." || segment == ".." { return false }
            if segment.isEmpty, index != segments.count - 1 { return false }
        }
        return true
    }
}

/// Finds the Join link of an event, from the places a calendar app puts one.
public enum JoinLinkExtractor {
    /// The first Join link in the event's URL, then its location, then its notes.
    public static func link(url: URL?, location: String?, notes: String?) -> CalendarJoinURL? {
        if let url, let link = CalendarJoinURL(url) { return link }
        for text in [location, notes] {
            if let text, let link = link(inText: text) { return link }
        }
        return nil
    }

    /// The first link in the text that is a Join link. Only links the system's link detector finds are
    /// considered, and each is checked on its own: a bad one doesn't hide a good one after it.
    public static func link(inText text: String) -> CalendarJoinURL? {
        guard !text.isEmpty, text.utf8.count <= maximumTextBytes, mayHoldLink(text) else { return nil }
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let range = NSRange(text.startIndex..., in: text)
        for match in detector?.matches(in: text, options: [], range: range) ?? [] {
            guard let url = match.url, let source = Range(match.range, in: text) else { continue }
            if let link = link(detected: url, from: text[source]) { return link }
        }
        return nil
    }

    /// The Join link the detector found in source, the text it matched. The detector gives an address written without a
    /// scheme https on macOS 27.2, but http on 27.0; that address is read as https either way. A scheme the text spells
    /// out is kept, so an address written with http is still refused.
    static func link(detected url: URL, from source: Substring) -> CalendarJoinURL? {
        guard url.scheme?.lowercased() == "http", !spellsOutScheme(source),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return CalendarJoinURL(url) }
        components.scheme = "https"
        return components.url.flatMap(CalendarJoinURL.init)
    }

    /// Whether text begins with a scheme and "://", in any letter case.
    static func spellsOutScheme(_ text: Substring) -> Bool {
        text.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) != nil
    }

    /// A cheap test run before the (slow) link detector: a Join link names one of the listed hosts, so text that mentions none of
    /// them, in any letter case, has no Join link, and most notes are plain prose. The scheme isn't asked for: an address
    /// written without one is read as https (link(detected:from:)), and the check that follows refuses anything else.
    static func mayHoldLink(_ text: String) -> Bool {
        JoinService.allCases.contains { service in
            service.domains.contains { text.range(of: $0, options: .caseInsensitive) != nil }
        }
    }

    /// Notes can be long; past this much nothing is searched.
    static let maximumTextBytes = 64 * 1024
}

/// Whether a URL is safe to open from a calendar event: public https, nothing hidden in it.
enum JoinLinkSafety {
    static let maximumURLBytes = 2048

    static func isSafe(_ url: URL) -> Bool {
        let serialized = url.absoluteString
        guard serialized.utf8.count <= maximumURLBytes,
              !serialized.hasUnsafeURLText,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.user == nil,
              components.password == nil,
              components.port.map({ $0 == 443 }) ?? true,
              let rawHost = components.host
        else { return false }
        return isPublicHost(rawHost)
    }

    static func isPublicHost(_ rawHost: String) -> Bool {
        var host = rawHost.lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") {
            host.removeFirst()
            host.removeLast()
        }
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty, host.utf8.count <= 253, !host.hasUnsafeURLText, !host.contains("%") else { return false }
        if let octets = parseIPv4(host) { return isPublicIPv4(octets) }
        if host.allSatisfy({ $0.isNumber || $0 == "." }) { return false }
        var address = in6_addr()
        if inet_pton(AF_INET6, host, &address) == 1 {
            return isPublicIPv6(withUnsafeBytes(of: address) { Array($0) })
        }
        if host.contains(":") { return false }
        let localSuffixes = [
            "localhost", ".localhost", ".local", ".internal", ".lan", ".home", ".home.arpa", ".localdomain",
            ".invalid", ".test", ".example",
        ]
        guard !localSuffixes.contains(where: { host == $0 || host.hasSuffix($0) }) else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        if labels.allSatisfy(isLegacyNumericHostLabel) { return false }
        guard labels.count >= 2 else { return false }
        return labels.allSatisfy { label in
            !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-"
                && label.utf8.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D }
        }
    }

    private static func isLegacyNumericHostLabel(_ label: Substring) -> Bool {
        if label.hasPrefix("0x") || label.hasPrefix("0X") {
            let digits = label.dropFirst(2)
            return !digits.isEmpty && digits.allSatisfy(\.isHexDigit)
        }
        return !label.isEmpty && label.allSatisfy(\.isNumber)
    }

    private static func parseIPv4(_ host: String) -> [UInt8]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var result: [UInt8] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 3, part.count == 1 || part.first != "0", part.allSatisfy(\.isNumber),
                  let value = UInt8(part)
            else { return nil }
            result.append(value)
        }
        return result
    }

    private static func isPublicIPv4(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 4 else { return false }
        let first = bytes[0], second = bytes[1]
        if first == 0 || first == 10 || first == 127 || first >= 224 { return false }
        if first == 100, (64 ... 127).contains(second) { return false }
        if first == 169, second == 254 { return false }
        if first == 172, (16 ... 31).contains(second) { return false }
        if first == 192, second == 168 { return false }
        if first == 192, second == 0 { return false }
        if first == 198, second == 18 || second == 19 { return false }
        if first == 198, second == 51, bytes[2] == 100 { return false }
        if first == 203, second == 0, bytes[2] == 113 { return false }
        return true
    }

    private static func isPublicIPv6(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 16 else { return false }
        if bytes.allSatisfy({ $0 == 0 }) { return false }
        if bytes.dropLast().allSatisfy({ $0 == 0 }), bytes.last == 1 { return false }
        if bytes[0] == 0xFF { return false }
        if (bytes[0] & 0xFE) == 0xFC { return false }
        if bytes[0] == 0xFE, (bytes[1] & 0xC0) == 0x80 || (bytes[1] & 0xC0) == 0xC0 { return false }
        if bytes[0] == 0x20, bytes[1] == 0x01, bytes[2] == 0x0D, bytes[3] == 0xB8 { return false }
        if bytes.prefix(10).allSatisfy({ $0 == 0 }), bytes[10] == 0xFF, bytes[11] == 0xFF {
            return isPublicIPv4(Array(bytes.suffix(4)))
        }
        if bytes.prefix(12).allSatisfy({ $0 == 0 }) { return isPublicIPv4(Array(bytes.suffix(4))) }
        // The NAT64 prefix carries an IPv4 address too.
        if bytes[0] == 0x00, bytes[1] == 0x64, bytes[2] == 0xFF, bytes[3] == 0x9B, bytes[4 ..< 12].allSatisfy({ $0 == 0 }) {
            return isPublicIPv4(Array(bytes.suffix(4)))
        }
        return true
    }
}

extension String {
    /// Whether the text holds a control character, now or after being percent-decoded (up to eight times), which would
    /// hide a line break or a path in a link.
    var hasUnsafeURLText: Bool {
        var candidate = self
        for _ in 0 ..< 8 {
            if candidate.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) { return true }
            guard candidate.contains("%") else { return false }
            guard let decoded = candidate.removingPercentEncoding else { return true }
            if decoded == candidate { return false }
            candidate = decoded
        }
        return true
    }
}
