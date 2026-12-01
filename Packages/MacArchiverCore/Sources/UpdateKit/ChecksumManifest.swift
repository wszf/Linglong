import Foundation
import CryptoKit

/// Parses `shasum -a 256` checksum manifests and computes streaming SHA-256 digests.
public struct ChecksumManifest: Sendable, Equatable {
    private let entries: [String: String]

    public var count: Int { entries.count }
    public var isEmpty: Bool { entries.isEmpty }

    public init(text: String) {
        var parsed: [String: String] = [:]

        // Normalize CRLF/CR to LF before splitting because Swift treats "\r\n" as one Character.
        let normalizedText = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        for line in normalizedText.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmedLeading = line.drop(while: { $0 == " " || $0 == "\t" })
            guard !trimmedLeading.isEmpty else { continue }

            // Extract leading hex token up to first whitespace.
            guard let wsIndex = trimmedLeading.firstIndex(where: { $0 == " " || $0 == "\t" }) else {
                continue
            }
            let hashSlice = trimmedLeading[..<wsIndex]
            guard hashSlice.count == 64, Self.isHexString(hashSlice) else {
                continue
            }

            // Skip separator whitespace between hash and filename.
            // Standard `shasum` uses two spaces (`  `) or space + asterisk (` *`).
            var rest = trimmedLeading[wsIndex...]
            if rest.hasPrefix("  ") {
                rest = rest.dropFirst(2)
            } else if rest.hasPrefix(" *") {
                rest = rest.dropFirst(2)
            } else {
                rest = rest.drop(while: { $0 == " " || $0 == "\t" })
                if rest.hasPrefix("*") {
                    rest = rest.dropFirst()
                }
            }

            guard !rest.isEmpty else { continue }
            let normalizedName = Self.normalizeFilename(String(rest))
            guard !normalizedName.isEmpty else { continue }

            // Keep first valid entry if duplicates exist, or latest? Standard tools prefer first;
            // using first avoids a trailing garbage line overriding an earlier valid entry.
            if parsed[normalizedName] == nil {
                parsed[normalizedName] = String(hashSlice).lowercased()
            }
        }

        self.entries = parsed
    }

    /// Returns the lowercased 64-character SHA-256 hex digest for `filename`, if present.
    public func sha256(for filename: String) -> String? {
        entries[Self.normalizeFilename(filename)]
    }

    /// Streams the file at `url` in `chunkSize` (default 1 MiB) chunks and returns its lowercase SHA-256 hex digest.
    public static func sha256Hex(ofFileAt url: URL, chunkSize: Int = 1024 * 1024) throws -> String {
        let effectiveChunkSize = max(4096, chunkSize)
        let handle = try FileHandle(forReadingFrom: url)
        defer {
            try? handle.close()
        }

        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: effectiveChunkSize)
            guard let chunk, !chunk.isEmpty else {
                break
            }
            hasher.update(data: chunk)
        }

        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func normalizeFilename(_ name: String) -> String {
        var result = name
        while result.hasPrefix("./") {
            result = String(result.dropFirst(2))
        }
        return result
    }

    private static func isHexString(_ slice: Substring) -> Bool {
        slice.allSatisfy { ch in
            guard let ascii = ch.asciiValue else { return false }
            return (ascii >= 48 && ascii <= 57)   // 0-9
                || (ascii >= 65 && ascii <= 70)   // A-F
                || (ascii >= 97 && ascii <= 102)  // a-f
        }
    }
}
