//
//  HandoffDirectoryTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation
import Testing
@testable import Thaw

/// A throwaway root for the handoff directory, never the real temporary folder's `rebrab-link`: removed with everything in it
/// (permissions restored first) when the test lets go of it.
final class HandoffScratch {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("handoff-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }

    deinit {
        if let walker = FileManager.default.enumerator(atPath: root.path) {
            for case let path as String in walker {
                fchmodat(AT_FDCWD, root.appendingPathComponent(path).path, 0o700, AT_SYMLINK_NOFOLLOW)
            }
        }
        try? FileManager.default.removeItem(at: root)
    }

    var parent: URL {
        root.appendingPathComponent(HandoffDirectory.parentName, isDirectory: true)
    }

    func leaf(_ name: String) -> URL {
        parent.appendingPathComponent(name, isDirectory: true)
    }

    func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    /// A regular file at url with contents and mode.
    @discardableResult
    func file(_ url: URL, _ contents: String = "{}", mode: mode_t = 0o600) -> URL {
        FileManager.default.createFile(atPath: url.path, contents: Data(contents.utf8), attributes: [.posixPermissions: mode])
        return url
    }

    func contents(_ url: URL) -> String? {
        (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Moves the name away and puts an empty `0700` directory of ours, which passes every check, in its place.
    func replaceWithAcceptableDirectory(_ url: URL) {
        rename(url.path, url.path + ".moved")
        mkdir(url.path, 0o700)
    }
}

@MainActor
@Suite("Settings link handoff directory", .serialized, .windowsOffDesktop)
struct HandoffDirectoryTests {
    private let scratch: HandoffScratch

    init() throws {
        scratch = try HandoffScratch()
    }

    private func mode(_ url: URL) -> mode_t {
        var info = stat()
        lstat(url.path, &info)
        return info.st_mode & 0o777
    }

    @Test("Names are parsed strictly, and the checks are pure")
    func namesAndChecks() throws {
        let token = UUID()
        let parsed = try #require(HandoffDirectory.parseLeafName(HandoffDirectory.leafName(hostPID: 42, token: token)))
        #expect(parsed.pid == 42 && parsed.token == token)
        for malformed in ["042-\(token.uuidString)", "0-\(token.uuidString)", "-1-\(token.uuidString)", "42-\(token.uuidString.lowercased())", "42-x", "42"] {
            #expect(HandoffDirectory.parseLeafName(malformed) == nil, "\(malformed)")
        }
        #expect(HandoffDirectory.isHandoffFileName(HandoffDirectory.fileName(token)))
        #expect(!HandoffDirectory.isHandoffFileName("import-\(token.uuidString.lowercased())") && !HandoffDirectory.isHandoffFileName("notes"))
        #expect(HandoffDirectory.isAcceptable(mode: 0o700, uid: 501, ownerUID: 501))
        #expect(!HandoffDirectory.isAcceptable(mode: 0o700, uid: 502, ownerUID: 501), "another user's")
        #expect(!HandoffDirectory.isAcceptable(mode: 0o750, uid: 501, ownerUID: 501) && !HandoffDirectory.isAcceptable(mode: 0o701, uid: 501, ownerUID: 501))
    }

    @Test("The host makes a private parent and a private generation directory named by its PID and token")
    func createsPrivateDirectories() throws {
        let token = UUID()
        let made = try HandoffDirectory.create(root: scratch.root, hostPID: 4242, makeToken: { token })
        #expect(made.token == token && made.leafName == "4242-\(token.uuidString)" && made.ownsDirectory)
        #expect(mode(scratch.parent) == 0o700 && mode(scratch.leaf(made.leafName)) == 0o700)
        #expect(made.dirFD >= 0 && made.parentFD >= 0)
    }

    @Test("A name that already exists is rejected and retried once with a new token, then the setup fails closed")
    func existingNameIsRetriedOnce() throws {
        let first = UUID(), second = UUID()
        _ = try HandoffDirectory.create(root: scratch.root, hostPID: 4242, makeToken: { first })
        let marker = scratch.file(scratch.leaf("4242-\(first.uuidString)").appendingPathComponent("marker"))
        var tokens = [first, second]
        let made = try HandoffDirectory.create(root: scratch.root, hostPID: 4242, makeToken: { tokens.removeFirst() })
        #expect(made.token == second, "the token that succeeded")
        #expect(scratch.exists(marker), "the existing directory is untouched")
        var calls = 0
        #expect(throws: HandoffDirectory.Failure.setup(EEXIST)) {
            try HandoffDirectory.create(root: self.scratch.root, hostPID: 4242, makeToken: { calls += 1; return first })
        }
        #expect(calls == 2, "one retry, no more")
        calls = 0
        chmod(scratch.parent.path, 0o500)
        defer { chmod(scratch.parent.path, 0o700) }
        #expect(throws: HandoffDirectory.Failure.setup(EACCES)) {
            try HandoffDirectory.create(root: self.scratch.root, makeToken: { calls += 1; return UUID() })
        }
        #expect(calls == 1, "any other failure isn't retried")
    }

    @Test("A parent that isn't a private directory of ours fails closed and is left as it is")
    func unacceptableParentFailsClosed() throws {
        #expect(throws: HandoffDirectory.Failure.parent(EPERM)) {
            try HandoffDirectory.create(root: self.scratch.root, ownerUID: getuid() + 1)
        }
        chmod(scratch.parent.path, 0o755)
        #expect(throws: HandoffDirectory.Failure.parent(EPERM)) { try HandoffDirectory.create(root: self.scratch.root) }
        #expect(mode(scratch.parent) == 0o755, "left as it is")
        rmdir(scratch.parent.path)
        let elsewhere = scratch.root.appendingPathComponent("elsewhere")
        mkdir(elsewhere.path, 0o700)
        symlink(elsewhere.path, scratch.parent.path)
        let linked = #expect(throws: HandoffDirectory.Failure.self) { try HandoffDirectory.create(root: self.scratch.root) }
        if case .parent = linked {} else { Issue.record("a symlinked parent fails as the parent: \(String(describing: linked))") }
    }

