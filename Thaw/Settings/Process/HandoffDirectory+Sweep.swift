//
//  HandoffDirectory+Sweep.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation

/// The sweep at launch (#428, design r3 §6, r6 §3, r7 §1): it removes the handoff directories that hosts no longer running left
/// behind, as release would have. It never creates the parent, and a missing one is a no-op.
nonisolated extension HandoffDirectory {
    /// Whether a process is running: anything but `ESRCH` counts as alive, so a directory is kept when in doubt.
    static func isProcessAlive(_ pid: pid_t) -> Bool {
        !(kill(pid, 0) == -1 && errno == ESRCH)
    }

    /// Removes each `<pid>-<UUID>` directory under `root/rebrab-link` whose PID isn't this process's and isn't alive: an
    /// acceptable directory of ownerUID's by `fstatat(NOFOLLOW)`, opened `O_DIRECTORY | O_NOFOLLOW` as the same file, its
    /// `import-<UUID>` files removed, and then the name through `removeDirectoryIfUnchanged` with the opened directory's identity.
    /// Anything else in it keeps it. `beforeRemoving` runs before that final removal (tests swap the name there). Returns how
    /// many directories it removed.
    @discardableResult
    static func sweep(
        root: URL,
        currentPID: pid_t = getpid(),
        ownerUID: uid_t = getuid(),
        isAlive: (pid_t) -> Bool = isProcessAlive,
        beforeRemoving: (Int32, String) -> Void = { _, _ in }
    ) -> Int {
        guard let parentFD = try? openParent(root: root, ownerUID: ownerUID, creating: false) else { return 0 }
        defer { Darwin.close(parentFD) }
        var removedCount = 0
        for name in entryNames(in: parentFD) {
            guard let parsed = parseLeafName(name), parsed.pid != currentPID, !isAlive(parsed.pid) else { continue }
            var named = stat()
            guard fstatat(parentFD, name, &named, AT_SYMLINK_NOFOLLOW) == 0, isAcceptableDirectory(named, ownerUID: ownerUID) else { continue }
            let dirFD = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard dirFD >= 0 else { continue }
            defer { Darwin.close(dirFD) }
            var opened = stat()
            guard fstat(dirFD, &opened) == 0, Identity(named) == Identity(opened), isAcceptableDirectory(opened, ownerUID: ownerUID) else { continue }
            removeHandoffFiles(in: dirFD, ownerUID: ownerUID)
            beforeRemoving(parentFD, name)
            if removeDirectoryIfUnchanged(parentFD: parentFD, name: name, recorded: Identity(opened), ownerUID: ownerUID) {
                removedCount += 1
            }
        }
        if removedCount > 0 { diagLog.info("Removed \(removedCount) handoff directories left by hosts that have quit") }
        return removedCount
    }
}
