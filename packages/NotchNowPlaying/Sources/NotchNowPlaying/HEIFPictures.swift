//
//  HEIFPictures.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The pictures a HEIF image (HEIC or AVIF) has a decoder make, read from the file's own boxes
/// and its coded streams rather than from the size its header declares.
///
/// ImageIO reports a HEIF image's size from its `ispe` box, which a forged file can set to
/// anything: the decoder then sizes its buffers from the coded stream (HEVC's sequence
/// parameter set, AV1's sequence header) and a grid's or overlay's canvas. This reads each of
/// those, so an image whose real pictures are too large is refused before any decode.
///
/// Anything it can't read, or doesn't know, is refused: an image sequence (`moov`), an item
/// type other than the ones below, an extent outside the file, items whose extents claim more
/// bytes than the file holds, or a coded item without its stream's size.
enum HEIFPictures {
    /// One picture a decoder makes.
    struct Picture: Equatable, Sendable {
        /// Its size, for the area.
        var width: Int
        var height: Int
        /// The largest each side can be, for the side cap: past `width` and `height` for AV1,
        /// whose frame headers may restate the size in as many bits as the sequence header gives.
        var maxWidth: Int
        var maxHeight: Int
        /// A coded picture, as opposed to a grid's or overlay's canvas.
        var isCoded: Bool
    }

    /// How many coded pictures' total area may exceed one picture's cap: room for a grid's
    /// tiles past the canvas edge, an alpha plane and a thumbnail.
    static let codedAreaAllowance = 2

    /// Whether every picture fits: each within `maxSide` on a side and `maxArea` in all, and
    /// the coded pictures within `codedAreaAllowance` times `maxArea` together. An image that
    /// can't be read doesn't fit.
    static func fit(_ data: Data, maxSide: Int, maxArea: Int) -> Bool {
        guard let pictures = read(data) else { return false }
        return fit(pictures, maxSide: maxSide, maxArea: maxArea)
    }

    /// Whether `pictures` fit, as `fit(_:maxSide:maxArea:)` decides for a file's. None don't.
    static func fit(_ pictures: [Picture], maxSide: Int, maxArea: Int) -> Bool {
        guard !pictures.isEmpty else { return false }
        var coded = 0
        for picture in pictures {
            guard picture.width > 0, picture.height > 0,
                  picture.maxWidth <= maxSide, picture.maxHeight <= maxSide,
                  picture.width <= maxArea / picture.height
            else { return false }
            if picture.isCoded {
                coded += picture.width * picture.height
            }
        }
        return coded <= codedAreaAllowance * maxArea
    }

    /// The pictures `data` makes, or nil when it can't be read or holds what isn't known.
    static func read(_ data: Data) -> [Picture]? {
        try? HEIFFile([UInt8](data)).pictures()
    }
}

/// One HEIF file's boxes, as far as the pictures need.
struct HEIFFile {
    let bytes: [UInt8]
    /// What the items may join in all: the file's size.
    let budget: HEIFDataBudget

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
        budget = HEIFDataBudget(bytes.count)
    }

    enum Property {
        case size(width: Int, height: Int)
        case hevcConfig(lengthSize: Int, sizes: [(Int, Int)])
        case av1Config(sizes: [AV1Size])
        case other
    }

    struct Extent {
        let method: Int
        let offset: Int
        let length: Int
    }

    /// What the `meta` box says of the items.
    struct Items {
        var types: [Int: String] = [:]
        var properties: [Property] = []
        var associations: [Int: [Int]] = [:]
        var locations: [Int: [Extent]] = [:]
        var data: Range<Int>?
    }

    func pictures() throws -> [HEIFPictures.Picture] {
        let items = try self.items()
        var pictures: [HEIFPictures.Picture] = []
        for (id, type) in items.types.sorted(by: { $0.key < $1.key }) {
            if let picture = try picture(id, type: type, in: items) {
                pictures.append(picture)
            }
        }
        return pictures
    }

    /// The one `meta` box's items, in a file that is a still image.
    private func items() throws -> Items {
        var top = HEIFBytes(bytes, 0 ..< bytes.count)
        let boxes = try top.boxes()
        guard boxes.first?.type == "ftyp", !boxes.contains(where: { $0.type == "moov" }) else { throw HEIFUnreadable() }
        let metas = boxes.filter { $0.type == "meta" }
        guard metas.count == 1, let meta = metas.first else { throw HEIFUnreadable() }
        var reader = HEIFBytes(bytes, meta.body)
        try reader.skip(4)
        var items = Items()
        for child in try reader.boxes() {
            switch child.type {
            case "iinf": items.types = try itemTypes(child.body)
            case "iprp": (items.properties, items.associations) = try itemProperties(child.body)
            case "iloc": items.locations = try itemLocations(child.body)
            case "idat": items.data = child.body
            default: break
            }
        }
        return items
    }

    /// The picture item `id` makes, nil for metadata. An item type not known is refused.
    private func picture(_ id: Int, type: String, in items: Items) throws -> HEIFPictures.Picture? {
        let own = (items.associations[id] ?? []).map { index in
            index > 0 && index <= items.properties.count ? items.properties[index - 1] : .other
        }
        let declared = own.lazy.compactMap { property -> (Int, Int)? in
            if case let .size(width, height) = property { return (width, height) }
            return nil
        }.first
        switch type {
        case "Exif", "mime", "uri ":
            return nil
        case "hvc1", "av01", "grid", "iovl", "iden", "tmap":
            // Every image item has its ispe.
            guard let declared else { throw HEIFUnreadable() }
            switch type {
            case "hvc1", "av01":
                return try coded(type: type, declared: declared, properties: own, data: data(of: items.locations[id], itemData: items.data))
            case "grid", "iovl":
                let data = try data(of: items.locations[id], itemData: items.data)
                let canvas = try type == "grid" ? gridCanvas(data) : overlayCanvas(data)
                return .canvas(max(declared.0, canvas.0), max(declared.1, canvas.1))
            default:
                // Derived from coded items already counted, at the size declared.
                return .canvas(declared.0, declared.1)
            }
        default:
            throw HEIFUnreadable()
        }
    }
}

extension HEIFPictures.Picture {
    /// A grid's, overlay's or derived item's canvas.
    static func canvas(_ width: Int, _ height: Int) -> Self {
        Self(width: width, height: height, maxWidth: width, maxHeight: height, isCoded: false)
    }
}
