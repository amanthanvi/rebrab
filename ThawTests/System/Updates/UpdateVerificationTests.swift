//
//  UpdateVerificationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Synchronization
import Testing
@testable import Thaw

@Suite("Software update trust boundaries")
struct UpdateVerificationTests {
    @Test("No cookies, credentials, cache, identifier or API redirect")
    func session() throws {
        let configuration = UpdateNetwork.configuration(timeout: 45)
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.urlCredentialStorage == nil)
        #expect(configuration.urlCache == nil)
        #expect(configuration.httpShouldSetCookies == false)
        #expect(configuration.timeoutIntervalForResource == 45)
        let url = try #require(UpdateNetwork.releases)
        #expect(url.absoluteString == "https://api.github.com/repos/amanthanvi/rebrab/releases?per_page=100")
        let request = UpdateNetwork.request(url, accepts: "application/vnd.github+json")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Rebrab")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.httpBody == nil)
        #expect(UpdateNetwork.Transfer().follow(request) == nil)
    }

    @Test("Only image downloads can follow the GitHub release asset destination")
    func redirects() throws {
        let address = "https://release-assets.githubusercontent.com/github-production-release-asset/1234/image?example"
        var request = try URLRequest(url: #require(URL(string: address)))
        request.setValue("origin", forHTTPHeaderField: "Cookie")
        request.setValue("origin", forHTTPHeaderField: "Authorization")
        #expect(UpdateNetwork.Transfer().follow(request) == nil)
        let transfer = UpdateNetwork.Transfer(imageSize: 1234)
        let allowed = try #require(transfer.follow(request))
        #expect(allowed.url == request.url)
        #expect(allowed.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(allowed.value(forHTTPHeaderField: "Authorization") == nil)
        for (pattern, replacement) in [
            ("https:", "http:"), ("https://", "file:///"), ("https://", "https://someone:secret@"),
            (".com/", ".com.invalid/"), (".com/", ".com:8080/"), ("github-production-release-asset", "other"),
            ("release-assets", "raw"), ("?example", "#fragment"),
        ] {
            let target = try #require(URL(string: address.replacingOccurrences(of: pattern, with: replacement)))
            #expect(transfer.follow(URLRequest(url: target)) == nil)
        }
    }

    private func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).dmg")
    }

    private func fixture() throws -> UpdateRelease {
        let digest = "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        let record = UpdateFixture.release("1.2.0")
            .replacingOccurrences(of: UpdateFixture.digest, with: digest)
            .replacingOccurrences(of: "1234", with: "3")
        return try #require(try UpdateFixture.latest([record]))
    }

    @Test("An unsigned image cannot pass the disk or app signature requirement, even with a matching digest")
    func unsigned() async throws {
        let release = try fixture()
        let destination = temporaryFile()
        defer { try? FileManager.default.removeItem(at: destination) }
        await #expect(throws: UpdateFailure.verification) {
            try await UpdateArtifact.prepare(release, destination: destination, download: { _, disk in
                try Data("abc".utf8).write(to: disk)
                #expect(throws: UpdateFailure.verification) { try UpdateVerifier.verifySignature(disk, isDisk: false) }
            })
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test("A different size, a changed byte or a change during verification blocks publication")
    func corruption() async throws {
        let release = try fixture()
        let destination = temporaryFile()
        defer { try? FileManager.default.removeItem(at: destination) }
        for text in ["not three bytes", "abd", "abc"] {
            await #expect(throws: UpdateFailure.verification) {
                try await UpdateArtifact.prepare(
                    release,
                    destination: destination,
                    download: { _, disk in try Data(text.utf8).write(to: disk) },
                    verify: { disk, _ in
                        #expect(text == "abc")
                        try Data("xyz".utf8).write(to: disk)
                    }
                )
            }
            #expect(!FileManager.default.fileExists(atPath: destination.path))
        }
    }

    @Test("A file created after choosing a destination survives and the staged image is removed")
    func exclusive() async throws {
        let release = try fixture()
        let destination = temporaryFile()
        defer { try? FileManager.default.removeItem(at: destination) }
        let artifact = try await UpdateArtifact.prepare(
            release,
            destination: destination,
            download: { _, disk in try Data("abc".utf8).write(to: disk) },
            verify: { _, _ in }
        )
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        try Data("existing".utf8).write(to: destination)
        #expect(throws: UpdateFailure.save) { try artifact.publish() }
        #expect(try Data(contentsOf: destination) == Data("existing".utf8))
        #expect(!FileManager.default.fileExists(atPath: artifact.file.path))
    }

    @MainActor
    @Test("Only an explicit request after discovery can save an image, and quarantine survives")
    func handoff() async throws {
        let release = try fixture()
        let destination = temporaryFile()
        defer { try? FileManager.default.removeItem(at: destination) }
        let name = ScratchDefaults.name("UpdateVerificationTests")
        let store = try #require(UserDefaults(suiteName: name))
        defer { ScratchDefaults.remove(name) }
        let center = UpdateCenter(
            store: store,
            installed: "1.1.0",
            discover: { _, _ in release },
            prepare: { result, url in
                try await UpdateArtifact.prepare(
                    result,
                    destination: url,
                    download: { _, disk in try Data("abc".utf8).write(to: disk) },
                    verify: { _, result in #expect(result.version == "1.2.0") }
                )
            }
        )
        defer { center.stop() }
        #expect(center.download(release, to: destination) == nil)
        await center.check()?.value
        #expect(center.state == .available(release))
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        let task = try #require(center.download(release, to: destination))
        #expect(center.state == .downloading)
        #expect(center.download(release, to: destination) == nil)
        await task.value
        #expect(center.state == .saved(destination))
        #expect(try Data(contentsOf: destination) == Data("abc".utf8))
        #expect(getxattr(destination.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW) > 0)
    }

    @Test("Only the original two public image hashes may declare the old project name")
    func legacySignedMetadata() {
        let canonical = "https://github.com/amanthanvi/rebrab"
        let original = canonical + "-macos"
        for (version, digest) in [
            ("1.0.0", "017b6e9ba45ab5246952c8812daf6e9885d2aace3fd75f0bb5b8444a2c555ca1"),
            ("1.1.0", "7ad033a628863871ba63369b21e8c8b7c4e3ec809b21904b035d260fa845f7aa"),
        ] {
            #expect(UpdateVerifier.acceptsRepository(original, version: version, digest: digest))
            #expect(!UpdateVerifier.acceptsRepository(original, version: version, digest: digest + "0"))
            #expect(!UpdateVerifier.acceptsRepository(original, version: "1.2.0", digest: digest))
            #expect(!UpdateVerifier.acceptsRepository(nil, version: version, digest: digest))
            #expect(!UpdateVerifier.acceptsRepository("https://github.com/another/rebrab", version: version, digest: digest))
        }
        #expect(UpdateVerifier.acceptsRepository(canonical, version: "1.2.0", digest: "new"))
    }

    @Test("A mounted image needs exactly the app and Applications link, a compatible OS and the signed tag version")
    func mountedBundle() throws {
        let manager = FileManager.default
        let mount = manager.temporaryDirectory.appending(path: UUID().uuidString)
        let app = mount.appending(path: "Rebrab.app")
        let link = mount.appending(path: "Applications")
        try manager.createDirectory(at: app.appending(path: "Contents"), withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: mount) }
        #expect(throws: UpdateFailure.verification) { try UpdateVerifier.payload(at: mount) }
        try manager.createSymbolicLink(atPath: link.path, withDestinationPath: "/Applications")
        #expect(try UpdateVerifier.payload(at: mount).path == app.path)
        // The SDK and the OS hosting these unsigned tests can have different versions.
        // Keep identity failures independent of compatibility on every runner.
        let host = ProcessInfo.processInfo.operatingSystemVersion
        let hostVersion = "\(host.majorVersion).\(host.minorVersion).\(host.patchVersion)"
        func write(_ id: String = "com.amanthanvi.rebrab", minimum: String? = nil, executable: String = "Rebrab") throws {
            let info: [String: Any] = [
                "CFBundleIdentifier": id, "CFBundleShortVersionString": "1.2.0", "LSMinimumSystemVersion": minimum ?? hostVersion,
                "CFBundleExecutable": executable, "CFBundlePackageType": "APPL", "LSUIElement": true,
                "RebrabAppGroup": "3SW53F7NYJ.com.amanthanvi.rebrab", "ThawRepositoryURL": "https://github.com/amanthanvi/rebrab",
            ]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: app.appending(path: "Contents/Info.plist"))
        }
        try write()
        try UpdateVerifier.checkBundle(app, version: "1.2.0", digest: "test")
        #expect(throws: UpdateFailure.verification) { try UpdateVerifier.checkBundle(app, version: "1.3.0", digest: "test") }
        try write("com.amanthanvi.rebrab.dev")
        #expect(throws: UpdateFailure.verification) { try UpdateVerifier.checkBundle(app, version: "1.2.0", digest: "test") }
        try write(executable: "Rebrab Dev")
        #expect(throws: UpdateFailure.verification) { try UpdateVerifier.checkBundle(app, version: "1.2.0", digest: "test") }
        try write(minimum: "27.2")
        if (host.majorVersion, host.minorVersion) >= (27, 2) {
            try UpdateVerifier.checkBundle(app, version: "1.2.0", digest: "test")
        } else {
            #expect(throws: UpdateFailure.verification) { try UpdateVerifier.checkBundle(app, version: "1.2.0", digest: "test") }
        }
        let nextPatch = "\(host.majorVersion).\(host.minorVersion).\(host.patchVersion + 1)"
        for value in [nextPatch, "99.0", "27.2.x", "unknown"] {
            try write(minimum: value)
            #expect(throws: UpdateFailure.verification) { try UpdateVerifier.checkBundle(app, version: "1.2.0", digest: "test") }
        }
        try Data().write(to: mount.appending(path: "Unexpected.pkg"))
        #expect(throws: UpdateFailure.verification) { try UpdateVerifier.payload(at: mount) }
    }
}

