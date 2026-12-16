//
//  NowPlayingController+Track.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

extension NowPlayingController {
    func receive(line: Data) {
        if let envelope = AdapterStreamDecoder.Envelope(line) { receive(envelope) }
    }

    func receive(_ envelope: AdapterStreamDecoder.Envelope) {
        guard isRunning, route == .adapter, case let .track(next) = decoder.apply(envelope) else { return }
        if !quitSources.isEmpty { expireQuitSources(at: services.monotonicNow()) }
        let source = decoder.playbackSource
        if !quitSources.isEmpty, quitSources.contains(where: { $0.matches(source) }) || (next != nil && !source.isIdentified) {
            // Subsequent diffs may describe the rejected base. Wait for a new full line.
            adapterStreamEnded("discarded a snapshot without a live source")
            return
        }
        if !decoder.saysNothingPlays {
            cancelClosedRouteCheck?()
            cancelClosedRouteCheck = nil
        }
        setTrack(next)
        if decoder.saysNothingPlays {
            armClosedRouteCheckIfNeeded()
        }
    }

    func playerLaunched(bundle: String, pid: pid_t) {
        guard isRunning, pid > 0, !quitSources.isEmpty else { return }
        expireQuitSources(at: services.monotonicNow())
        guard !quitSources.contains(where: { $0.bundle == bundle && $0.pid == pid }) else { return }
        quitSources.removeAll { $0.bundle == bundle }
    }

    func playerQuit(bundle: String, pid: pid_t) {
        guard isRunning else { return }
        announcements = announcements.filter { $0.key.pid != pid || $0.key.player.bundleIdentifier != bundle }
        guard route == .adapter else { return }
        let source = decoder.playbackSource
        let helperPID = source.parentBundle == bundle && source.bundle != bundle ? source.process : nil
        let now = services.monotonicNow()
        expireQuitSources(at: now)
        if !quitSources.contains(where: { $0.bundle == bundle && $0.pid == pid }) {
            if quitSources.count == QuitSource.limit { quitSources.removeFirst() }
            quitSources.append(QuitSource(bundle: bundle, pid: pid, helperPID: helperPID, expiresAt: now.advanced(by: QuitSource.lifetime)))
        }
        guard source.isFromQuittingApp(bundle: bundle, pid: pid) else { return }
        decoder = AdapterStreamDecoder()
        setTrack(nil)
    }

    private func expireQuitSources(at instant: ContinuousClock.Instant) {
        quitSources.removeAll { $0.expiresAt <= instant }
    }

    func setTrack(_ next: NowPlayingTrack?) {
        let newTrack = track?.seekIdentity != next?.seekIdentity
        let changed = newTrack || track?.hasPlayerArtwork != next?.hasPlayerArtwork || track?.isPlaying != next?.isPlaying
        if newTrack { playbackRevision &+= 1 }
        if newTrack || next?.hasPlayerArtwork == true, lookupArtwork != nil { lookupArtwork = nil }
        var kept = next
        kept?.artwork = nil
        track = kept
        if next?.artworkID != artworkShownID {
            showArtwork(id: next?.artworkID, data: next?.artwork)
        }
        let playing = next?.isPlaying ?? false
        if isPlaying != playing {
            isPlaying = playing
        }
        let label = next.map(NowPlayingCompactView.accessibilityText(for:)) ?? String(localized: "Now Playing")
        if compactLabel != label {
            compactLabel = label
        }
        if compactTitle != next?.title {
            compactTitle = next?.title
        }
        if let next {
            if isRunning, next.isPlaying, showsTrackBanner, let lastIdentity, lastIdentity != next.identity {
                showBanner()
            }
            lastIdentity = next.identity
        }
        updateActivities()
        if changed { artworkInputsChanged?() }
    }

    /// The scripted route's next command is the first Apple Event to its player, so macOS
    /// will ask for Automation.
    public var scriptedPlayerNeedsAutomation: Bool {
        route == .scripted && scriptedPlayer != nil && scriptedAutomation != .granted && scriptedAutomation != .denied
    }

    /// The user turned Automation off for the scripted player, so commands can't reach it
    /// until they turn it on in System Settings.
    public var scriptedAutomationDenied: Bool {
        route == .scripted && scriptedPlayer != nil && scriptedAutomation == .denied
    }
}

/// MediaRemote can retain a terminated player briefly, including across adapter restarts.
struct QuitSource {
    static let lifetime: Duration = .seconds(30)
    static let limit = 16

    let bundle: String
    let pid: pid_t
    let helperPID: pid_t?
    let expiresAt: ContinuousClock.Instant

    func matches(_ source: AdapterStreamDecoder.PlaybackSource) -> Bool {
        if let process = source.process {
            // A helper has no parent PID in the envelope. Without an observed helper to
            // compare, its parent bundle alone cannot identify a replacement process.
            return process == pid || process == helperPID || (helperPID == nil && source.parentBundle == bundle && source.bundle != bundle)
        }
        return source.parentBundle == bundle || source.bundle == bundle
    }
}
