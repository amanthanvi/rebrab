//
//  CaptureDiagnostics.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Cocoa
import Darwin
import ImageIO
import MenuBarModel
import os.lock
import UniformTypeIdentifiers

nonisolated enum CaptureDiagnostics {
    static let sampleLimit = 96

    static func isSampleFileName(_ name: String) -> Bool {
        guard let match = name.wholeMatch(of: /(?:crop|cleaned|stored)-([1-9][0-9]*)\.png/),
              let slot = Int(match.1) else { return false }
        return slot <= sampleLimit
    }

    /// A sample can be matched to its PNG by slot, without logging an item's
    /// identifier or the absolute path to the person's temporary directory.
    struct CropSummary {
        let source: AXCropRules.CaptureSource?
        let presence: CGImage.GlyphPresence

        var logToken: String {
            "source=\(source?.rawValue ?? "unknown") presence=\(presence)"
        }
    }

    struct SamplingBudget {
        private var counts: [String: Int] = [:]
        private var total = 0

        mutating func reserve(for key: String) -> Int? {
            guard total < sampleLimit, counts[key, default: 0] < 3 else { return nil }
            counts[key, default: 0] += 1
            total += 1
            return total
        }
    }

    private static let pixelSamples = OSAllocatedUnfairLock(initialState: SamplingBudget())
    private static let cleanedSamples = OSAllocatedUnfairLock(initialState: SamplingBudget())
    private static let frameSamples = OSAllocatedUnfairLock(initialState: SamplingBudget())
    private static let log = DiagLog(category: "CaptureDiagnostics")

    /// Posted after a sample is written, so a view showing whether samples exist can update.
    static let didWriteSample = Notification.Name("CaptureDiagnostics.didWriteSample")

    /// The `userInfo` key holding the folder a sample was written to, so a listener that cares about one
    /// folder can tell its own samples from anyone else's.
    static let sampleDirectoryKey = "directory"

    static func postDidWriteSample(in directory: URL) {
        NotificationCenter.default.post(name: didWriteSample, object: nil, userInfo: [sampleDirectoryKey: directory])
    }

    /// Prefix of every per-process capture sample directory in the temporary directory.
    static let sampleDirectoryPrefix = "ThawCaptureDiagnostics-"

    /// Where sampled crops are written for a given process identifier: a folder in the temporary directory.
    static func sampleDirectory(forProcessIdentifier pid: pid_t) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("\(sampleDirectoryPrefix)\(pid)", isDirectory: true)
    }

    /// Where sampled crops are written: a folder per process in the temporary folder.
    static var sampleDirectory: URL {
        sampleDirectory(forProcessIdentifier: ProcessInfo.processInfo.processIdentifier)
    }

    /// Validates that `url` is a confined `file://` direct child of `tempRoot` starting with `prefix`.
    /// When `requireExistingDirectory` is true, also opens it with `O_DIRECTORY | O_NOFOLLOW` and verifies ownership.
    static func validatedSampleDirectory(
        _ url: URL,
        in tempRoot: URL = FileManager.default.temporaryDirectory,
        prefix: String = sampleDirectoryPrefix,
        requireExistingDirectory: Bool = true
    ) -> URL? {
        guard url.isFileURL, tempRoot.isFileURL else { return nil }
        let rawComponents = url.pathComponents
        guard !rawComponents.contains(".."), !rawComponents.contains(".") else { return nil }

        let standardized = url.standardizedFileURL
        let rootStandardized = tempRoot.standardizedFileURL
        guard normalizedTempPath(standardized.deletingLastPathComponent()) == normalizedTempPath(rootStandardized) else {
            return nil
        }
        let leaf = standardized.lastPathComponent
        guard !leaf.isEmpty, leaf.hasPrefix(prefix), !leaf.contains("/"), !leaf.contains("\0") else {
            return nil
        }

        let resolvedTarget = rootStandardized.appendingPathComponent(leaf, isDirectory: true)
        if !requireExistingDirectory {
            guard !isSymlinkOrNonDirectoryIfPresent(resolvedTarget) else { return nil }
            return resolvedTarget
        }
        return verifyExistingSampleDirectory(leaf: leaf, in: rootStandardized)
    }

    private static func verifyExistingSampleDirectory(leaf: String, in rootStandardized: URL) -> URL? {
        let rootFD = open(rootStandardized.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard rootFD >= 0 else { return nil }
        defer { close(rootFD) }

        let dirFD = openat(rootFD, leaf, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dirFD >= 0 else { return nil }
        defer { close(dirFD) }

        guard DiagnosticLogger.validateOwnedDirectory(dirFD) else { return nil }
        // Confirm the kernel path of the opened directory descriptor still matches `leaf` inside `tempRoot`.
        // macOS LaunchServices has no fd-based Finder reveal API, so callers open the verified URL immediately.
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(dirFD, F_GETPATH, &pathBuffer) == 0 else { return nil }
        let bytes = pathBuffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        guard let path = String(bytes: bytes, encoding: .utf8) else { return nil }
        let verifiedURL = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        guard normalizedTempPath(verifiedURL.deletingLastPathComponent()) == normalizedTempPath(rootStandardized),
              verifiedURL.lastPathComponent == leaf
        else { return nil }
        return verifiedURL
    }

    private static func isSymlinkOrNonDirectoryIfPresent(_ url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return errno != ENOENT }
        return (st.st_mode & S_IFMT) != S_IFDIR || st.st_uid != getuid()
    }

    private static func normalizedTempPath(_ url: URL) -> String {
        let path = url.path
        if path.hasPrefix("/private/var/") || path.hasPrefix("/private/tmp/") || path == "/private/tmp" {
            return String(path.dropFirst("/private".count))
        }
        return path
    }

    /// Records the cached crop after background removal to distinguish separation failures from other pixel pollution.
    static func recordCleaned(
        _ image: CGImage,
        item: MenuBarItem,
        source: String,
        isEnabled: Bool = DiagnosticLogger.shared.isEnabled,
        directory: URL = sampleDirectory
    ) {
        guard isEnabled,
              image.width <= 512, image.height <= 128,
              let sample = cleanedSamples.withLock({ $0.reserve(for: "\(item.ownerPID):\(item.uniqueIdentifier)") })
        else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("cleaned-\(sample).png")
            guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                return
            }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { return }
            postDidWriteSample(in: directory)
            let summary = CropSummary(source: .init(rawValue: source), presence: image.glyphPresenceOverNearUniformBackground())
            log.info("[CapturePixelTrace] cleaned slot=\(Int(sample)) \(summary.logToken)")
        } catch {
            log.debug("[CapturePixelTrace] could not save cleaned crop: \(DiagnosticLogger.errorCode(error))")
        }
    }

    static func shouldCompareFrame(
        ownerPID: pid_t,
        identity: String,
        isEnabled: Bool = DiagnosticLogger.shared.isEnabled
    ) -> Bool {
        guard isEnabled else { return false }
        return frameSamples.withLock { $0.reserve(for: "\(ownerPID):\(identity)") != nil }
    }

    /// Keep a few raw item crops so geometry failures can be distinguished
    /// from background-removal failures without recording the whole display.
    static func record(
        _ image: CGImage,
        item: MenuBarItem,
        bounds: CGRect,
        source: String,
        isEnabled: Bool = DiagnosticLogger.shared.isEnabled,
        directory: URL = sampleDirectory
    ) {
        guard isEnabled,
              image.width <= 512, image.height <= 128
        else { return }
        let key = "\(item.ownerPID):\(item.uniqueIdentifier)"
        let sample = pixelSamples.withLock { $0.reserve(for: key) }
        guard let sample else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("crop-\(sample).png")
            guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                return
            }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { return }
            postDidWriteSample(in: directory)
            let summary = CropSummary(source: .init(rawValue: source), presence: image.glyphPresenceOverNearUniformBackground())
            log.info("[CapturePixelTrace] crop slot=\(Int(sample)) size=\(Double(bounds.width))x\(Double(bounds.height)) \(summary.logToken)")
        } catch {
            log.debug("[CapturePixelTrace] could not save crop: \(DiagnosticLogger.errorCode(error))")
        }
    }
}
