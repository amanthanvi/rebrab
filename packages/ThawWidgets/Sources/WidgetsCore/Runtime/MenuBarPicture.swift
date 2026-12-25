//
//  MenuBarPicture.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI

/// The picture a menu bar item of this module shows, drawn from a SwiftUI view.
@MainActor
enum MenuBarPicture {
    /// Pixels per point, whichever display the item is on.
    private static let scale: CGFloat = 2

    /// One renderer for every picture. Building the view tree costs more than drawing it, and a new content reuses the
    /// tree. Nothing of the picture before shows in the next.
    private static let renderer: ImageRenderer<AnyView> = {
        let renderer = ImageRenderer(content: AnyView(EmptyView()))
        // Also the scale the view is laid out at, so its size is rounded to the pixels it is drawn in.
        renderer.scale = scale
        renderer.isOpaque = false
        return renderer
    }()

    /// Draws the view on the CPU. `ImageRenderer.nsImage` draws it on the GPU, which holds about 200 MB for a second
    /// after each picture, so a widget that changes every second would never give it back.
    static func image(of view: some View, isTemplate: Bool) -> NSImage {
        renderer.content = AnyView(view)
        var image = NSImage()
        renderer.render(rasterizationScale: scale) { size, draw in
            guard let context = bitmap(for: size) else { return }
            context.scaleBy(x: scale, y: scale)
            draw(context)
            if let picture = context.makeImage() { image = NSImage(cgImage: picture, size: size) }
        }
        image.isTemplate = isTemplate
        return image
    }

    private static func bitmap(for size: CGSize) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), size.width > 0, size.height > 0 else { return nil }
        return CGContext(
            data: nil,
            width: Int((size.width * scale).rounded(.up)),
            height: Int((size.height * scale).rounded(.up)),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            // BGRA, which Core Graphics draws into with the least work.
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )
    }
}
