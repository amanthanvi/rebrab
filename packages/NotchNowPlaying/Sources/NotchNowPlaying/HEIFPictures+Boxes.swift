//
//  HEIFPictures+Boxes.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

struct HEIFUnreadable: Error {}

/// Items whose extents together claim more bytes than the file holds. A real item's extents
/// are disjoint ranges of the file or its `idat`, so no item, and no file's items together,
/// claim more than the file. A forged `iloc` can list thousands of extents that each cost no
/// bytes and each mean the whole file.
struct HEIFItemDataOverrun: Error {}

/// The bytes the items may still join, across all of a file's items.
final class HEIFDataBudget {
    private(set) var remaining: Int

    init(_ bytes: Int) {
        remaining = bytes
    }

    /// Takes `count` bytes, or throws before any is joined when there aren't that many left.
    func take(_ count: Int) throws {
        guard count <= remaining else { throw HEIFItemDataOverrun() }
        remaining -= count
    }
}

/// The most of anything read, so a forged file can't make the reading itself costly.
enum HEIFLimits {
    static let boxes = 4096
    static let items = 1024
    static let units = 65536
}

/// Big-endian reads over a range of bytes.
struct HEIFBytes {
    let bytes: [UInt8]
    var at: Int
    let end: Int

    init(_ bytes: [UInt8], _ range: Range<Int>) {
        self.bytes = bytes
        at = range.lowerBound
        end = range.upperBound
    }

    var remaining: Int {
        end - at
    }

    mutating func skip(_ count: Int) throws {
        guard count >= 0, count <= remaining else { throw HEIFUnreadable() }
        at += count
    }

    /// An unsigned value `count` bytes long, 0 to 8.
    mutating func uint(_ count: Int) throws -> Int {
        guard (0 ... 8).contains(count), count <= remaining else { throw HEIFUnreadable() }
        var value: UInt64 = 0
        for byte in bytes[at ..< at + count] {
            value = value << 8 | UInt64(byte)
        }
        at += count
        guard value <= UInt64(Int.max) else { throw HEIFUnreadable() }
        return Int(value)
    }

    mutating func u8() throws -> Int { try uint(1) }
    mutating func u16() throws -> Int { try uint(2) }
    mutating func u32() throws -> Int { try uint(4) }

    mutating func fourCC() throws -> String {
        guard remaining >= 4 else { throw HEIFUnreadable() }
        defer { at += 4 }
        return String(bytes: bytes[at ..< at + 4], encoding: .isoLatin1) ?? ""
    }

    /// The boxes from here to the end.
    mutating func boxes() throws -> [(type: String, body: Range<Int>)] {
        var found: [(String, Range<Int>)] = []
        while remaining > 0 {
            guard found.count < HEIFLimits.boxes else { throw HEIFUnreadable() }
            let start = at
            var size = try u32()
            let type = try fourCC()
            if size == 1 {
                size = try uint(8)
            } else if size == 0 {
                size = end - start
            }
            if type == "uuid" {
                try skip(16)
            }
            let header = at - start
            guard size >= header, size <= end - start else { throw HEIFUnreadable() }
            found.append((type, at ..< start + size))
            at = start + size
        }
        return found
    }
}

extension HEIFFile {
    func itemTypes(_ body: Range<Int>) throws -> [Int: String] {
        var reader = HEIFBytes(bytes, body)
        let version = try reader.u8()
        try reader.skip(3)
        let count = version == 0 ? try reader.u16() : try reader.u32()
        guard count <= HEIFLimits.items else { throw HEIFUnreadable() }
        var types: [Int: String] = [:]
        for entry in try reader.boxes() where entry.type == "infe" {
            var infe = HEIFBytes(bytes, entry.body)
            let entryVersion = try infe.u8()
            try infe.skip(3)
            // Before version 2 an entry names no item type.
            guard entryVersion >= 2 else { throw HEIFUnreadable() }
            let id = entryVersion == 2 ? try infe.u16() : try infe.u32()
            try infe.skip(2)
            types[id] = try infe.fourCC()
        }
        guard types.count <= HEIFLimits.items else { throw HEIFUnreadable() }
        return types
    }

