//
//  ArtworkRoute.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import NotchNowPlaying

/// Now Playing's request shapes. The network gate checks consent separately for each hop.
nonisolated enum ArtworkRoute {
    static func imageURL(group: UUID, size: Int) -> URL? {
        guard size == 250 || size == 500 else { return nil }
        return URL(string: "https://coverartarchive.org/release-group/\(group.uuidString.lowercased())/front-\(size)")
    }

    /// Rebuild even an allowed redirect so that none of the proposed headers follow it.
    static func request(for url: URL) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpShouldHandleCookies = false
        request.allHTTPHeaderFields = headers(for: url)
        return request
    }

    private static func headers(for url: URL) -> [String: String] {
        let search = url.host(percentEncoded: true)?.lowercased() == "musicbrainz.org"
        return [
            "User-Agent": "Rebrab/\(Bundle.main.versionString ?? "1.2.0") ( https://github.com/amanthanvi/rebrab )",
            "Accept": search ? "application/json" : "image/jpeg",
            "Accept-Language": "en",
        ]
    }

    /// Reserve the whole domain, including DNS names written with a trailing root dot.
    static func isArchiveHost(_ host: String) -> Bool {
        var name = (host.removingPercentEncoding ?? host).lowercased()
        if name.hasSuffix(".") { name.removeLast() }
        return name == "archive.org" || name.hasSuffix(".archive.org")
    }

    static func acceptsOrigin(_ request: URLRequest) -> Bool {
        guard isEmptyGet(request), let url = request.url else { return false }
        let expected = headers(for: url)
        guard request.allHTTPHeaderFields?.count == expected.count,
              expected.allSatisfy({ request.value(forHTTPHeaderField: $0.key) == $0.value })
        else { return false }
        if case .cover = ImageHop(url) { return true }
        return AlbumQuery.acceptsSearch(url)
    }

    /// Use the task's previous response URL so simultaneous chains cannot affect one another.
    static func allowsRedirect(from previous: URL?, to request: URLRequest) -> Bool {
        guard isEmptyGet(request) else { return false }
        switch (ImageHop(previous), ImageHop(request.url)) {
        case let (.cover(size), .download(_, thumb)):
            // The Cover Art Archive selects a release within the group. Its ID can differ.
            return size == thumb
        case let (.download(item, _), .storage(path)):
            return item == path
        default:
            return false
        }
    }

    private static func isEmptyGet(_ request: URLRequest) -> Bool {
        request.httpMethod == "GET" && request.httpBody == nil && request.httpBodyStream == nil
    }

    private enum ImageHop {
        case cover(size: Substring)
        case download(item: Substring, size: Substring)
        case storage(item: Substring)

        init?(_ url: URL?) {
            // Match the complete wire form. Even empty credentials, query, fragment or port,
            // and percent escapes anywhere in the URL, must fail.
            guard let url, let host = url.host(percentEncoded: true)?.lowercased(),
                  let parts = url.absoluteString.wholeMatch(of: #/(?i:https)://[A-Za-z0-9.]+(?::443)?(/[a-z0-9/._-]+)/#)
            else { return nil }
            let path = parts.1
            if host == "coverartarchive.org",
               let cover = path.wholeMatch(of: #//release-group/([a-f0-9-]{36})/front-(250|500)/#),
               UUID(uuidString: String(cover.1)) != nil
            {
                self = .cover(size: cover.2)
            } else if host == "archive.org",
                      let file = path.wholeMatch(of: #//download/(mbid-([a-f0-9-]{36})/mbid-\2-[0-9]+_thumb(250|500)\.jpg)/#),
                      UUID(uuidString: String(file.2)) != nil
            {
                self = .download(item: file.1, size: file.3)
            } else if host.wholeMatch(of: /(?:ia[0-9]+\.us|dn[0-9]+\.ca)\.archive\.org/) != nil,
                      let storage = path.wholeMatch(of: #//[0-9]+/items/(.+)/#)
            {
                self = .storage(item: storage.1)
            } else {
                return nil
            }
        }
    }
}
