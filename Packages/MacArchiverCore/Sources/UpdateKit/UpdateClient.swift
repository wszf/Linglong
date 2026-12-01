import Foundation
import os

/// Progress reported during an update archive download.
public struct DownloadProgress: Sendable, Equatable {
    public let bytesWritten: Int64
    public let totalBytes: Int64?

    public init(bytesWritten: Int64, totalBytes: Int64?) {
        self.bytesWritten = max(0, bytesWritten)
        if let totalBytes, totalBytes > 0 {
            self.totalBytes = totalBytes
        } else {
            self.totalBytes = nil
        }
    }

    public var fractionCompleted: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(1.0, max(0.0, Double(bytesWritten) / Double(totalBytes)))
    }
}

/// Result of checking GitHub's latest release endpoint (supports ETag 304 caching).
public enum ReleaseFetchResult: Sendable, Equatable {
    case release(GitHubRelease, etag: String?)
    case notModified
}

/// Configuration for `UpdateClient`.
public struct UpdateClientConfiguration: Sendable {
    public static let defaultLatestReleaseURL = URL(
        string: "https://api.github.com/repos/wszf/Linglong/releases/latest"
    )!
    public static let defaultReleasesPageURL = URL(
        string: "https://github.com/wszf/Linglong/releases"
    )!

    public let latestReleaseURL: URL
    public let authToken: String?
    public let userAgent: String
    public let urlPolicy: UpdateURLPolicy
    public let requestTimeout: TimeInterval
    public let downloadTimeout: TimeInterval
    public let maxChecksumFileSize: Int64
    public let maxZipFileSize: Int64

    public init(
        latestReleaseURL: URL = defaultLatestReleaseURL,
        authToken: String? = nil,
        userAgent: String = "Linglong/0.1.0",
        urlPolicy: UpdateURLPolicy = .production,
        requestTimeout: TimeInterval = 15,
        downloadTimeout: TimeInterval = 300,
        maxChecksumFileSize: Int64 = 64 * 1024,
        maxZipFileSize: Int64 = 512 * 1024 * 1024
    ) {
        self.latestReleaseURL = latestReleaseURL
        self.authToken = authToken
        self.userAgent = userAgent
        self.urlPolicy = urlPolicy
        self.requestTimeout = requestTimeout
        self.downloadTimeout = downloadTimeout
        self.maxChecksumFileSize = maxChecksumFileSize
        self.maxZipFileSize = maxZipFileSize
    }

    /// Builds runtime configuration. Debug builds support optional environment testing overrides.
    public static func makeDefault(
        appVersion: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> UpdateClientConfiguration {
        let userAgent = "Linglong/\(appVersion.isEmpty ? "0.0.0" : appVersion)"
        #if DEBUG
        // Testing override: only compiled in DEBUG builds.
        let overrideURL = environment["LINGLONG_UPDATE_API_URL"]
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : URL(string: $0) }
        let overrideToken = environment["LINGLONG_UPDATE_TOKEN"]
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }
        let policy = UpdateURLPolicy(allowLocalhostHTTP: true)
        return UpdateClientConfiguration(
            latestReleaseURL: overrideURL ?? defaultLatestReleaseURL,
            authToken: overrideToken,
            userAgent: userAgent,
            urlPolicy: policy
        )
        #else
        return UpdateClientConfiguration(
            latestReleaseURL: defaultLatestReleaseURL,
            authToken: nil,
            userAgent: userAgent,
            urlPolicy: .production
        )
        #endif
    }
}

/// HTTPS client for fetching GitHub Release metadata and downloading update assets.
public final class UpdateClient: Sendable {
    public let configuration: UpdateClientConfiguration
    private let protocolClasses: [AnyClass]?

    public init(
        configuration: UpdateClientConfiguration,
        protocolClasses: [AnyClass]? = nil
    ) {
        self.configuration = configuration
        self.protocolClasses = protocolClasses
    }

