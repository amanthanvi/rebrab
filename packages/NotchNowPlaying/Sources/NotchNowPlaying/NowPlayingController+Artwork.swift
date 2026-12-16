//
//  NowPlayingController+Artwork.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import ImageIO

extension NowPlayingController {
    /// A late lookup may never replace an image the player already announced, even while it decodes.
    /// Each new track clears the previous lookup synchronously in setTrack.
    public func setMissingCover(_ image: NSImage?, for revision: UInt64) {
        guard playbackRevision == revision, track?.hasPlayerArtwork == false else { return }
        if lookupArtwork !== image { lookupArtwork = image }
    }

    /// A revision contains no track metadata. It changes on a new track, even after a skip back.
    public var coverRevision: UInt64 { playbackRevision }

    /// The largest artwork decoded, in pixels: 16 MP, besides `maxArtworkSide` on a side.
    nonisolated static let maxArtworkArea = 16 << 20
    /// The image formats artwork may be: what players and web pages send.
    nonisolated static let artworkTypes = ["public.png", "public.jpeg", "public.heic", "public.avif", "public.tiff", "com.compuserve.gif", "org.webmproject.webp"]
    /// The HEIF formats among them, whose header can understate the pictures decoded.
    nonisolated static let heifArtworkTypes: Set<String> = ["public.heic", "public.avif"]

    /// Shows the artwork named `id`, from `data`, which only the update that changed the
    /// artwork carries. Without the bytes, or when they can't be decoded, there is no image.
    ///
    /// Decodes run one at a time off the main actor, since ImageIO can't be stopped
    /// part-way: while one runs, only the newest artwork waits, and any older one is skipped.
    func showArtwork(id: String?, data: Data?) {
        artworkShownID = id
        guard let id, let data else {
            artworkWaiting = nil
            playerArtwork = nil
            return
        }
        artworkWaiting = (id, data)
        guard artworkDecode == nil else { return }
        // The controller is held only between decodes, never across one: a module stopped and
        // released meanwhile ends the loop.
        artworkDecode = Task { [weak self] in
            while let next = self?.takeWaitingArtwork() {
                let (image, declared) = await Task.detached(priority: .utility) {
                    let image = Self.thumbnail(next.data, maxPixels: Self.artworkPixels).map(SendableImage.init)
                    return (image, image == nil ? Self.declaredSize(next.data) : nil)
                }.value
                guard let self else { return }
                if image == nil, isRunning {
                    // Sizes only, never the image: enough to tell a refused size from bad data.
                    services.log(.debug, declared.map { "artwork not shown: \($0.width)x\($0.height) px" } ?? "artwork not shown: unreadable")
                }
                if artworkShownID == next.id {
                    playerArtwork = image.map { NSImage(cgImage: $0.image, size: NSSize(width: $0.image.width, height: $0.image.height)) }
                }
            }
            self?.artworkDecode = nil
        }
    }

    /// The artwork waiting to be decoded, taken so it's decoded once.
    private func takeWaitingArtwork() -> (id: String, data: Data)? {
        defer { artworkWaiting = nil }
        return artworkWaiting
    }

    /// An image's source and the size its header declares, read without decoding or caching
    /// it. Only the formats in `artworkTypes` are read.
    nonisolated private static func header(_ data: Data) -> (source: CGImageSource, width: Int, height: Int)? {
        let options = [kCGImageSourceShouldCache: false, kCGImageSourceAllowableTypes: artworkTypes as CFArray] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        else { return nil }
        return (source, width, height)
    }

    /// The size an image's header declares, read without decoding it.
    nonisolated static func declaredSize(_ data: Data) -> (width: Int, height: Int)? {
        header(data).map { ($0.width, $0.height) }
    }

    /// The image, downsampled once so the full-size artwork isn't kept. Only the formats in
    /// `artworkTypes` are read, and the header first, without decoding or caching it: an
    /// image over `maxArtworkSide` on a side or `maxArtworkArea` in all is refused, since a
    /// web page's artwork can declare a size meant to exhaust memory.
    ///
    /// A HEIC or AVIF header (`ispe`) can understate the pictures its decoder makes, so those
    /// are bounded by their coded pictures too, read from the file before any decode
    /// (`HEIFPictures`): each coded picture and canvas within the same caps.
    nonisolated static func thumbnail(_ data: Data, maxPixels: Int) -> CGImage? {
        guard let (source, width, height) = header(data),
              width > 0, height > 0, width <= maxArtworkSide, height <= maxArtworkSide,
              width * height <= maxArtworkArea
        else { return nil }
        if let type = CGImageSourceGetType(source) as String?, heifArtworkTypes.contains(type) {
            guard HEIFPictures.fit(data, maxSide: maxArtworkSide, maxArea: maxArtworkArea) else { return nil }
        }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ] as CFDictionary)
    }
}
