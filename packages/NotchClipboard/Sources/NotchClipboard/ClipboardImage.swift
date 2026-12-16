//
//  ClipboardImage.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreML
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

    /// An empty result marks an image as processed. A failed request must
    /// stay retryable, so only return an empty string after a successful scan.
    static func recognize(_ data: Data, permit: ClipboardGate.Permit? = nil) throws -> String {
        try permit?.check()
        guard data.count <= Clip.imageLimit, let image = preview(data, edge: 4096) else { throw ClipboardFailure.invalid }
        return try recognize { software in
            try permit?.check()
            return try read(image, software: software)
        }
    }

    /// A virtual display or a temporarily unavailable accelerator can make
    /// Vision fail before it produces observations. Try one local CPU pass.
    static func recognize(using scan: (Bool) throws -> String) throws -> String {
        let text: String
        do {
            text = try scan(false)
        } catch ClipboardFailure.revoked {
            throw ClipboardFailure.revoked
        } catch {
            try Task.checkCancellation()
            text = try scan(true)
        }
        let bounded = ClipRow.bounded(text)
        return ClipboardFilter.safe(bounded) ? bounded : ""
    }

    static func read(_ image: CGImage, software: Bool) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = software ? .fast : .accurate
        if software {
            for (stage, devices) in try request.supportedComputeStageDevices {
                for case let .cpu(device) in devices {
                    request.setComputeDevice(.cpu(device), for: stage)
                    break
                }
            }
        }
        let handler = VNImageRequestHandler(cgImage: image)
        try handler.perform([request])
        return request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n") ?? ""
    }
}