    private func makeSessionConfiguration(timeout: TimeInterval) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        if let protocolClasses {
            config.protocolClasses = protocolClasses
        }
        return config
    }

    public func fetchLatestRelease(etag: String? = nil) async throws -> ReleaseFetchResult {
        let endpoint = try configuration.urlPolicy.validate(configuration.latestReleaseURL)
        var request = URLRequest(url: endpoint, timeoutInterval: configuration.requestTimeout)
        request.httpMethod = "GET"
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue(configuration.userAgent, forHTTPHeaderField: "User-Agent")
        if let etag, !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        if let token = configuration.authToken, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let (data, httpResponse) = try await performDataRequest(request, timeout: configuration.requestTimeout)

        switch httpResponse.statusCode {
        case 200:
            do {
                let release = try GitHubRelease.jsonDecoder().decode(GitHubRelease.self, from: data)
                let responseETag = httpResponse.value(forHTTPHeaderField: "ETag")
                return .release(release, etag: responseETag)
            } catch {
                throw UpdateError.invalidRelease
            }
        case 304:
            return .notModified
        default:
            throw Self.mapHTTPStatusError(httpResponse)
        }
    }

    /// Downloads small text assets such as `SHA256SUMS.txt` into memory with a strict byte limit.
    public func downloadChecksumManifest(asset: GitHubRelease.Asset) async throws -> ChecksumManifest {
        if asset.size > configuration.maxChecksumFileSize {
            throw UpdateError.invalidBundle("校验清单体积异常")
        }
        let targetURL = try resolvedDownloadURL(for: asset)
        var request = URLRequest(url: targetURL, timeoutInterval: configuration.requestTimeout)
        request.httpMethod = "GET"
        request.setValue(configuration.userAgent, forHTTPHeaderField: "User-Agent")
        applyAssetAuthHeaders(to: &request)

        let (data, httpResponse) = try await performDataRequest(request, timeout: configuration.requestTimeout)
        guard (200...299).contains(httpResponse.statusCode) else {
            throw Self.mapHTTPStatusError(httpResponse)
        }
        guard Int64(data.count) <= configuration.maxChecksumFileSize else {
            throw UpdateError.invalidBundle("校验清单体积超过限制")
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw UpdateError.checksumMissing
        }
        return ChecksumManifest(text: text)
    }

    /// Streams an update asset to `destinationURL` with progress callbacks and cancellation support.
    public func download(
        asset: GitHubRelease.Asset,
        to destinationURL: URL,
        progress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws {
        if asset.size > configuration.maxZipFileSize {
            throw UpdateError.invalidBundle("更新包体积超过安全限制")
        }

        let targetURL = try resolvedDownloadURL(for: asset)
        var request = URLRequest(url: targetURL, timeoutInterval: configuration.downloadTimeout)
        request.httpMethod = "GET"
        request.setValue(configuration.userAgent, forHTTPHeaderField: "User-Agent")
        applyAssetAuthHeaders(to: &request)

        let delegate = DownloadDelegate(
            destinationURL: destinationURL,
            expectedAssetSize: asset.size > 0 ? asset.size : nil,
            maxBytes: configuration.maxZipFileSize,
            urlPolicy: configuration.urlPolicy,
            progressHandler: progress
        )
        let session = URLSession(
            configuration: makeSessionConfiguration(timeout: configuration.downloadTimeout),
            delegate: delegate,
            delegateQueue: nil
        )

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let task = session.downloadTask(with: request)
                delegate.attach(session: session, task: task, continuation: continuation)
                task.resume()
            }
        } onCancel: {
            delegate.cancel()
        }
    }

    private func resolvedDownloadURL(for asset: GitHubRelease.Asset) throws -> URL {
        let candidateURL = (configuration.authToken != nil) ? asset.url : asset.browserDownloadURL
        return try configuration.urlPolicy.validate(candidateURL)
    }

    private func applyAssetAuthHeaders(to request: inout URLRequest) {
        if let token = configuration.authToken, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        }
    }

    private func performDataRequest(
        _ request: URLRequest,
        timeout: TimeInterval
    ) async throws -> (Data, HTTPURLResponse) {
        let delegate = RedirectPolicyDelegate(urlPolicy: configuration.urlPolicy)
        let session = URLSession(
            configuration: makeSessionConfiguration(timeout: timeout),
            delegate: delegate,
            delegateQueue: nil
        )
        defer {
            session.finishTasksAndInvalidate()
        }

        do {
            let (data, response) = try await session.data(for: request)
            if let rejected = delegate.rejectedRedirectURL {
                throw UpdateError.untrustedURL(rejected)
            }
            guard let httpResponse = response as? HTTPURLResponse else {
                throw UpdateError.network("未收到有效的 HTTP 响应")
            }
            return (data, httpResponse)
        } catch let error as UpdateError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError {
            if let rejected = delegate.rejectedRedirectURL {
                throw UpdateError.untrustedURL(rejected)
            }
            throw Self.mapURLError(urlError)
        } catch {
            if let rejected = delegate.rejectedRedirectURL {
                throw UpdateError.untrustedURL(rejected)
            }
            throw UpdateError.network(error.localizedDescription)
        }
    }

    static func mapHTTPStatusError(_ response: HTTPURLResponse) -> UpdateError {
        let code = response.statusCode
        switch code {
        case 404:
            return .notFound
        case 403, 429:
            let remaining = response.value(forHTTPHeaderField: "x-ratelimit-remaining")
            let retryAfter = response.value(forHTTPHeaderField: "Retry-After")
            if remaining == "0" || retryAfter != nil || code == 429 {
                return .rateLimited
            }
            return .badResponse(code)
        default:
            return .badResponse(code)
        }
    }

    static func mapURLError(_ error: URLError) -> Error {
        switch error.code {
        case .cancelled:
            return CancellationError()
        case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .dnsLookupFailed, .timedOut:
            return UpdateError.offline
        default:
            return UpdateError.network(error.localizedDescription)
        }
    }
}

