import Foundation

/// Enforces HTTPS and a strict GitHub host allowlist on all update requests, downloads,
/// release page URLs, and HTTP redirects.
public struct UpdateURLPolicy: Sendable, Equatable {
    public static let production = UpdateURLPolicy(allowLocalhostHTTP: false)

    public static let allowedGitHubHosts: Set<String> = [
        "api.github.com",
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
    ]

    public let allowLocalhostHTTP: Bool

    public init(allowLocalhostHTTP: Bool = false) {
        self.allowLocalhostHTTP = allowLocalhostHTTP
    }

    public func isAllowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              let rawHost = url.host?.lowercased(),
              !rawHost.isEmpty else {
            return false
        }

        // Reject trailing dot host variations or embedded credentials.
        if url.user != nil || url.password != nil {
            return false
        }

        if allowLocalhostHTTP && (rawHost == "127.0.0.1" || rawHost == "localhost") {
            return scheme == "http" || scheme == "https"
        }

        guard scheme == "https" else {
            return false
        }

        if Self.allowedGitHubHosts.contains(rawHost) {
            return true
        }

        // Allow subdomains of `githubusercontent.com` (must have a non-empty label before the dot).
        if rawHost.hasSuffix(".githubusercontent.com") {
            let prefix = rawHost.dropLast(".githubusercontent.com".count)
            return !prefix.isEmpty && !prefix.hasPrefix(".") && !prefix.hasSuffix(".")
        }

        return false
    }

    @discardableResult
    public func validate(_ url: URL) throws -> URL {
        guard isAllowed(url) else {
            throw UpdateError.untrustedURL(url.absoluteString)
        }
        return url
    }

    /// Evaluates an HTTP redirect from `originalURL` to `newRequest.url`.
    /// - Returns `nil` to reject the redirect if the destination is untrusted or downgrades HTTPS to HTTP.
    /// - Strips `Authorization` headers whenever redirecting across different hosts, schemes, or ports.
    public func sanitizedRedirectRequest(
        from originalURL: URL,
        newRequest: URLRequest
    ) -> URLRequest? {
        guard let destinationURL = newRequest.url, isAllowed(destinationURL) else {
            return nil
        }

        // Never allow HTTPS -> HTTP downgrade, even in debug/local testing mode.
        if originalURL.scheme?.lowercased() == "https",
           destinationURL.scheme?.lowercased() != "https" {
            return nil
        }

        var sanitized = newRequest
        let sameOrigin = originalURL.scheme?.lowercased() == destinationURL.scheme?.lowercased()
            && originalURL.host?.lowercased() == destinationURL.host?.lowercased()
            && effectivePort(for: originalURL) == effectivePort(for: destinationURL)

        if !sameOrigin, let headers = sanitized.allHTTPHeaderFields {
            for key in headers.keys where key.caseInsensitiveCompare("Authorization") == .orderedSame {
                sanitized.setValue(nil, forHTTPHeaderField: key)
            }
        }
        return sanitized
    }

    private func effectivePort(for url: URL) -> Int? {
        if let port = url.port {
            return port
        }
        switch url.scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }
}
