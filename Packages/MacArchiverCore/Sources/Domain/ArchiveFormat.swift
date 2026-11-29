import Foundation

public enum OuterCompressionFormat: String, Sendable, Codable, Equatable, Hashable {
    case gz
    case bz2
    case xz

    public var displayName: String {
        switch self {
        case .gz: return "GZIP"
        case .bz2: return "BZIP2"
        case .xz: return "XZ"
        }
    }
}

public enum ArchiveFormat: Sendable, Codable, Equatable, Hashable {
    case zip
    case rar
    case rar5
    case sevenZ
    case tar
    case gz
    case bz2
    case xz
    case compressedTar(OuterCompressionFormat)
    case unknown(String)

    public var isCompressedTar: Bool {
        if case .compressedTar = self { return true }
        return false
    }

    public var displayName: String {
        switch self {
        case .zip: return "ZIP"
        case .rar: return "RAR"
        case .rar5: return "RAR5"
        case .sevenZ: return "7-Zip"
        case .tar: return "TAR"
        case .gz: return "GZIP"
        case .bz2: return "BZIP2"
        case .xz: return "XZ"
        case .compressedTar(let outer): return "TAR.\(outer.rawValue.uppercased())"
        case .unknown(let raw): return raw.isEmpty ? "Archive" : raw.uppercased()
        }
    }

    /// Detect archive format from file URL extension (handling multi-segment tar.* extensions first).
    public static func detect(from url: URL) -> ArchiveFormat {
        let lowerName = url.lastPathComponent.lowercased()

        if lowerName.hasSuffix(".tar.gz") || lowerName.hasSuffix(".tgz") {
            return .compressedTar(.gz)
        }
        if lowerName.hasSuffix(".tar.bz2") || lowerName.hasSuffix(".tbz2") || lowerName.hasSuffix(".tbz") {
            return .compressedTar(.bz2)
        }
        if lowerName.hasSuffix(".tar.xz") || lowerName.hasSuffix(".txz") {
            return .compressedTar(.xz)
        }

        switch url.pathExtension.lowercased() {
        case "zip":
            return .zip
        case "rar":
            return .rar
        case "7z":
            return .sevenZ
        case "tar":
            return .tar
        case "gz", "gzip":
            return .gz
        case "bz2":
            return .bz2
        case "xz":
            return .xz
        case let ext:
            return .unknown(ext)
        }
    }

    /// Map 7zz `Type =` header string into an ArchiveFormat.
    public static func fromSevenZipType(_ typeName: String, fallbackURL: URL? = nil) -> ArchiveFormat {
        let normalized = typeName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let url = fallbackURL {
            let detected = detect(from: url)
            if detected.isCompressedTar {
                return detected
            }
        }
        switch normalized {
        case "zip": return .zip
        case "rar": return .rar
        case "rar5": return .rar5
        case "7z": return .sevenZ
        case "tar": return .tar
        case "gzip", "gz": return .gz
        case "bzip2", "bz2": return .bz2
        case "xz": return .xz
        default:
            if let url = fallbackURL {
                return detect(from: url)
            }
            return .unknown(typeName)
        }
    }

    public static let supportedExtensions: [String] = [
        "zip", "rar", "7z", "tar", "gz", "gzip", "tgz", "bz2", "tbz", "tbz2", "xz", "txz"
    ]
}