extension UpdateVerificationTests {
    enum StopReason: CaseIterable {
        case quit, cancel, close, channel, busyDisk
    }

    /// Hold a synthetic detach open after verification. The real staged file must outlive it.
    private final class Staging: Sendable {
        let resume = AsyncStream<Void>.makeStream()
        let disk = Mutex<URL?>(nil)
        let detaching = Mutex(false)
        let detached = Mutex(false)

        func prepare(_ release: UpdateRelease, to url: URL, busy: Bool) async throws -> UpdateArtifact {
            let mount = UpdateMount { [self] arguments in
                guard arguments.first == "detach" else { return }
                detaching.withLock { $0 = true }
                for await _ in resume.stream {}
                try Task.checkCancellation()
                if busy { throw CocoaError(.fileWriteUnknown) }
                detached.withLock { $0 = true }
            }
            return try await UpdateArtifact.prepare(
                release,
                destination: url,
                download: { [self] _, url in
                    try Data("abc".utf8).write(to: url)
                    disk.withLock { $0 = url }
                },
                verify: { disk, _ in try await mount.inspect(disk) { _ in } }
            )
        }
    }

    @MainActor
    @Test("A normal exit waits through cancellation, detach and staged file cleanup", arguments: StopReason.allCases)
    func shutdown(reason: StopReason) async throws {
        let release = try fixture()
        let destination = temporaryFile()
        defer { try? FileManager.default.removeItem(at: destination) }
        let name = ScratchDefaults.name("UpdateShutdown")
        let store = try #require(UserDefaults(suiteName: name))
        defer { ScratchDefaults.remove(name) }
        let staging = Staging()
        defer { staging.resume.continuation.finish() }
        let center = UpdateCenter(
            store: store,
            installed: "1.1.0",
            discover: { _, _ in release },
            prepare: { try await staging.prepare($0, to: $1, busy: reason == .busyDisk) }
        )
        await center.check()?.value
        let request = try #require(center.download(release, to: destination))
        try #require(try await eventually { staging.detaching.withLock { $0 } })
        switch reason {
        case .quit: break
        case .cancel, .busyDisk: center.cancel()
        case .close: center.windowWillClose(Notification(name: .init("WindowClosed")))
        case .channel: center.select(.includingPreviews)
        }
        var replies = 0
        let reply = center.terminationReply { replies += 1 }
        #expect(reply == .terminateLater)
        let cleanup = try #require(center.stop())
        #expect(request.isCancelled)
        #expect(center.state == .cancelling)
        #expect(center.check() == nil)
        #expect(replies == 0)
        let disk = try #require(staging.disk.withLock { $0 })
        #expect(FileManager.default.fileExists(atPath: disk.path))
        staging.resume.continuation.finish()
        await cleanup.value
        #expect(try await eventually { replies == 1 })
        #expect(staging.detached.withLock { $0 } == (reason != .busyDisk))
        #expect(!FileManager.default.fileExists(atPath: disk.path))
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(center.state == (reason == .busyDisk ? .failed(.detach) : .idle))
        #expect(center.stop() == nil)
    }
}
