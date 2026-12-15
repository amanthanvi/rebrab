//
//  InstanceLock.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Darwin
import Foundation

/// An exclusive advisory lock on a file. The kernel releases it when the process exits, so a copy that
/// crashed never leaves it behind.
nonisolated final class InstanceLock {
    /// Shared by every signed Thaw build, so a release and a debug copy exclude each other. The unsigned
    /// test build has a file of its own, as it never excludes them.
    static var defaultURL: URL {
        defaultURL(bundleIdentifier: Bundle.main.bundleIdentifier)
    }

    static func defaultURL(bundleIdentifier: String?) -> URL {
        let name = bundleIdentifier == SingleInstanceRule.testBundleIdentifier ? "Thaw.test.instance.lock" : "Thaw.instance.lock"
        return URL.applicationSupportDirectory
            .appending(path: "Rebrab", directoryHint: .isDirectory)
            .appending(path: name, directoryHint: .notDirectory)
    }

    let url: URL
    private var descriptor: Int32 = -1

    init(url: URL = InstanceLock.defaultURL) {
        self.url = url
    }

    deinit {
        release()
    }

    var isHeld: Bool {
        descriptor >= 0
    }

    /// Takes the lock without waiting. Taking a lock this object already holds succeeds.
    func tryAcquire() -> SingleInstanceRule.LockState {
        guard descriptor < 0 else { return .acquired }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let file = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard file >= 0 else { return .unavailable }
        guard flock(file, LOCK_EX | LOCK_NB) == 0 else {
            let failure = errno
            close(file)
            return failure == EWOULDBLOCK ? .heldElsewhere : .unavailable
        }
        descriptor = file
        return .acquired
    }

    func release() {
        guard descriptor >= 0 else { return }
        flock(descriptor, LOCK_UN)
        close(descriptor)
        descriptor = -1
    }
}
