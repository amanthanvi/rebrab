//
//  UpdateNetworkTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

@Suite("Software update HTTP responses")
struct UpdateNetworkTests {
    private func network(_ stub: URLProtocol.Type) -> UpdateNetwork {
        UpdateNetwork { timeout in
            let configuration = UpdateNetwork.configuration(timeout: timeout)
            configuration.protocolClasses = [stub]
            return URLSession(configuration: configuration)
        }
    }

    @Test("A normal feed and exact-size image arrive at the staging file")
    func staged() async throws {
        let service = network(UpdateStub.self)
        let found = try await service.latest(installed: "1.1.0", channel: .stableOnly)
        let release = try #require(found)
        #expect(release.version == "1.2.0")
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try await service.download(release, to: file)
        #expect(try Data(contentsOf: file).count == release.size)
    }

    @Test("An HTTP error, an oversized feed or a truncated image is a failure")
    func refused() async throws {
        for stub in [UpdateUnavailable.self, UpdateOversized.self] as [URLProtocol.Type] {
            await #expect(throws: UpdateFailure.metadata) {
                try await network(stub).latest(installed: "1.1.0", channel: .stableOnly)
            }
        }
        let release = try #require(try UpdateFixture.latest([UpdateFixture.release("1.2.0")]))
        let destination = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destination) }
        await #expect(throws: UpdateFailure.download) {
            try await network(UpdateTruncated.self).download(release, to: destination)
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }
}

private nonisolated class UpdateStub: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    var code: Int { 200 }
    var count: Int { 1234 }

    override func startLoading() {
        guard let url = request.url else { return }
        let data = url == UpdateNetwork.releases ? Data("[\(UpdateFixture.release("1.2.0"))]".utf8) : Data(count: count)
        let headers = ["Content-Length": String(max(data.count, count))]
        let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

private nonisolated final class UpdateUnavailable: UpdateStub {
    override var code: Int { 503 }
}

private nonisolated final class UpdateOversized: UpdateStub {
    override var count: Int { UpdateNetwork.metadataLimit + 1 }
}

private nonisolated final class UpdateTruncated: UpdateStub {
    override var count: Int { 1024 }
}
