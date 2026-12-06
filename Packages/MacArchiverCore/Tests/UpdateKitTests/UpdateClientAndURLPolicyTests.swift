import Foundation
import os
import Testing
@testable import UpdateKit

private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private static let handlerLock = OSAllocatedUnfairLock<Handler?>(initialState: nil)
    private static let requestsLock = OSAllocatedUnfairLock<[URLRequest]>(initialState: [])

    static func install(_ handler: @escaping Handler) {
        requestsLock.withLock { $0.removeAll() }
        handlerLock.withLock { $0 = handler }
    }

    static var recordedRequests: [URLRequest] {
        requestsLock.withLock { $0 }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requestsLock.withLock { $0.append(request) }
        guard let handler = Self.handlerLock.withLock({ $0 }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        do {
            let (response, data) = try handler(request)
            if (300...399).contains(response.statusCode),
               let location = response.value(forHTTPHeaderField: "Location"),
               let redirectURL = URL(string: location, relativeTo: request.url)?.absoluteURL {
                var redirected = URLRequest(url: redirectURL)
                redirected.httpMethod = request.httpMethod
                redirected.allHTTPHeaderFields = request.allHTTPHeaderFields
                client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
                return
            }

            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty {
                client?.urlProtocol(self, didLoad: data)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@Suite("UpdateURLPolicy & UpdateClient Tests", .serialized)
struct UpdateClientAndURLPolicyTests {
    private static let validReleasePayload = Data("""
    {
      "tag_name": "v0.2.0",
      "name": "Linglong 0.2.0",
      "body": "Release notes",
      "html_url": "https://github.com/wszf/Linglong/releases/tag/v0.2.0",
      "published_at": "2026-12-01T10:00:00Z",
      "draft": false,
      "prerelease": false,
      "assets": [
        {
          "name": "Linglong-0.2.0-macOS-arm64.zip",
          "browser_download_url": "https://github.com/wszf/Linglong/releases/download/v0.2.0/Linglong-0.2.0-macOS-arm64.zip",
          "url": "https://api.github.com/repos/wszf/Linglong/releases/assets/101",
          "size": 12
        },
        {
          "name": "SHA256SUMS.txt",
          "browser_download_url": "https://github.com/wszf/Linglong/releases/download/v0.2.0/SHA256SUMS.txt",
          "url": "https://api.github.com/repos/wszf/Linglong/releases/assets/102",
          "size": 100
        }
      ]
    }
    """.utf8)

    @Test("URL policy allows only GitHub HTTPS domains in production and enforces redirect rules")
    func urlPolicyRules() throws {
        let prod = UpdateURLPolicy.production

        #expect(prod.isAllowed(URL(string: "https://api.github.com/repos/wszf/Linglong/releases/latest")!))
        #expect(prod.isAllowed(URL(string: "https://github.com/wszf/Linglong/releases")!))
        #expect(prod.isAllowed(URL(string: "https://objects.githubusercontent.com/some/file")!))
        #expect(prod.isAllowed(URL(string: "https://release-assets.githubusercontent.com/asset")!))
        #expect(prod.isAllowed(URL(string: "https://cdn.githubusercontent.com/asset")!))

        #expect(!prod.isAllowed(URL(string: "http://api.github.com/repos/wszf/Linglong/releases/latest")!))
        #expect(!prod.isAllowed(URL(string: "http://127.0.0.1:8080/releases/latest")!))
        #expect(!prod.isAllowed(URL(string: "https://github.com.evil.com/x")!))
        #expect(!prod.isAllowed(URL(string: "https://githubusercontent.com/x")!))
        #expect(!prod.isAllowed(URL(string: "https://evil.com/Linglong.zip")!))
        #expect(!prod.isAllowed(URL(string: "https://user:pass@github.com/wszf/Linglong")!))

        let debugPolicy = UpdateURLPolicy(allowLocalhostHTTP: true)
        #expect(debugPolicy.isAllowed(URL(string: "http://127.0.0.1:8080/releases/latest")!))
        #expect(debugPolicy.isAllowed(URL(string: "http://localhost:8080/releases/latest")!))
        #expect(!debugPolicy.isAllowed(URL(string: "http://evil.com/releases/latest")!))

        // Cross-host redirect strips Authorization
        let orig = URL(string: "https://api.github.com/repos/wszf/Linglong/releases/assets/101")!
        var req = URLRequest(url: URL(string: "https://objects.githubusercontent.com/blob/101")!)
        req.setValue("Bearer secret-token", forHTTPHeaderField: "Authorization")
        let sanitized = try #require(prod.sanitizedRedirectRequest(from: orig, newRequest: req))
        #expect(sanitized.value(forHTTPHeaderField: "Authorization") == nil)

        // Same-origin redirect keeps Authorization
        var sameHostReq = URLRequest(url: URL(string: "https://api.github.com/repos/wszf/Linglong/releases/assets/102")!)
        sameHostReq.setValue("Bearer secret-token", forHTTPHeaderField: "Authorization")
        let sameSanitized = try #require(prod.sanitizedRedirectRequest(from: orig, newRequest: sameHostReq))
        #expect(sameSanitized.value(forHTTPHeaderField: "Authorization") == "Bearer secret-token")

        // HTTPS -> HTTP downgrade rejected even when allowLocalhostHTTP is true
        let httpsLocal = URL(string: "https://localhost:8443/a")!
        let httpLocalReq = URLRequest(url: URL(string: "http://localhost:8080/b")!)
        #expect(debugPolicy.sanitizedRedirectRequest(from: httpsLocal, newRequest: httpLocalReq) == nil)

        // Redirect to untrusted host rejected
        let evilReq = URLRequest(url: URL(string: "https://evil.example.com/file.zip")!)
        #expect(prod.sanitizedRedirectRequest(from: orig, newRequest: evilReq) == nil)
    }

    @Test("UpdateClient maps 200, 304 ETag, 404, 403/429 rate limit, 500, and offline errors")
    func clientStatusAndErrorMapping() async throws {
        let client = UpdateClient(
            configuration: UpdateClientConfiguration(userAgent: "Linglong/0.1.0"),
            protocolClasses: [MockURLProtocol.self]
        )

        // 200 OK with ETag
        MockURLProtocol.install { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["ETag": "\"abc123\""]
            )!
            return (response, Self.validReleasePayload)
        }
        let ok = try await client.fetchLatestRelease()
        guard case .release(let release, let etag) = ok else {
            Issue.record("Expected .release")
            return
        }
        #expect(release.tagName == "v0.2.0")
        #expect(etag == "\"abc123\"")

        // 304 Not Modified sends If-None-Match
        MockURLProtocol.install { request in
            #expect(request.value(forHTTPHeaderField: "If-None-Match") == "\"abc123\"")
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 304,
                httpVersion: "HTTP/1.1",
                headerFields: nil
            )!
            return (response, Data())
        }
        let notMod = try await client.fetchLatestRelease(etag: "\"abc123\"")
        #expect(notMod == .notModified)

        // 404 Not Found (covers both inaccessible/private repo and no latest release)
        MockURLProtocol.install { request in
            (HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }
        do {
            _ = try await client.fetchLatestRelease()
            Issue.record("Expected UpdateError.notFound for HTTP 404")
        } catch let error as UpdateError {
            #expect(error == .notFound)
            #expect(error.errorDescription == "无法访问更新源（仓库不可访问或无 Release）。")
            #expect(error.localizedDescription == "无法访问更新源（仓库不可访问或无 Release）。")
        }

        // 403 Rate Limited (x-ratelimit-remaining: 0)
        MockURLProtocol.install { request in
            (HTTPURLResponse(
                url: request.url!,
                statusCode: 403,
                httpVersion: nil,
                headerFields: ["x-ratelimit-remaining": "0"]
            )!, Data())
        }
        await #expect(throws: UpdateError.rateLimited) {
            _ = try await client.fetchLatestRelease()
        }

        // 403 Non-Rate-Limited
        MockURLProtocol.install { request in
            (HTTPURLResponse(
                url: request.url!,
                statusCode: 403,
                httpVersion: nil,
                headerFields: ["x-ratelimit-remaining": "55"]
            )!, Data())
        }
        await #expect(throws: UpdateError.badResponse(403)) {
            _ = try await client.fetchLatestRelease()
        }

        // 429 Retry-After
        MockURLProtocol.install { request in
            (HTTPURLResponse(
                url: request.url!,
                statusCode: 429,
                httpVersion: nil,
                headerFields: ["Retry-After": "60"]
            )!, Data())
        }
        await #expect(throws: UpdateError.rateLimited) {
            _ = try await client.fetchLatestRelease()
        }

        // 500 Bad Response
        MockURLProtocol.install { request in
            (HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!, Data())
        }
        await #expect(throws: UpdateError.badResponse(500)) {
            _ = try await client.fetchLatestRelease()
        }

        // Offline URLError
        MockURLProtocol.install { _ in
            throw URLError(.notConnectedToInternet)
        }
        await #expect(throws: UpdateError.offline) {
            _ = try await client.fetchLatestRelease()
        }

        // Timed out URLError -> offline
        MockURLProtocol.install { _ in
            throw URLError(.timedOut)
        }
        await #expect(throws: UpdateError.offline) {
            _ = try await client.fetchLatestRelease()
        }
    }

    @Test("Asset download strips Authorization on 302 cross-host redirect, rejects untrusted URLs, and supports cancellation")
    func downloadRedirectAndCancellation() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UpdateKit-Download-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let clientWithToken = UpdateClient(
            configuration: UpdateClientConfiguration(
                authToken: "test-secret",
                userAgent: "Linglong/0.1.0",
                urlPolicy: .production
            ),
            protocolClasses: [MockURLProtocol.self]
        )

        let payload = Data("zip-contents-payload".utf8)
        let asset = GitHubRelease.Asset(
            name: "Linglong-0.2.0-macOS-arm64.zip",
            browserDownloadURL: URL(string: "https://github.com/wszf/Linglong/releases/download/v0.2.0/Linglong-0.2.0-macOS-arm64.zip")!,
            url: URL(string: "https://api.github.com/repos/wszf/Linglong/releases/assets/101")!,
            size: Int64(payload.count)
        )

        MockURLProtocol.install { request in
            if request.url?.host == "api.github.com" {
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-secret")
                #expect(request.value(forHTTPHeaderField: "Accept") == "application/octet-stream")
                let resp = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 302,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Location": "https://objects.githubusercontent.com/signed-blob/101"]
                )!
                return (resp, Data())
            } else {
                #expect(request.url?.host == "objects.githubusercontent.com")
                // Must have stripped Authorization header across host boundary
                #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                let resp = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Length": "\(payload.count)"]
                )!
                return (resp, payload)
            }
        }

        let destination = tempDir.appendingPathComponent("downloaded.zip")
        let progressSamples = OSAllocatedUnfairLock<[DownloadProgress]>(initialState: [])
        try await clientWithToken.download(asset: asset, to: destination) { progress in
            progressSamples.withLock { $0.append(progress) }
        }
        #expect(try Data(contentsOf: destination) == payload)
        #expect(MockURLProtocol.recordedRequests.count == 2)

        // Untrusted asset download URL rejected before network
        let evilAsset = GitHubRelease.Asset(
            name: "Linglong-0.2.0-macOS-arm64.zip",
            browserDownloadURL: URL(string: "https://evil.example.com/Linglong.zip")!,
            url: URL(string: "https://evil.example.com/api/1")!,
            size: 100
        )
        let evilDest = tempDir.appendingPathComponent("evil.zip")
        await #expect(throws: UpdateError.untrustedURL("https://evil.example.com/api/1")) {
            try await clientWithToken.download(asset: evilAsset, to: evilDest) { _ in }
        }

        // Redirect HTTPS -> HTTP downgrade rejected
        MockURLProtocol.install { request in
            let resp = HTTPURLResponse(
                url: request.url!,
                statusCode: 302,
                httpVersion: "HTTP/1.1",
                headerFields: ["Location": "http://objects.githubusercontent.com/downgraded"]
            )!
            return (resp, Data())
        }
        let downgradeDest = tempDir.appendingPathComponent("downgrade.zip")
        await #expect(throws: UpdateError.untrustedURL("http://objects.githubusercontent.com/downgraded")) {
            try await clientWithToken.download(asset: asset, to: downgradeDest) { _ in }
        }

        // Cancellation terminates cleanly without crashing or double-resuming continuation
        MockURLProtocol.install { _ in
            throw URLError(.cancelled)
        }
        let cancelDest = tempDir.appendingPathComponent("cancelled.zip")
        let cancelTask = Task {
            try await clientWithToken.download(asset: asset, to: cancelDest) { _ in }
        }
        cancelTask.cancel()
        do {
            try await cancelTask.value
            Issue.record("Expected CancellationError")
        } catch is CancellationError {
            // Expected
        }
    }

    @Test("UpdateError.notFound description covers inaccessible repository and missing release")
    func notFoundErrorDescription() {
        let error = UpdateError.notFound
        let expected = "无法访问更新源（仓库不可访问或无 Release）。"
        #expect(error.errorDescription == expected)
        #expect(error.localizedDescription == expected)
        #expect(expected.contains("仓库不可访问"))
        #expect(expected.contains("无 Release"))
    }
}
