//
//  WidgetNetwork.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation
import Synchronization

/// The one way a widget reaches the network: Web page and Weather. It makes no request at all unless
/// the web request switch for widgets is on, and the switch is read again for every request and for every
/// redirect. It is listed in docs/NETWORK.md.
enum WidgetNetwork {
    /// The switch lives in Rebrab's own settings, not the module's, so a widget can't turn it on. The host's
    /// Privacy and Widgets panes write this name and the module reads it; a test pins it on both sides.
    static let accessKey = "WidgetsNetworkAccess"
    static let sizeLimit = 64 * 1024
    static let timeout: TimeInterval = 10
    static let lineLimit = 200

    enum Refusal: Error, Equatable {
        case switchOff
        case notHTTPS
        case noHost
        /// The address has a user name or password in it.
        case credentials
        /// The address is this Mac itself (localhost, 127/8, ::1, 0.0.0.0, ::) or link-local (169.254/16, fe80::/10).
        /// An address on your own network is allowed: you typed it.
        case thisMac
    }

    /// Whether a request to the address may go out now: the switch is on, and the address is https with a
    /// host, no user name or password, and not this Mac itself.
    static func check(_ address: String, switchOn: Bool) -> Result<URL, Refusal> {
        guard switchOn else { return .failure(.switchOff) }
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https"
        else { return .failure(.notHTTPS) }
        guard let host = url.host(percentEncoded: false), !host.isEmpty else { return .failure(.noHost) }
        guard url.user == nil, url.password == nil else { return .failure(.credentials) }
        guard !isThisMac(host: host) else { return .failure(.thisMac) }
        return .success(url)
    }

