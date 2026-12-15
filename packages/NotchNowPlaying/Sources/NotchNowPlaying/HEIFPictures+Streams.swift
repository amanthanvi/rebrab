//
//  HEIFPictures+Streams.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Bits read most significant first, as HEVC and AV1 write them.
struct HEIFBits {
    let bytes: [UInt8]
    var bit = 0

    mutating func read(_ count: Int) throws -> Int {
        guard count >= 0, count <= 32, bit + count <= bytes.count * 8 else { throw HEIFUnreadable() }
        var value = 0
        for _ in 0 ..< count {
            value = value << 1 | Int(bytes[bit >> 3] >> (7 - UInt8(bit & 7)) & 1)
            bit += 1
        }
        return value
    }

    mutating func skip(_ count: Int) throws {
        guard count >= 0, bit + count <= bytes.count * 8 else { throw HEIFUnreadable() }
        bit += count
    }

    /// HEVC's ue(v).
    mutating func unsignedExpGolomb() throws -> Int {
        var zeros = 0
        while try read(1) == 0 {
            zeros += 1
            guard zeros < 32 else { throw HEIFUnreadable() }
        }
        return try (1 << zeros) - 1 + read(zeros)
    }

    /// AV1's uvlc().
    mutating func uvlc() throws -> Int {
        var zeros = 0
        while try read(1) == 0 {
            zeros += 1
            guard zeros < 32 else { throw HEIFUnreadable() }
        }
        return try (1 << zeros) - 1 + read(zeros)
    }
}

/// An AV1 sequence header's largest frame, and the most its frames' own headers can state.
struct AV1Size {
    let width: Int
    let height: Int
    let mostWidth: Int
    let mostHeight: Int
}

extension HEIFFile {
    // MARK: Canvases

    /// A grid's output size: version, flags, rows and columns less one, then the size in 16
    /// or, with flag 1, 32 bits.
    func gridCanvas(_ data: [UInt8]) throws -> (Int, Int) {
        var reader = HEIFBytes(data, 0 ..< data.count)
        guard try reader.u8() == 0 else { throw HEIFUnreadable() }
        let wide = try reader.u8() & 1 == 1
        try reader.skip(2)
        return wide ? try (reader.u32(), reader.u32()) : try (reader.u16(), reader.u16())
    }

    /// An overlay's canvas: version, flags, four 16-bit fill values, then the size.
    func overlayCanvas(_ data: [UInt8]) throws -> (Int, Int) {
        var reader = HEIFBytes(data, 0 ..< data.count)
        guard try reader.u8() == 0 else { throw HEIFUnreadable() }
        let wide = try reader.u8() & 1 == 1
        try reader.skip(8)
        return wide ? try (reader.u32(), reader.u32()) : try (reader.u16(), reader.u16())
    }

    // MARK: Coded streams

    /// A coded item: the largest of what its `ispe` declares, its configuration's sizes and the
    /// sizes in its own stream.
    func coded(type: String, declared: (Int, Int), properties: [Property], data: [UInt8]) throws -> HEIFPictures.Picture {
        var width = declared.0
        var height = declared.1
        var maxWidth = width
        var maxHeight = height
        var seen = false
        func take(_ size: (Int, Int), most: (Int, Int)? = nil) {
            seen = true
            width = max(width, size.0)
            height = max(height, size.1)
            maxWidth = max(maxWidth, size.0, most?.0 ?? 0)
            maxHeight = max(maxHeight, size.1, most?.1 ?? 0)
        }
        if type == "hvc1" {
            let config = properties.compactMap { property -> (Int, [(Int, Int)])? in
                if case let .hevcConfig(lengthSize, sizes) = property { return (lengthSize, sizes) }
                return nil
            }.first
            guard let (lengthSize, sizes) = config else { throw HEIFUnreadable() }
            sizes.forEach { take($0) }
            try hevcSizes(inSamples: data, lengthSize: lengthSize).forEach { take($0) }
        } else {
            for property in properties {
                if case let .av1Config(sizes) = property {
                    sizes.forEach { take(($0.width, $0.height), most: ($0.mostWidth, $0.mostHeight)) }
                }
            }
            try av1Sizes(in: data).forEach { take(($0.width, $0.height), most: ($0.mostWidth, $0.mostHeight)) }
        }
        // A coded picture whose stream states no size can't be bounded.
        guard seen else { throw HEIFUnreadable() }
        return .init(width: width, height: height, maxWidth: maxWidth, maxHeight: maxHeight, isCoded: true)
    }

    /// `hvcC`: the sizes of its sequence parameter sets, and the length size its samples use.
    func hevcConfig(_ reader: inout HEIFBytes) throws -> Property {
        try reader.skip(21)
        let lengthSize = try reader.u8() & 3 + 1
        let arrays = try reader.u8()
        var sizes: [(Int, Int)] = []
        for _ in 0 ..< arrays {
            let type = try reader.u8() & 0x3F
            let count = try reader.u16()
            for _ in 0 ..< count {
                let length = try reader.u16()
                guard length <= reader.remaining else { throw HEIFUnreadable() }
                if type == 33 {
                    sizes.append(try hevcSequenceSize(Array(bytes[reader.at ..< reader.at + length])))
                }
                try reader.skip(length)
            }
        }
        return .hevcConfig(lengthSize: lengthSize, sizes: sizes)
    }