private final class RedirectPolicyDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let urlPolicy: UpdateURLPolicy
    private let rejectedLock = OSAllocatedUnfairLock<String?>(initialState: nil)

    init(urlPolicy: UpdateURLPolicy) {
        self.urlPolicy = urlPolicy
    }

    var rejectedRedirectURL: String? {
        rejectedLock.withLock { $0 }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let originalURL = task.currentRequest?.url ?? task.originalRequest?.url else {
            completionHandler(nil)
            return
        }
        guard let sanitized = urlPolicy.sanitizedRedirectRequest(from: originalURL, newRequest: request) else {
            rejectedLock.withLock { state in
                state = request.url?.absoluteString ?? ""
            }
            task.cancel()
            completionHandler(nil)
            return
        }
        completionHandler(sanitized)
    }
}

private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private struct State {
        var session: URLSession?
        var task: URLSessionDownloadTask?
        var continuation: CheckedContinuation<Void, Error>?
        var isFinished = false
        var isCancelled = false
        var rejectedRedirectURL: String?
        var sizeExceeded = false
    }

    private let destinationURL: URL
    private let expectedAssetSize: Int64?
    private let maxBytes: Int64
    private let urlPolicy: UpdateURLPolicy
    private let progressHandler: @Sendable (DownloadProgress) -> Void
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(
        destinationURL: URL,
        expectedAssetSize: Int64?,
        maxBytes: Int64,
        urlPolicy: UpdateURLPolicy,
        progressHandler: @escaping @Sendable (DownloadProgress) -> Void
    ) {
        self.destinationURL = destinationURL
        self.expectedAssetSize = expectedAssetSize
        self.maxBytes = maxBytes
        self.urlPolicy = urlPolicy
        self.progressHandler = progressHandler
    }

    func attach(
        session: URLSession,
        task: URLSessionDownloadTask,
        continuation: CheckedContinuation<Void, Error>
    ) {
        enum Action {
            case none
            case cancelImmediately
        }
        let action: Action = state.withLock { s in
            s.session = session
            s.task = task
            if s.isCancelled {
                s.isFinished = true
                return .cancelImmediately
            }
            s.continuation = continuation
            return .none
        }

        if action == .cancelImmediately {
            task.cancel()
            session.invalidateAndCancel()
            continuation.resume(throwing: CancellationError())
        }
    }

    func cancel() {
        let (task, session, continuation) = state.withLock { s -> (URLSessionDownloadTask?, URLSession?, CheckedContinuation<Void, Error>?) in
            s.isCancelled = true
            let t = s.task
            let sess = s.session
            if !s.isFinished, let cont = s.continuation {
                s.isFinished = true
                s.continuation = nil
                return (t, sess, cont)
            }
            return (t, sess, nil)
        }
        task?.cancel()
        session?.invalidateAndCancel()
        continuation?.resume(throwing: CancellationError())
    }

    private func finish(with result: Result<Void, Error>, invalidateCancel: Bool = false) {
        let (session, continuation) = state.withLock { s -> (URLSession?, CheckedContinuation<Void, Error>?) in
            guard !s.isFinished else { return (nil, nil) }
            s.isFinished = true
            let cont = s.continuation
            s.continuation = nil
            let sess = s.session
            s.session = nil
            s.task = nil
            return (sess, cont)
        }
        if invalidateCancel {
            session?.invalidateAndCancel()
        } else {
            session?.finishTasksAndInvalidate()
        }
        if let continuation {
            switch result {
            case .success:
                continuation.resume(returning: ())
            case .failure(let error):
                continuation.resume(throwing: error)
            }
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let originalURL = task.currentRequest?.url ?? task.originalRequest?.url else {
            completionHandler(nil)
            return
        }
        guard let sanitized = urlPolicy.sanitizedRedirectRequest(from: originalURL, newRequest: request) else {
            let badURL = request.url?.absoluteString ?? ""
            state.withLock { $0.rejectedRedirectURL = badURL }
            task.cancel()
            completionHandler(nil)
            return
        }
        completionHandler(sanitized)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesWritten > maxBytes || (totalBytesExpectedToWrite > 0 && totalBytesExpectedToWrite > maxBytes) {
            state.withLock { $0.sizeExceeded = true }
            downloadTask.cancel()
            return
        }

        let resolvedTotal: Int64? = totalBytesExpectedToWrite > 0
            ? totalBytesExpectedToWrite
            : expectedAssetSize
        progressHandler(DownloadProgress(bytesWritten: totalBytesWritten, totalBytes: resolvedTotal))
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // Must validate response and move temp file synchronously before this callback returns,
        // because URLSession deletes `location` immediately after returning.
        if let httpResponse = downloadTask.response as? HTTPURLResponse,
           !(200...299).contains(httpResponse.statusCode) {
            finish(with: .failure(UpdateClient.mapHTTPStatusError(httpResponse)), invalidateCancel: true)
            return
        }

        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: location.path)
            if let size = (attrs[.size] as? NSNumber)?.int64Value, size > maxBytes {
                finish(with: .failure(UpdateError.invalidBundle("更新包体积超过安全限制")), invalidateCancel: true)
                return
            }

            let fm = FileManager.default
            if fm.fileExists(atPath: destinationURL.path) {
                try fm.removeItem(at: destinationURL)
            }
            try fm.moveItem(at: location, to: destinationURL)
            finish(with: .success(()))
        } catch {
            finish(with: .failure(UpdateError.network("保存下载文件失败：\(error.localizedDescription)")))
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        let (rejectedURL, sizeExceeded, isCancelled) = state.withLock { s in
            (s.rejectedRedirectURL, s.sizeExceeded, s.isCancelled)
        }

        if let rejectedURL {
            finish(with: .failure(UpdateError.untrustedURL(rejectedURL)), invalidateCancel: true)
            return
        }
        if sizeExceeded {
            finish(with: .failure(UpdateError.invalidBundle("更新包体积超过安全限制")), invalidateCancel: true)
            return
        }
        if isCancelled {
            finish(with: .failure(CancellationError()), invalidateCancel: true)
            return
        }

        if let error {
            if let urlError = error as? URLError {
                finish(with: .failure(UpdateClient.mapURLError(urlError)))
            } else {
                finish(with: .failure(UpdateError.network(error.localizedDescription)))
            }
        } else {
            // If didFinishDownloadingTo didn't fire (unexpected empty completion), fail safely.
            finish(with: .failure(UpdateError.network("下载未生成有效文件")))
        }
    }
}