    @Test("A setup whose name is replaced fails closed and leaves the replacement, though it passes every check")
    func replacedSetupLeavesTheReplacement() throws {
        var leaf: URL?
        #expect(throws: HandoffDirectory.Failure.self) {
            try HandoffDirectory.create(root: self.scratch.root, beforeOpening: { _, name in
                leaf = self.scratch.leaf(name)
                self.scratch.replaceWithAcceptableDirectory(self.scratch.leaf(name))
            })
        }
        let replaced = try #require(leaf)
        #expect(scratch.exists(replaced), "the replacement, an empty 0700 directory of ours, stays")
        #expect(scratch.exists(URL(fileURLWithPath: replaced.path + ".moved")))
    }

    @Test("A directory that isn't acceptable when it's recorded or opened fails the setup and is left")
    func unacceptableAfterMakingRemovesNothing() throws {
        var leaves: [URL] = []
        #expect(throws: HandoffDirectory.Failure.setup(EPERM), "loosened before its identity is recorded") {
            try HandoffDirectory.create(root: self.scratch.root, afterMaking: { _, name in
                leaves.append(self.scratch.leaf(name))
                chmod(self.scratch.leaf(name).path, 0o755)
            })
        }
        #expect(throws: HandoffDirectory.Failure.setup(EPERM), "loosened when recorded, tightened again before the open") {
            try HandoffDirectory.create(root: self.scratch.root, afterMaking: { _, name in
                leaves.append(self.scratch.leaf(name))
                chmod(self.scratch.leaf(name).path, 0o755)
            }, beforeOpening: { _, name in
                chmod(self.scratch.leaf(name).path, 0o700)
            })
        }
        #expect(throws: HandoffDirectory.Failure.setup(EPERM), "loosened after its identity is recorded") {
            try HandoffDirectory.create(root: self.scratch.root, beforeOpening: { _, name in
                leaves.append(self.scratch.leaf(name))
                chmod(self.scratch.leaf(name).path, 0o755)
            })
        }
        #expect(leaves.count == 3 && leaves.allSatisfy(scratch.exists), "none is removed")
    }

    @Test("Release removes the import files and the directory once, and both descriptors read -1")
    func releaseRemovesTheGeneration() throws {
        let made = try HandoffDirectory.create(root: scratch.root)
        let leaf = scratch.leaf(made.leafName)
        let name = HandoffDirectory.fileName(UUID())
        scratch.file(leaf.appendingPathComponent(name))
        #expect(HandoffDirectory.entryNames(in: made.dirFD) == [name])
        #expect(HandoffDirectory.entryNames(in: made.dirFD) == [name], "a second listing of the descriptor sees it too")
        made.release()
        #expect(!scratch.exists(leaf))
        #expect(made.dirFD == -1 && made.parentFD == -1)
        made.release()
        #expect(made.dirFD == -1 && made.parentFD == -1, "a second release does nothing")
    }

    @Test("Release keeps a foreign entry and its directory, and leaves a replaced directory alone")
    func releaseKeepsWhatIsntItsOwn() throws {
        let made = try HandoffDirectory.create(root: scratch.root)
        let leaf = scratch.leaf(made.leafName)
        let foreign = scratch.file(leaf.appendingPathComponent("notes.txt"))
        let handoff = scratch.file(leaf.appendingPathComponent(HandoffDirectory.fileName(UUID())))
        made.release()
        #expect(scratch.exists(foreign) && !scratch.exists(handoff), "only the import file goes")

        let other = try HandoffDirectory.create(root: scratch.root)
        let otherLeaf = scratch.leaf(other.leafName)
        scratch.replaceWithAcceptableDirectory(otherLeaf)
        other.release()
        #expect(scratch.exists(otherLeaf), "the replacement stays")

        let loosened = try HandoffDirectory.create(root: scratch.root)
        chmod(scratch.leaf(loosened.leafName).path, 0o755)
        loosened.release()
        #expect(scratch.exists(scratch.leaf(loosened.leafName)), "a directory loosened since it was made stays")
    }

    @Test("The child opens the host's directory without creating anything, and its release only closes")
    func childOpensAndOnlyCloses() throws {
        let made = try HandoffDirectory.create(root: scratch.root, hostPID: 4242)
        #expect(throws: HandoffDirectory.Failure.setup(ENOENT)) {
            try HandoffDirectory.open(root: self.scratch.root, hostPID: 4243, token: made.token)
        }
        let leaf = scratch.leaf(made.leafName)
        chmod(leaf.path, 0o755)
        #expect(throws: HandoffDirectory.Failure.setup(EPERM), "a loosened directory") {
            try HandoffDirectory.open(root: self.scratch.root, hostPID: 4242, token: made.token)
        }
        chmod(leaf.path, 0o700)
        let linked = UUID()
        symlink(leaf.path, scratch.leaf("4242-\(linked.uuidString)").path)
        #expect(throws: HandoffDirectory.Failure.setup(ENOTDIR), "a symlink to an acceptable directory") {
            try HandoffDirectory.open(root: self.scratch.root, hostPID: 4242, token: linked)
        }
        let opened = try HandoffDirectory.open(root: scratch.root, hostPID: 4242, token: made.token)
        #expect(!opened.ownsDirectory && opened.identity == made.identity)
        opened.release()
        #expect(opened.dirFD == -1 && opened.parentFD == -1)
        #expect(scratch.exists(leaf), "the host's directory stays")
        let elsewhere = try HandoffScratch()
        #expect(throws: HandoffDirectory.Failure.parent(ENOENT)) {
            try HandoffDirectory.open(root: elsewhere.root, hostPID: 4242, token: made.token)
        }
        #expect(!elsewhere.exists(elsewhere.parent), "the child never creates the parent")
    }
}