    func itemProperties(_ body: Range<Int>) throws -> ([Property], [Int: [Int]]) {
        var reader = HEIFBytes(bytes, body)
        var properties: [Property] = []
        var associations: [Int: [Int]] = [:]
        for child in try reader.boxes() {
            switch child.type {
            case "ipco":
                var container = HEIFBytes(bytes, child.body)
                properties = try container.boxes().map(property)
            case "ipma":
                var ipma = HEIFBytes(bytes, child.body)
                let version = try ipma.u8()
                let flags = try ipma.uint(3)
                let count = try ipma.u32()
                guard count <= HEIFLimits.items else { throw HEIFUnreadable() }
                for _ in 0 ..< count {
                    let id = version < 1 ? try ipma.u16() : try ipma.u32()
                    let n = try ipma.u8()
                    var indices: [Int] = []
                    for _ in 0 ..< n {
                        indices.append(flags & 1 == 1 ? try ipma.u16() & 0x7FFF : try ipma.u8() & 0x7F)
                    }
                    associations[id, default: []] += indices
                }
            default:
                break
            }
        }
        return (properties, associations)
    }

    func property(_ box: (type: String, body: Range<Int>)) throws -> Property {
        var reader = HEIFBytes(bytes, box.body)
        switch box.type {
        case "ispe":
            try reader.skip(4)
            return try .size(width: reader.u32(), height: reader.u32())
        case "hvcC":
            return try hevcConfig(&reader)
        case "av1C":
            try reader.skip(4)
            return try .av1Config(sizes: av1Sizes(in: Array(bytes[reader.at ..< reader.end])))
        default:
            return .other
        }
    }

    func itemLocations(_ body: Range<Int>) throws -> [Int: [Extent]] {
        var reader = HEIFBytes(bytes, body)
        let version = try reader.u8()
        try reader.skip(3)
        guard version <= 2 else { throw HEIFUnreadable() }
        let sizes = try reader.u8()
        let offsetSize = sizes >> 4
        let lengthSize = sizes & 0xF
        let more = try reader.u8()
        let baseOffsetSize = more >> 4
        let indexSize = version >= 1 ? more & 0xF : 0
        let count = version < 2 ? try reader.u16() : try reader.u32()
        guard count <= HEIFLimits.items else { throw HEIFUnreadable() }
        var locations: [Int: [Extent]] = [:]
        for _ in 0 ..< count {
            let id = version < 2 ? try reader.u16() : try reader.u32()
            let method = version >= 1 ? try reader.u16() & 0xF : 0
            try reader.skip(2)
            let base = try reader.uint(baseOffsetSize)
            let extents = try reader.u16()
            var found: [Extent] = []
            for _ in 0 ..< extents {
                try reader.skip(indexSize)
                let offset = try reader.uint(offsetSize)
                let length = try reader.uint(lengthSize)
                let (start, overflow) = base.addingReportingOverflow(offset)
                guard !overflow else { throw HEIFUnreadable() }
                found.append(Extent(method: method, offset: start, length: length))
            }
            locations[id] = found
        }
        return locations
    }

    /// An item's bytes, from the file or the `idat` box, joined.
    /// Each extent's size is taken from what the file's items together may still join, the
    /// file's size, before it's copied, so no item joins more than the file either.
    func data(of extents: [Extent]?, itemData: Range<Int>?) throws -> [UInt8] {
        guard let extents, !extents.isEmpty else { throw HEIFUnreadable() }
        var data: [UInt8] = []
        for extent in extents {
            let range: Range<Int>
            switch extent.method {
            case 0: range = 0 ..< bytes.count
            case 1:
                guard let itemData else { throw HEIFUnreadable() }
                range = itemData
            default: throw HEIFUnreadable()
            }
            let (start, overflow) = range.lowerBound.addingReportingOverflow(extent.offset)
            let length = extent.length == 0 ? range.upperBound - start : extent.length
            guard !overflow, start >= range.lowerBound, length >= 0, start <= range.upperBound, length <= range.upperBound - start else { throw HEIFUnreadable() }
            try budget.take(length)
            data += bytes[start ..< start + length]
        }
        return data
    }
}
