//
//  UpdateReleaseTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

nonisolated enum UpdateFixture {
    static let digest = "sha256:" + String(repeating: "a", count: 64)

    static func release(_ version: String, preview: Bool = false, draft: Bool = false) -> String {
        let name = "Rebrab-\(version).dmg"
        let url = "https://github.com/amanthanvi/rebrab/releases/download/v\(version)/\(name)"
        return """
        {"tag_name":"v\(version)","prerelease":\(preview),"draft":\(draft),"body":"Release notes","assets":[
        {"name":"\(name)","size":1234,"state":"uploaded","digest":"\(digest)","browser_download_url":"\(url)"}
        ]}
        """
    }

    static func latest(_ releases: [String], installed: String = "1.1.0", channel: UpdateChannel = .stableOnly) throws -> UpdateRelease? {
        try UpdateRelease.latest(in: Data("[\(releases.joined(separator: ","))]".utf8), installed: installed, channel: channel)
    }
}

@Suite("Software release selection")
struct UpdateReleaseTests {
    @Test("The newest version wins numerically, independent of the API's order")
    func newest() throws {
        let releases = [
            UpdateFixture.release("1.2.0"),
            UpdateFixture.release("1.11.0"),
            UpdateFixture.release("1.15.0-beta.1", preview: true),
            UpdateFixture.release("1.12.0", preview: true),
            UpdateFixture.release("2.0.0", draft: true),
            UpdateFixture.release("1.9.9"),
        ]
        let release = try #require(try UpdateFixture.latest(releases))
        #expect(release.version == "1.11.0")
        #expect(release.notes == "Release notes")
        #expect(release.fileName == "Rebrab-1.11.0.dmg")
        #expect(release.page.absoluteString == "https://github.com/amanthanvi/rebrab/releases/tag/v1.11.0")
        #expect(try UpdateFixture.latest(releases, channel: .includingPreviews)?.version == "1.15.0-beta.1")
        #expect(try UpdateFixture.latest(releases, installed: "1.11.0") == nil)
        #expect(try UpdateFixture.latest(releases, installed: "2.0.0", channel: .includingPreviews) == nil)
    }

    @Test("An unmarked preview cannot enter stable, and final releases supersede previews")
    func previewOrder() throws {
        let versions = ["2.0.0-alpha.9", "2.0.0-beta.1", "2.0.0-beta.11", "2.0.0-rc.2", "2.0.0"]
        let releases = versions.map { UpdateFixture.release($0) }
        #expect(try UpdateFixture.latest(Array(releases.dropLast())) == nil)
        for index in versions.indices.dropFirst() {
            let earlier = Array(releases[...index])
            let found = try UpdateFixture.latest(earlier, installed: versions[index - 1], channel: .includingPreviews)
            #expect(found?.version == versions[index])
        }
    }

    @Test("Invalid, overflowing and path-like tags are refused", arguments: [
        "0.0", "01.0.0", "2.0.0\n", "2.0.0-", "2.0.0-beta.001", "2.0.-1", "2.0.0/../app", "2.0.0?foo", "9999999999999999999999.0.0",
    ])
    func invalidVersion(_ version: String) {
        #expect(UpdateVersion(version) == nil)
    }

    @Test("The selected asset must match its tag, canonical URL, upload state, size and SHA-256")
    func invalidAsset() {
        let release = UpdateFixture.release("2.0.0")
        for (original, changed) in [
            ("github.com", "github.com.example"), ("https://", "http://"), ("amanthanvi", "another"),
            ("/download/v2.0.0", "/download/v1.1.0"), (".dmg", ".pkg"), ("uploaded", "new"),
            (UpdateFixture.digest, "sha256:ab"), ("sha256:", "sha512:"), ("1234", "0"), ("1234", "999999999"),
        ] {
            let invalid = release.replacingOccurrences(of: original, with: changed)
            #expect(throws: UpdateFailure.metadata) { try UpdateFixture.latest([invalid, UpdateFixture.release("1.2.0")]) }
        }
        #expect(throws: UpdateFailure.metadata) { try UpdateFixture.latest([release], installed: "unknown") }
        #expect(throws: UpdateFailure.metadata) { try UpdateFixture.latest([release, release]) }
    }
}
