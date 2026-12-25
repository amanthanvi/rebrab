//
//  MenuBarPictureTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import Testing
@testable import WidgetsCore

/// The picture is drawn on the CPU and has to look as SwiftUI's own (GPU) drawing of the same view does.
@MainActor
@Suite("A menu bar picture is SwiftUI's own drawing of the view")
struct MenuBarPictureTests {
    private nonisolated static let wave = (0 ..< 30).map { 0.5 + 0.45 * sin(Double($0) / 3) }

    /// Fractional widths, right-to-left text, emoji clusters, a symbol with holes, a graph and text cut short.
    private nonisolated static let items: [[WidgetPart]] = [
        [.text("42%")], [.text("東京 気温 十九度")], [.text("الطقس ١٩ درجة")], [.text("רשת Wi-Fi 5 GHz")],
        [.text("☀️ 19°C")], [.emoji("🏴‍☠️")], [.symbol("battery.75percent")], [.symbol("no.such.symbol")],
        [.graph(wave), .text("42%")], [.symbol("cpu"), .graph(wave), .emoji("🔥")],
        [.text(String(repeating: "漢字", count: 20))], [.image(Data([1, 2, 3]))], [],
    ]

    @Test("Every kind of part has the size and, but for its edges, the pixels of SwiftUI's drawing", arguments: items.indices, [false, true])
    func matches(index: Int, dark: Bool) throws {
        let parts = Self.items[index]
        let colored = WidgetItemPublisher.hasColor(WidgetPresentation(parts: parts))
        let view = WidgetItemContent(parts: parts).environment(\.colorScheme, colored && dark ? .dark : .light)
        try expectSame(WidgetItemPublisher.image(for: parts, darkMenuBar: dark), as: view, isTemplate: !colored)
    }

    @Test("So does the combined icon, as a template and in colour", arguments: [false, true], [false, true])
    func matchesIcon(charging: Bool, dark: Bool) throws {
        let state = StatusIconPreviewState(composition: .init(bottom: .bars), samples: .init(battery: 0.4, isCharging: charging), isLive: false)
        let view = CompositeStatusIcon(composition: state.composition, samples: state.samples, style: state.style)
            .frame(width: 22, height: 22).environment(\.colorScheme, charging && dark ? .dark : .light)
        try expectSame(StatusItemPublisher.image(for: state, darkMenuBar: dark), as: view, isTemplate: !charging)
    }

    enum Damage: CaseIterable {
        case textMoved, wrongDigit, batteryMoved, iconWithoutBars, iconWithoutSymbol
    }

    /// Each is the module's drawing of the wrong thing, held against SwiftUI's drawing of the right one.
    @Test("The comparison catches a picture that is moved, wrong or missing a part", arguments: Damage.allCases, [false, true])
    func catches(damage: Damage, dark: Bool) throws {
        func difference(_ wrong: some View, _ right: some View, movedX: Int = 0, movedY: Int = 0) throws -> Double {
            let scheme: ColorScheme = dark ? .dark : .light
            let drawn = try pixels(MenuBarPicture.image(of: wrong.environment(\.colorScheme, scheme), isTemplate: false))
            return try drawn.moved(x: movedX, y: movedY).difference(from: pixels(swiftUI(right.environment(\.colorScheme, scheme))))
        }
        func icon(center: StatusIconComposition.Center = .wifi, bottom: StatusIconComposition.Bottom = .bars) -> some View {
            CompositeStatusIcon(composition: .init(center: center, bottom: bottom), samples: .init(battery: 0.4)).frame(width: 22, height: 22)
        }
        let text = WidgetItemContent(parts: [.text("42%")]), battery = WidgetItemContent(parts: [.symbol("battery.75percent")])
        let difference = switch damage {
        case .textMoved: try difference(text, text, movedX: 1)
        case .wrongDigit: try difference(WidgetItemContent(parts: [.text("47%")]), text)
        case .batteryMoved: try difference(battery, battery, movedY: 2)
        case .iconWithoutBars: try difference(icon(bottom: .none), icon())
        case .iconWithoutSymbol: try difference(icon(center: .none), icon())
        }
        #expect(difference > Self.limit)
    }

