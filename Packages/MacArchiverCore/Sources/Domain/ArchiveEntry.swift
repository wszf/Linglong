import Foundation

public struct ArchiveEntry: Identifiable, Sendable, Equatable, Hashable {
    public var id: String { path }

    /// Normalized archive-internal relative path using `/` separators (no trailing slash).
    public let path: String
    /// Raw path string reported by 7zz (used when constructing listfiles for `-i@`).
    public let rawPath: String
    public let name: String
    public let parentPath: String
    public let isDirectory: Bool
    public let uncompressedSize: UInt64
    /// Nil when 7zz omits Packed Size (e.g. solid 7z / RAR5 subsequent entries). UI displays "—".
    public let packedSize: UInt64?
    public let modified: Date?
    public let encrypted: Bool
    public let method: String?
    public let crc: String?
    public let attributes: String?
    public let posixMode: UInt32?
    public let symbolicLinkTarget: String?
    public let hardLinkTarget: String?
    /// True if synthesized as a missing intermediate directory node.
    public let isSynthetic: Bool
    /// Local file header byte offset reported by `7zz l -slt` (for exact ZIP Central Directory alignment).
    public let localHeaderOffset: UInt64?
    /// Lossless raw filename bytes read from ZIP Central Directory (for live re-decoding without re-running 7zz).
    public let rawFileNameBytes: Data?
    /// True when the entry already carries definitive Unicode metadata (ASCII, bit 11 UTF-8 flag, or `0x7075`).
    public let isUTF8Filename: Bool
    /// Verified UTF-8 path from Info-ZIP `0x7075` extra field, if present.
    public let unicodePathOverride: String?

    public init(
        path: String,
        rawPath: String? = nil,
        isDirectory: Bool,
        uncompressedSize: UInt64 = 0,
        packedSize: UInt64? = nil,
        modified: Date? = nil,
        encrypted: Bool = false,
        method: String? = nil,
        crc: String? = nil,
        attributes: String? = nil,
        posixMode: UInt32? = nil,
        symbolicLinkTarget: String? = nil,
        hardLinkTarget: String? = nil,
        isSynthetic: Bool = false,
        localHeaderOffset: UInt64? = nil,
        rawFileNameBytes: Data? = nil,
        isUTF8Filename: Bool = true,
        unicodePathOverride: String? = nil
    ) {
        let normalized = Self.normalizePath(path)
        self.path = normalized
        self.rawPath = rawPath ?? normalized
        let parts = normalized.split(separator: "/", omittingEmptySubsequences: true)
        self.name = parts.last.map(String.init) ?? normalized
        if parts.count > 1 {
            self.parentPath = parts.dropLast().joined(separator: "/")
        } else {
            self.parentPath = ""
        }
        self.isDirectory = isDirectory
        self.uncompressedSize = uncompressedSize
        self.packedSize = packedSize
        self.modified = modified
        self.encrypted = encrypted
        self.method = method
        self.crc = crc
        self.attributes = attributes
        self.posixMode = posixMode
        self.symbolicLinkTarget = symbolicLinkTarget
        self.hardLinkTarget = hardLinkTarget
        self.isSynthetic = isSynthetic
        self.localHeaderOffset = localHeaderOffset
        self.rawFileNameBytes = rawFileNameBytes
        self.isUTF8Filename = isUTF8Filename
        self.unicodePathOverride = unicodePathOverride
    }

    /// Returns a copy with an updated decoded display/destination `path`, strictly preserving `rawPath` for 7zz.
    public func withDecodedPath(
        _ decodedPath: String,
        rawFileNameBytes: Data? = nil,
        isUTF8Filename: Bool? = nil,
        unicodePathOverride: String? = nil
    ) -> ArchiveEntry {
        ArchiveEntry(
            path: decodedPath,
            rawPath: self.rawPath,
            isDirectory: self.isDirectory,
            uncompressedSize: self.uncompressedSize,
            packedSize: self.packedSize,
            modified: self.modified,
            encrypted: self.encrypted,
            method: self.method,
            crc: self.crc,
            attributes: self.attributes,
            posixMode: self.posixMode,
            symbolicLinkTarget: self.symbolicLinkTarget,
            hardLinkTarget: self.hardLinkTarget,
            isSynthetic: self.isSynthetic,
            localHeaderOffset: self.localHeaderOffset,
            rawFileNameBytes: rawFileNameBytes ?? self.rawFileNameBytes,
            isUTF8Filename: isUTF8Filename ?? self.isUTF8Filename,
            unicodePathOverride: unicodePathOverride ?? self.unicodePathOverride
        )
    }

    public var isSymbolicLink: Bool {
        if symbolicLinkTarget != nil { return true }
        if let mode = posixMode, (mode & 0o170000) == 0o120000 { return true }
        if let attrs = attributes, attrs.contains("l") {
            // Check unix mode string like "lrwxrwxrwx"
            for token in attrs.split(separator: " ") where token.count == 10 && token.first == "l" {
                return true
            }
        }
        return false
    }

    public var isHardLink: Bool {
        hardLinkTarget != nil
    }

    public static func normalizePath(_ raw: String) -> String {
        var result = raw.replacingOccurrences(of: "\\", with: "/")
        while result.hasSuffix("/") && result.count > 1 {
            result.removeLast()
        }
        return result
    }
}
