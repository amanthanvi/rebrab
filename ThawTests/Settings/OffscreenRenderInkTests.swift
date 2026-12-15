//
//  OffscreenRenderInkTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing

struct OffscreenRenderInkTests {
    @Test(arguments: [
        ([], false),
        ([0], false),
        ([1], true),
        ([0, 0, 0, 0], false),
        ([0, 0, 0, 9], true),
        ([7, 7, 7], true),
        ([0, 5, 0], true),
    ] as [([UInt8], Bool)])
    func hasInkIsTrueExactlyWhenAByteIsNotZero(bytes: [UInt8], expected: Bool) {
        #expect(Data(bytes).hasInk == expected)
    }

    @Test func hasInkFindsOneByteInALargeBlankFrame() {
        var frame = Data(count: 640 * 480 * 4 * 2)
        #expect(!frame.hasInk)
        frame[frame.count - 1] = 1
        #expect(frame.hasInk)
    }

    @Test func inkedByteCountCountsNonZeroBytes() {
        #expect(Data([]).inkedByteCount == 0)
        #expect(Data([0, 3, 0, 4, 4]).inkedByteCount == 3)
    }
}
