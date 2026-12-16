//
//  ArtworkLookup.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchNowPlaying
import Observation

/// One lookup for the currently playing track. The client never receives the track title.
/// Losing a condition retires the permit before cancelling the task, including during redirects.
@MainActor
@Observable
final class ArtworkLookup {
    struct Track: Equatable, Sendable {
        let revision: UInt64
        let player: String
        let artist: String
        let album: String

        static func missing(from controller: NowPlayingController) -> Self? {
            guard controller.route == .adapter, let track = controller.track, track.isPlaying, !track.hasPlayerArtwork,
                  let player = track.appBundleIdentifier, let artist = track.artist, let album = track.album,
                  artist.utf8.count <= 1024, album.utf8.count <= 1024 else { return nil }
            return Self(revision: controller.coverRevision, player: player, artist: artist, album: album)
        }
    }

    struct Input {
        let track: @MainActor () -> Track?
        let isVisible: @MainActor () -> Bool
        var unlocked: @MainActor () -> Bool = { ArtworkConsent.unlocked() }
        let show: @MainActor (_ cover: NSImage?, _ revision: UInt64) -> Void
    }

    let store: UserDefaults
    private let input: Input
    private let client: ArtworkClient
    private(set) var seen: [String] = []
    private(set) var selected: Set<String> = []
    private(set) var enabled = false
    private(set) var network = false
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var suspended = false
    @ObservationIgnored private var track: Track?
    /// A pause, session lock or lost placement can interrupt a sent request. Only a new
    /// playback revision can send it again. The two-second grace period never spends it.
    @ObservationIgnored private var attemptedRevision: UInt64?
    @ObservationIgnored private var lease: NotchModuleAccess?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var listener: ArtworkSession?
    @ObservationIgnored private(set) var cache = ArtworkCache()
    @ObservationIgnored private(set) var task: Task<Void, Never>?
    @ObservationIgnored var deadline: Duration = .seconds(20)

    init(store: UserDefaults, client: ArtworkClient, input: Input) {
        self.store = store
        self.input = input
        self.client = client
    }

    func start() {
        guard !stopped, observations.isEmpty else { return }
        observations = ArtworkConsent.observe(in: store) { [weak self] in self?.consentChanged() }
        listener = ArtworkSession { [weak self] suspended in self?.setSuspended(suspended) }
        consentChanged()
    }

    func stop() {
        stopped = true
        observations.forEach { $0.invalidate() }
        observations = []
        listener?.stop()
        listener = nil
        reset()
    }

    func consentChanged() {
        guard !stopped else { return }
        let enabled = ArtworkConsent.enabled(in: store)
        let network = NotchNetworkAccess.isAllowed(ArtworkConsent.module, store: store)
        let selected = ArtworkConsent.selected(in: store)
        if !enabled || !network || !self.selected.isSubset(of: selected) { reset() }
        if self.enabled != enabled { self.enabled = enabled }
        if self.network != network { self.network = network }
        if self.selected != selected { self.selected = selected }
        update()
    }

    func setSuspended(_ value: Bool) {
        suspended = value
        update()
    }

    func update() {
        guard !stopped, enabled, network, !suspended, let latest = input.track(), ArtworkConsent.eligible(latest.player)
        else {
            retire()
            return
        }
        if !seen.contains(latest.player), seen.count < 64 { seen.append(latest.player) }
        guard selected.contains(latest.player), allowed(latest) else {
            retire()
            return
        }
        guard track != latest else { return }
        retire()
        track = latest
        let lease = NotchModuleAccess()
        self.lease = lease
        task = Task { [weak self] in
            guard let self else { return }
            defer { if self.lease === lease { task = nil } }
            do {
                // Give the player's own artwork a chance to arrive, including on a cache hit.
                try await client.wait(.seconds(2))
                guard isCurrent(latest, lease) else { return }
                let query = await Task.detached(priority: .utility) {
                    AlbumQuery(artist: latest.artist, album: latest.album)
                }.value
                guard let query, isCurrent(latest, lease) else { return }
                await lookup(query, latest, lease)
            } catch { /* Cancelled before sending a request. */ }
        }
    }

    private func allowed(_ latest: Track) -> Bool {
        !stopped && !suspended && ArtworkConsent.allows(latest.player, in: store)
            && input.unlocked() && input.isVisible() && input.track() == latest
    }

    private func isCurrent(_ latest: Track, _ lease: NotchModuleAccess) -> Bool {
        !Task.isCancelled && lease.isActive && self.lease === lease && allowed(latest)
    }

    private func retire() {
        lease?.retire()
        lease = nil
        task?.cancel()
        task = nil
        if let track { input.show(nil, track.revision) }
        track = nil
    }

    private func reset() {
        retire()
        cache = ArtworkCache()
        seen = []
    }

    private func lookup(_ query: AlbumQuery, _ latest: Track, _ lease: NotchModuleAccess) async {
        let timeout = Task { [weak self, deadline] in
            try await Task.sleep(for: deadline)
            guard let self, isCurrent(latest, lease) else { return }
            cache.remember(nil, for: query, now: client.now(), failed: true)
            lease.retire()
            task?.cancel()
        }
        defer { timeout.cancel() }
        do {
            let payload: Data?
            if let entry = cache.entry(for: query, now: client.now()) {
                guard entry.bytes != nil else { return }
                payload = entry.bytes
            } else {
                guard attemptedRevision != latest.revision else { return }
                payload = try await client.cover(
                    for: query,
                    player: latest.player,
                    lease: lease,
                    onSearch: { attemptedRevision = latest.revision },
                    allowed: { isCurrent(latest, lease) }
                )
            }
            guard isCurrent(latest, lease) else { return }
            guard let payload else {
                cache.remember(nil, for: query, now: client.now())
                return
            }
            let result = await Task.detached(priority: .utility) { ArtworkThumbnail(payload) }.value
            guard isCurrent(latest, lease) else { return }
            guard let image = result?.image else { throw ArtworkClient.Failure.invalid }
            cache.remember(payload, for: query, now: client.now())
            input.show(NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height)), latest.revision)
        } catch {
            guard isCurrent(latest, lease) else { return }
            cache.remember(nil, for: query, now: client.now(), failed: true)
        }
    }
}