    /// The sizes of the sequence parameter sets among an item's length-prefixed NAL units.
    func hevcSizes(inSamples data: [UInt8], lengthSize: Int) throws -> [(Int, Int)] {
        var reader = HEIFBytes(data, 0 ..< data.count)
        var sizes: [(Int, Int)] = []
        var units = 0
        while reader.remaining > 0 {
            units += 1
            guard units <= HEIFLimits.units else { throw HEIFUnreadable() }
            let length = try reader.uint(lengthSize)
            guard length >= 2, length <= reader.remaining else { throw HEIFUnreadable() }
            if (data[reader.at] >> 1) & 0x3F == 33 {
                sizes.append(try hevcSequenceSize(Array(data[reader.at ..< reader.at + length])))
            }
            try reader.skip(length)
        }
        return sizes
    }

    /// An HEVC sequence parameter set's coded size (pic_width and pic_height_in_luma_samples).
    func hevcSequenceSize(_ unit: [UInt8]) throws -> (Int, Int) {
        guard unit.count > 2 else { throw HEIFUnreadable() }
        // The payload without its emulation prevention bytes (00 00 03).
        var payload: [UInt8] = []
        payload.reserveCapacity(unit.count)
        var zeros = 0
        for byte in unit.dropFirst(2) {
            if zeros >= 2, byte == 3 {
                zeros = 0
                continue
            }
            payload.append(byte)
            zeros = byte == 0 ? zeros + 1 : 0
        }
        var bits = HEIFBits(bytes: payload)
        try bits.skip(4)
        let subLayers = try bits.read(3)
        try bits.skip(1)
        // profile_tier_level: the general profile and level, then each sub-layer's.
        try bits.skip(96)
        var present: [(profile: Bool, level: Bool)] = []
        for _ in 0 ..< subLayers {
            try present.append((bits.read(1) == 1, bits.read(1) == 1))
        }
        if subLayers > 0 {
            try bits.skip(2 * (8 - subLayers))
        }
        for layer in present {
            try bits.skip((layer.profile ? 88 : 0) + (layer.level ? 8 : 0))
        }
        _ = try bits.unsignedExpGolomb()
        if try bits.unsignedExpGolomb() == 3 {
            try bits.skip(1)
        }
        return try (bits.unsignedExpGolomb(), bits.unsignedExpGolomb())
    }

    /// The sizes of the AV1 sequence headers among `data`'s OBUs.
    func av1Sizes(in data: [UInt8]) throws -> [AV1Size] {
        var reader = HEIFBytes(data, 0 ..< data.count)
        var sizes: [AV1Size] = []
        var units = 0
        while reader.remaining > 0 {
            units += 1
            guard units <= HEIFLimits.units else { throw HEIFUnreadable() }
            let header = try reader.u8()
            let type = (header >> 3) & 0xF
            if header & 0x04 != 0 {
                try reader.skip(1)
            }
            var length = reader.remaining
            if header & 0x02 != 0 {
                length = try leb128(&reader)
            }
            guard length <= reader.remaining else { throw HEIFUnreadable() }
            if type == 1 {
                sizes.append(try av1SequenceSize(Array(data[reader.at ..< reader.at + length])))
            }
            try reader.skip(length)
        }
        return sizes
    }

    func leb128(_ reader: inout HEIFBytes) throws -> Int {
        var value = 0
        for index in 0 ..< 8 {
            let byte = try reader.u8()
            value |= (byte & 0x7F) << (7 * index)
            if byte & 0x80 == 0 {
                return value
            }
        }
        throw HEIFUnreadable()
    }

    /// An AV1 sequence header's largest frame, and the most its frame headers can state.
    func av1SequenceSize(_ payload: [UInt8]) throws -> AV1Size {
        var bits = HEIFBits(bytes: payload)
        try bits.skip(4)
        let reduced = try bits.read(1) == 1
        if reduced {
            try bits.skip(5)
        } else {
            var decoderModel = false
            var delayLength = 0
            if try bits.read(1) == 1 {
                try bits.skip(64)
                if try bits.read(1) == 1 {
                    _ = try bits.uvlc()
                }
                decoderModel = try bits.read(1) == 1
                if decoderModel {
                    delayLength = try bits.read(5) + 1
                    try bits.skip(32 + 10)
                }
            }
            let initialDelay = try bits.read(1) == 1
            let points = try bits.read(5) + 1
            for _ in 0 ..< points {
                try bits.skip(12)
                if try bits.read(5) > 7 {
                    try bits.skip(1)
                }
                if decoderModel, try bits.read(1) == 1 {
                    try bits.skip(2 * delayLength + 1)
                }
                if initialDelay, try bits.read(1) == 1 {
                    try bits.skip(4)
                }
            }
        }
        let widthBits = try bits.read(4) + 1
        let heightBits = try bits.read(4) + 1
        let width = try bits.read(widthBits) + 1
        let height = try bits.read(heightBits) + 1
        return AV1Size(width: width, height: height, mostWidth: 1 << widthBits, mostHeight: 1 << heightBits)
    }
}
