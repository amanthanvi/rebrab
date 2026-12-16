//
//  ClipboardImage.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

enum ClipboardImage {
    /// Thumbnail decoding bounds the raster. Re-encoding from the pixels
    /// drops source metadata such as a camera location.
    static func encode(_ data: Data) -> Data? {
        guard data.count <= 32 * 1024 * 1024, let raster = preview(data, edge: 4096) else { return nil }
        let bytes = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(bytes, UTType.heic.identifier as CFString, 1, nil) else { return nil }
        let options = [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary
        CGImageDestinationAddImage(output, raster, options)
        guard CGImageDestinationFinalize(output), bytes.length <= Clip.imageLimit else { return nil }
        return bytes as Data
    }

    static func preview(_ data: Data, edge: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) == 1,
              let name = CGImageSourceGetType(source), ClipboardFilter.pictures.contains(name as String) else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: edge,
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }

    /// Vision runs on the Mac. An empty result marks an image as processed.
    static func recognize(_ data: Data) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        let handler = VNImageRequestHandler(data: data)
        try handler.perform([request])
        let text = request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n") ?? ""
        let bounded = ClipRow.bounded(text)
        return ClipboardFilter.safe(bounded) ? bounded : ""
    }
}