    /// Whether a host names this Mac or a link-local address. Numeric spellings (`127.1`, `0x7f000001`,
    /// `[::ffff:127.0.0.1]`) are read as numbers. A name that only resolves to one of them can't be told
    /// without asking DNS, and isn't caught.
    static func isThisMac(host rawHost: String) -> Bool {
        let host = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
        if host == "localhost" || host.hasSuffix(".localhost") { return true }
        // A zone (fe80::1%en0) names an interface on this Mac, whatever the address before it.
        if host.contains("%") { return true }
        var v4 = in_addr()
        if inet_aton(host, &v4) != 0 {
            return isThisMac(v4: UInt32(bigEndian: v4.s_addr))
        }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, host, &v6) == 1 else { return false }
        let bytes = withUnsafeBytes(of: &v6) { Array($0) }
        if bytes.dropLast().allSatisfy({ $0 == 0 }), bytes[15] <= 1 { return true }
        if bytes[0] == 0xFE, bytes[1] & 0xC0 == 0x80 { return true }
        // An IPv4 address written as IPv6 is judged as that address.
        let embedded = UInt32(bytes[12]) << 24 | UInt32(bytes[13]) << 16 | UInt32(bytes[14]) << 8 | UInt32(bytes[15])
        if bytes[0 ..< 10].allSatisfy({ $0 == 0 }), bytes[10] == 0xFF, bytes[11] == 0xFF { return isThisMac(v4: embedded) }
        // The old IPv4-compatible form (::a.b.c.d) and the NAT64 prefix (64:ff9b::/96) carry an IPv4 address the same way.
        if bytes[0 ..< 12].allSatisfy({ $0 == 0 }) { return isThisMac(v4: embedded) }
        if bytes[0 ..< 4] == [0x00, 0x64, 0xFF, 0x9B], bytes[4 ..< 12].allSatisfy({ $0 == 0 }) { return isThisMac(v4: embedded) }
        return false
    }

    private static func isThisMac(v4 address: UInt32) -> Bool {
        let first = address >> 24
        return first == 127 || first == 0 || (address >> 16) == 0xA9FE
    }

    /// The first line of the answer as the widget's value: text, trimmed and cut short.
    static func value(from data: Data) -> FlowValue {
        FileContentsReader.line(from: data)
    }

    /// The one session every request goes through, with no cookies, cache or credentials kept, none shared
    /// with anything else. Made once, so a request leaves nothing behind.
    nonisolated(unsafe) private(set) static var shared = makeSession()

    /// Swaps the shared session for one that goes nowhere, for the test that sends a request through it.
    static func replaceSharedSessionForTesting(_ session: URLSession) { shared = session }

    /// How many sessions have been made, for the test that checks a fetch makes none.
    nonisolated(unsafe) static var sessionsMade = 0

    static func makeSession() -> URLSession {
        sessionsMade += 1
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }

    static let userAgent = "Rebrab"

    enum Format: String, Sendable {
        case firstLine, weather
    }

    /// The errors that mean no answer came, so that asking again soon can help: the network, the name, the connection or its
    /// encryption failed, or the time ran out. A certificate that isn't trusted is one: a Wi-Fi sign-in page gives that, and
    /// no request was sent.
    private static let noAnswer: Set<URLError.Code> = [
        .notConnectedToInternet, .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost, .networkConnectionLost, .timedOut, .secureConnectionFailed,
        .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
    ]

    /// Any error not known to be one of those is taken as an answer: the server's (a redirect loop, a body that can't be
    /// decoded, a sign-in) or a rule's here. Asking again soon would only repeat it.
    static func gotNoAnswer(_ error: any Error) -> Bool {
        if let error = error as? URLError { return noAnswer.contains(error.code) }
        let error = error as NSError
        // The system also reports a failed connection by its own code, and a proxy that can't be reached or that answers
        // CONNECT with an error. Either way the page itself wasn't reached.
        return error.domain == NSPOSIXErrorDomain
            || (error.domain == kCFErrorDomainCFNetwork as String && error.code == Int(CFNetworkErrors.cfErrorHTTPSProxyConnectionFailure.rawValue))
    }

    /// Fetches the address and returns its first line or current weather. The switch is read again here, at the last moment, and
    /// for every redirect. Nil when it is off, refused, too big, or not a plain success. Throws when no whole answer came. An
    /// error status is an answer: the network works, and a server that says 429 or 503 is asking for fewer requests.
    static func fetch(
        _ address: String,
        switchOn: @escaping @Sendable () -> Bool,
        session: URLSession? = nil,
        format: Format = .firstLine
    ) async throws -> FlowValue? {
        guard case let .success(url) = check(address, switchOn: switchOn()) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue(format == .weather ? "application/json" : "text/plain, */*;q=0.1", forHTTPHeaderField: "Accept")
        // What the request says about the sender is this, and nothing else of ours: not the system's networking
        // identity, not a version, not the name of the Mac.
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let redirects = RedirectCheck(origin: url, switchOn: switchOn)
        do {
            let (bytes, response) = try await (session ?? shared).bytes(for: request, delegate: redirects)
            guard (response as? HTTPURLResponse).map({ (200 ... 299).contains($0.statusCode) }) == true,
                  response.expectedContentLength <= Int64(sizeLimit)
            else { return nil }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > sizeLimit { return nil }
            }
            guard !Task.isCancelled else { return nil }
            if format == .weather {
                guard switchOn() else { return nil }
                return WeatherReading.decode(data).map(FlowValue.weather)
            }
            return value(from: data)
        } catch {
            // The time limit covers the whole fetch, so a slow redirect loop reaches it before the system's limit on
            // redirects. The server did answer.
            let ranOutRedirecting = (error as? URLError)?.code == .timedOut && redirects.hasFollowed
            if gotNoAnswer(error), !ranOutRedirecting { throw error }
            return nil
        }
    }

    /// Decides each redirect of one request: it is followed only to an https address on the same host and port,
    /// with no user name or password, that isn't this Mac, and only while the switch is still on. Any other is
    /// the end of the request.
    final class RedirectCheck: NSObject, URLSessionTaskDelegate, Sendable {
        private let origin: URL
        private let switchOn: @Sendable () -> Bool
        private let followed = Atomic(false)

        /// Whether the server sent the request on at least once.
        var hasFollowed: Bool { followed.load(ordering: .acquiring) }

        init(origin: URL, switchOn: @escaping @Sendable () -> Bool) {
            self.origin = origin
            self.switchOn = switchOn
        }

        // The completion-handler form: Swift 6.4.2 crashes emitting the async form's thunk.
        func urlSession(
            _: URLSession,
            task _: URLSessionTask,
            willPerformHTTPRedirection _: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            let follows = follows(request.url)
            if follows { followed.store(true, ordering: .releasing) }
            completionHandler(follows ? request : nil)
        }

        func follows(_ url: URL?) -> Bool {
            Self.follows(url, from: origin, switchOn: switchOn())
        }

        static func follows(_ url: URL?, from original: URL?, switchOn: Bool = true) -> Bool {
            guard switchOn, let url, let original, url.scheme?.lowercased() == "https",
                  let host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty,
                  url.user == nil, url.password == nil, !isThisMac(host: host)
            else { return false }
            return host == original.host(percentEncoded: false)?.lowercased() && port(of: url) == port(of: original)
        }

        private static func port(of url: URL) -> Int {
            url.port ?? 443
        }
    }
}
