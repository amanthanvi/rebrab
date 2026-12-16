//
//  ArtworkClient.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ImageIO
import NotchNowPlaying

/// The catalogue has no authenticated identity and does not see the player name or song title.
@MainActor
struct ArtworkClient {
    typealias Permit = NotchNetworkAccess.ArtworkPermit
    typealias Fetch = @MainActor (_ permit: Permit) async throws -> (Data, URLResponse)
    typealias Wait = @Sendable (Duration) async throws -> Void

    let budget: ArtworkBudget
    let fetch: Fetch
    var now: @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var wait: Wait = { try await Task.sleep(for: $0) }

    static func live(budget: ArtworkBudget, store: UserDefaults, module: NotchModuleAccess) -> Self {
        Self(budget: budget) { permit in
            let gate = NotchNetworkAccess.gate(
                for: ArtworkConsent.module, hosts: NowPlayingModule.networkHosts, store: store, access: module, artwork: permit
            )
            return try await gate.data(ArtworkRoute.request(for: permit.origin))
        }
    }

    /// All hops share one deadline. A storage server can be missing the small thumbnail even
    /// though the cover exists. Only in that case is one larger thumbnail requested.
    func cover(
        for query: AlbumQuery,
        player: String,
        lease: NotchModuleAccess,
        onSearch: @MainActor () -> Void,
        allowed: @MainActor () -> Bool
    ) async throws -> Data? {
        guard let delay = budget.waitForSearch(at: now()) else { throw Failure.budget }
        if delay > 0 { try await wait(.seconds(delay)) }
        try Task.checkCancellation()
        guard allowed(), budget.beginSearch(at: now()) else { throw Failure.budget }
        onSearch()
        let (body, response) = try await get(query.searchURL, player, lease)
        guard response.statusCode == 200, response.mimeType == "application/json",
              body.count <= 512 * 1024 else { throw Failure.invalid }
        let group = await Task.detached(priority: .utility) { query.match(body) }.value
        guard let group else { return nil }
        for size in [250, 500] {
            try Task.checkCancellation()
            guard allowed(), let url = ArtworkRoute.imageURL(group: group, size: size), budget.beginImage(at: now()) else {
                throw Failure.budget
            }
            let (data, http) = try await get(url, player, lease)
            if http.statusCode == 404 {
                guard size == 250, let host = http.url?.host, ArtworkRoute.isArchiveHost(host) else { return nil }
                continue
            }
            guard http.statusCode == 200, http.mimeType == "image/jpeg", data.count <= 256 * 1024 else { throw Failure.invalid }
            return data
        }
        return nil
    }

    private func get(_ url: URL, _ player: String, _ lease: NotchModuleAccess) async throws -> (Data, HTTPURLResponse) {
        let permit = Permit(player: player, origin: url, current: { lease.isActive && ArtworkConsent.unlocked() })
        let (data, response) = try await fetch(permit)
        guard let http = response as? HTTPURLResponse else { throw Failure.invalid }
        if budget.rateLimited(http, now: now()) { throw Failure.budget }
        try Task.checkCancellation()
        return (data, http)
    }

    enum Failure: Error {
        case invalid
        case budget
    }
}

/// The only accepted remote image is a small, single JPEG. Decode just the thumbnail, off the main thread.
nonisolated struct ArtworkThumbnail: @unchecked Sendable {
    let image: CGImage

    init?(_ data: Data) {
        let options = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceAllowableTypes: ["public.jpeg"] as CFArray,
            kCGImageSourceTypeIdentifierHint: "public.jpeg",
        ] as CFDictionary
        guard data.count <= 256 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, options),
              CGImageSourceGetType(source) as String? == "public.jpeg",
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, (1 ... 500).contains(width),
              let height = properties[kCGImagePropertyPixelHeight] as? Int, (1 ... 500).contains(height),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: 192,
              ] as CFDictionary)
        else { return nil }
        self.image = image
    }
}
