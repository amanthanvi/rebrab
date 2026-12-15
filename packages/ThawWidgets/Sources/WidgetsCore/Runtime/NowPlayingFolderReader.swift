//
//  NowPlayingFolderReader.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

/// Watches the host's Caches folder and reads the file in it, off the main actor.
///
/// The source's handler, every `lstat` and every read run on **one serial queue** (shared by every reader, so a stop never
/// waits on a stalled mount from the main thread), and each result carries a number in the order it was read, so a late one
/// can't replace a newer. While the folder is missing a source on `~/Library/Caches` waits for it: **that source is made
/// first, and then the folder is looked for once more by opening it** (never by `access()`, which follows a link and doesn't
/// need a directory, so it could take the Caches source away for a folder that then won't open). If the folder opens, the
/// Caches source is replaced by the folder's. **Every time a source is made, the file is read once straight after**, and the
/// first wake after it always reads.
final class NowPlayingFolderReader: @unchecked Sendable {
    typealias Deliver = @Sendable (_ sequence: Int, _ report: NowPlayingReport?) -> Void

    private let fileURL: URL
    private let folderURL: URL
    private let cachesURL: URL
    private let host: NowPlayingReport.Host
    private let deliver: Deliver
    private static let sharedQueue = DispatchQueue(label: "Rebrab widgets now playing reader")
    private var queue: DispatchQueue { Self.sharedQueue }

    // Touched only on `queue`.
    private var source: DispatchSourceFileSystemObject?
    private var watchesFolder = false
    private var isStopped = false
    private var firstWakeReads = false
    private var sequence = 0
    private var lastSignature: Signature?

    private struct Signature: Equatable {
        let inode: UInt64
        let size: Int64
        let seconds: Int
        let nanoseconds: Int
    }

    private let beforeCachesSource: (@Sendable () -> Void)?

    init(
        fileURL: URL,
        host: NowPlayingReport.Host,
        beforeCachesSource: (@Sendable () -> Void)? = nil,
        deliver: @escaping Deliver
    ) {
        self.beforeCachesSource = beforeCachesSource
        self.fileURL = fileURL
        folderURL = fileURL.deletingLastPathComponent()
        cachesURL = fileURL.deletingLastPathComponent().deletingLastPathComponent()
        self.host = host
        self.deliver = deliver
    }

    func start() {
        queue.async { [self] in
            makeSource()
            read(force: true)
        }
    }

    /// Cancels the source, whose handler closes its descriptor. It waits for nothing: a result already on its way is
    /// dropped by the feed's generation guard, and the reader delivers nothing once the queue has run this.
    func stop() {
        queue.async { [self] in
            isStopped = true
            cancelSource()
        }
    }

    // MARK: On the queue

    private func cancelSource() {
        source?.cancel()
        source = nil
    }

    private func openEvents(_ url: URL, directory: Bool) -> Int32 {
        open(url.path, O_EVTONLY | O_NOFOLLOW | O_CLOEXEC | (directory ? O_DIRECTORY : 0))
    }

    /// Makes the one source: the folder's if it opens, else one on Caches, made before the folder is looked for again.
    private func makeSource() {
        cancelSource()
        firstWakeReads = true
        let folder = openEvents(folderURL, directory: true)
        if folder >= 0 {
            install(folder, watchingFolder: true)
            return
        }
        // The folder is gone: wait on ~/Library/Caches for it to come back. The source there is live before the folder is
        // opened again, so a folder made in between wakes it, and one made before it is opened here.
        let caches = openEvents(cachesURL, directory: true)
        if caches >= 0 { install(caches, watchingFolder: false) }
        beforeCachesSource?()
        let late = openEvents(folderURL, directory: true)
        if late >= 0 {
            cancelSource()
            install(late, watchingFolder: true)
        }
    }

    private func install(_ descriptor: Int32, watchingFolder: Bool) {
        watchesFolder = watchingFolder
        let events: DispatchSource.FileSystemEvent = watchingFolder ? [.write, .delete, .rename] : [.write]
        let made = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: events, queue: queue)
        made.setEventHandler { [weak self, weak made] in
            guard let self, let made, !isStopped else { return }
            handle(made.data)
        }
        made.setCancelHandler { close(descriptor) }
        source = made
        made.resume()
    }

    private func handle(_ events: DispatchSource.FileSystemEvent) {
        if watchesFolder, !events.isDisjoint(with: [.delete, .rename]) {
            // The folder went: make the source again and read. The read finds no file, which is how the feed knows the host
            // has to be asked again.
            makeSource()
            read(force: true)
            return
        }
        if !watchesFolder {
            // A wake on Caches: is the folder back as a folder? Only opening it says so. If it opens, the folder is watched
            // (and if it then fails to open again, `makeSource` is back on Caches).
            let probe = openEvents(folderURL, directory: true)
            guard probe >= 0 else { return }
            close(probe)
            makeSource()
            read(force: true)
            return
        }
        let force = firstWakeReads
        firstWakeReads = false
        read(force: force)
    }

    /// Reads the file if it changed, or whatever its signature when `force` is set, and delivers the result in order.
    private func read(force: Bool) {
        guard !isStopped else { return }
        var info = stat()
        var signature: Signature?
        if lstat(fileURL.path, &info) == 0 {
            let modified = info.st_mtimespec
            signature = Signature(inode: UInt64(info.st_ino), size: Int64(info.st_size), seconds: modified.tv_sec, nanoseconds: modified.tv_nsec)
        }
        guard force || signature != lastSignature else { return }
        lastSignature = signature
        sequence += 1
        deliver(sequence, signature == nil ? nil : NowPlayingReport.read(at: fileURL, host: host))
    }
}
