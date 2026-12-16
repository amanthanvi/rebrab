//
//  UpdateNetwork.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Public releases only. No account, cache, persistent cookies or shared credentials.
/// The installed version and channel stay on the Mac.
nonisolated struct UpdateNetwork: Sendable {
    static let live = UpdateNetwork { URLSession(configuration: configuration(timeout: $0)) }
    let makeSession: @Sendable (TimeInterval) -> URLSession

    static let releases = URL(string: "https://api.github.com/repos/amanthanvi/rebrab/releases?per_page=100")
    static let metadataLimit = 2 * 1024 * 1024

    static func configuration(timeout: TimeInterval) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = timeout
        return configuration
    }

    static func request(_ url: URL, accepts: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("Rebrab", forHTTPHeaderField: "User-Agent")
        request.setValue(accepts, forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false
        return request
    }

    @concurrent
    func latest(installed: String, channel: UpdateChannel) async throws -> UpdateRelease? {
        guard let releases = Self.releases else { throw UpdateFailure.metadata }
        let session = makeSession(20)
        defer { session.invalidateAndCancel() }
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(
            for: Self.request(releases, accepts: "application/vnd.github+json"),
            delegate: Transfer()
        )
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url == releases,
              response.expectedContentLength <= Self.metadataLimit
        else { throw UpdateFailure.metadata }
        var data = Data()
        for try await byte in bytes {
            guard data.count < Self.metadataLimit else { throw UpdateFailure.metadata }
            data.append(byte)
        }
        return try UpdateRelease.latest(in: data, installed: installed, channel: channel)
    }

    /// Stage the response only in the caller's private directory. The verifier owns publication.
    @concurrent
    func download(_ release: UpdateRelease, to disk: URL) async throws {
        let session = makeSession(180)
        defer { session.invalidateAndCancel() }
        try Task.checkCancellation()
        let (file, response) = try await session.download(
            for: Self.request(release.download, accepts: "application/octet-stream"),
            delegate: Transfer(imageSize: release.size)
        )
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let url = response.url, url == release.download || Transfer.isAsset(url),
              try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == release.size
        else { throw UpdateFailure.download }
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: file, to: disk)
    }

    /// Reject every metadata redirect. Only a release image may follow GitHub to its asset store.
    final class Transfer: NSObject, URLSessionDownloadDelegate, Sendable {
        let imageSize: Int?

        init(imageSize: Int? = nil) { self.imageSize = imageSize }

        static func isAsset(_ url: URL) -> Bool {
            url.scheme == "https" && url.host() == "release-assets.githubusercontent.com" &&
                url.port == nil && url.user == nil && url.password == nil && url.fragment == nil &&
                url.path().hasPrefix("/github-production-release-asset/")
        }

        func follow(_ request: URLRequest) -> URLRequest? {
            guard imageSize != nil, let url = request.url, Self.isAsset(url) else { return nil }
            return UpdateNetwork.request(url, accepts: "application/octet-stream")
        }

        func urlSession(
            _: URLSession,
            task _: URLSessionTask,
            willPerformHTTPRedirection _: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(follow(request))
        }

        func urlSession(
            _: URLSession,
            downloadTask: URLSessionDownloadTask,
            didWriteData _: Int64,
            totalBytesWritten: Int64,
            totalBytesExpectedToWrite: Int64
        ) {
            guard let imageSize, totalBytesWritten <= imageSize, totalBytesExpectedToWrite <= imageSize else {
                downloadTask.cancel()
                return
            }
        }

        // Clients use the temporary file returned by download(for:delegate:).
        func urlSession(_: URLSession, downloadTask _: URLSessionDownloadTask, didFinishDownloadingTo _: URL) {}
    }
}