    @Test("A picture doesn't depend on the ones drawn before it")
    func startsAfresh() throws {
        let first = try Self.items.map { try pixels(WidgetItemPublisher.image(for: $0, darkMenuBar: false)).bytes }
        for (index, parts) in Self.items.enumerated().reversed() {
            _ = WidgetItemPublisher.image(for: [.graph([1, 0]), .emoji("🌧"), .text("in between")], darkMenuBar: true)
            #expect(try pixels(WidgetItemPublisher.image(for: parts, darkMenuBar: false)).bytes == first[index])
        }
    }

    /// In a process of its own, since the other tests draw their references on the GPU. On a machine without a real GPU,
    /// such as a virtual one, this can pass without proving anything.
    @Test("Drawing pictures takes no graphics memory")
    func staysSmall() async {
        await #expect(processExitsWith: .success) {
            await MainActor.run {
                let before = Self.usage().ri_phys_footprint
                for percent in 0 ..< 10 {
                    _ = WidgetItemPublisher.image(for: [.graph([0, 0.5, 1]), .text("\(percent)%")], darkMenuBar: false)
                }
                _ = StatusItemPublisher.image(for: StatusIconPreviewState(composition: .init(), samples: .init(), isLive: false), darkMenuBar: false)
                // The GPU's memory is still arriving after a picture is returned, so give it time to and read the peak.
                usleep(300_000)
                // About 10 MB of fonts and symbols. One picture drawn on the GPU adds about 200.
                #expect(Self.usage().ri_lifetime_max_phys_footprint < before + 80_000_000)
            }
        }
    }

    private nonisolated static func usage() -> rusage_info_v4 {
        var usage = rusage_info_v4()
        _ = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return usage
    }

    /// How much of the ink may differ, since the two rasterizers round an edge's coverage differently. The pictures here
    /// differ by 2.4% at most, and the least of the damage above by 15%.
    private nonisolated static let limit = 0.07

    private func expectSame(_ image: NSImage, as view: some View, isTemplate: Bool) throws {
        let reference = try swiftUI(view)
        #expect(image.isTemplate == isTemplate)
        #expect(image.size == reference.size)
        let drawn = try pixels(image), wanted = try pixels(reference)
        #expect(drawn.width == Int((image.size.width * 2).rounded(.up)))
        #expect(drawn.difference(from: wanted) <= Self.limit)
    }

    private func swiftUI(_ view: some View) throws -> NSImage {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return try #require(renderer.nsImage)
    }

    private struct Pixels {
        var width: Int
        var height: Int
        /// Premultiplied RGBA.
        var bytes: [UInt8]

        /// The share of the inked pixels, in either picture, whose worst channel is more than 48 of 255 off. Empty
        /// background doesn't count, and neither do a template's colour channels, which are always 0.
        func difference(from other: Pixels) -> Double {
            guard width == other.width, height == other.height else { return 1 }
            var inked = 0, off = 0
            for pixel in stride(from: 0, to: bytes.count, by: 4) where bytes[pixel + 3] > 0 || other.bytes[pixel + 3] > 0 {
                inked += 1
                if (pixel ..< pixel + 4).contains(where: { abs(Int(bytes[$0]) - Int(other.bytes[$0])) > 48 }) { off += 1 }
            }
            return inked == 0 ? 0 : Double(off) / Double(inked)
        }

        func moved(x: Int, y: Int) -> Pixels {
            var moved = Pixels(width: width, height: height, bytes: [UInt8](repeating: 0, count: bytes.count))
            for row in y ..< height {
                for column in x ..< width {
                    let from = ((row - y) * width + column - x) * 4, to = (row * width + column) * 4
                    moved.bytes[to ..< to + 4] = bytes[from ..< from + 4]
                }
            }
            return moved
        }
    }

    /// Read from the representation, whose pixels are the picture's own. Asked for a `CGImage`, the image itself redraws
    /// some fractional widths at the display's scale, so a 1x display would halve them.
    private func pixels(_ image: NSImage) throws -> Pixels {
        let representation = try #require(image.representations.first)
        let picture = try #require(representation.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        var bytes = [UInt8](repeating: 0, count: picture.width * picture.height * 4)
        try bytes.withUnsafeMutableBytes { raw in
            let context = try #require(CGContext(
                data: raw.baseAddress,
                width: picture.width,
                height: picture.height,
                bitsPerComponent: 8,
                bytesPerRow: picture.width * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(picture, in: CGRect(x: 0, y: 0, width: picture.width, height: picture.height))
        }
        return Pixels(width: picture.width, height: picture.height, bytes: bytes)
    }
}
