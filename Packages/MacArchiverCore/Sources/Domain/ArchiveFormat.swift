import Foundation

public enum OuterCompressionFormat: String, Sendable, Codable, Equatable, Hashable {
    case gz
    case bz2
    case xz
    case zst
    case z

    public var displayName: String {
        switch self {
        case .gz: return "GZIP"
        case .bz2: return "BZIP2"
        case .xz: return "XZ"
        case .zst: return "ZSTD"
        case .z: return "Compress (Z)"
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
    case zst
    case z
    case lzma
    case cab
    case iso
    case dmg
    case wim
    case chm
    case lzh
    case arj
    case cpio
    case cpgz
    case xar
    case deb
    case rpm
    case ar
    case split
    case compressedTar(OuterCompressionFormat)
    case unknown(String)

    public var isCompressedTar: Bool {
        if case .compressedTar = self { return true }
        return false
    }

    public var isSingleStream: Bool {
        switch self {
        case .gz, .bz2, .xz, .zst, .z, .lzma, .cpgz:
            return true
        default:
            return false
        }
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
        case .zst: return "ZSTD"
        case .z: return "Compress (Z)"
        case .lzma: return "LZMA"
        case .cab: return "CAB"
        case .iso: return "ISO"
        case .dmg: return "DMG"
        case .wim: return "WIM"
        case .chm: return "CHM"
        case .lzh: return "LZH"
        case .arj: return "ARJ"
        case .cpio: return "CPIO"
        case .cpgz: return "CPGZ"
        case .xar: return "XAR"
        case .deb: return "DEB"
        case .rpm: return "RPM"
        case .ar: return "AR"
        case .split: return "Split"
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
        if lowerName.hasSuffix(".tar.zst") || lowerName.hasSuffix(".tzst") {
            return .compressedTar(.zst)
        }
        // `.tar.z` MUST be checked before `.z`
        if lowerName.hasSuffix(".tar.z") || lowerName.hasSuffix(".taz") {
            return .compressedTar(.z)
        }

        switch url.pathExtension.lowercased() {
        case "zip", "zipx", "jar", "war", "ear", "apk", "ipa", "cbz", "epub", "z01":
            return .zip
        case "rar", "cbr", "r00":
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
        case "zst":
            return .zst
        case "z":
            return .z
        case "lzma":
            return .lzma
        case "cab":
            return .cab
        case "iso":
            return .iso
        case "dmg":
            return .dmg
        case "wim", "swm", "esd":
            return .wim
        case "chm":
            return .chm
        case "lzh", "lha":
            return .lzh
        case "arj":
            return .arj
        case "cpio":
            return .cpio
        case "cpgz":
            return .cpgz
        case "xar", "pkg":
            return .xar
        case "deb":
            return .deb
        case "rpm":
            return .rpm
        case "a":
            return .ar
        case "001":
            return .split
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
            if detected == .cpgz && (normalized == "gzip" || normalized == "gz") {
                return .cpgz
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
        case "zstd", "zst": return .zst
        case "z": return .z
        case "lzma", "lzma86": return .lzma
        case "cab": return .cab
        case "iso", "udf": return .iso
        case "dmg": return .dmg
        case "wim": return .wim
        case "chm": return .chm
        case "lzh": return .lzh
        case "arj": return .arj
        case "cpio": return .cpio
        case "xar": return .xar
        case "ar":
            if fallbackURL?.pathExtension.lowercased() == "deb" {
                return .deb
            }
            return .ar
        case "rpm": return .rpm
        case "split": return .split
        default:
            if let url = fallbackURL {
                return detect(from: url)
            }
            return .unknown(typeName)
        }
    }

    /// Extensions registered in `App/Info.plist` for Finder document types (Viewer + Alternate).
    /// Intentionally excludes `.a`, `.epub`, `.pkg`, `.exe`, Office documents, etc.
    public static let finderRegisteredExtensions: [String] = [
        "zip", "rar", "7z", "tar",
        "gz", "gzip", "tgz",
        "bz2", "tbz", "tbz2",
        "xz", "txz",
        "cab", "iso", "dmg", "wim", "swm", "esd", "chm",
        "lzh", "lha", "arj", "cpio", "cpgz", "xar",
        "zst", "tzst", "Z", "taz", "lzma",
        "deb", "rpm",
        "zipx", "jar", "war", "ear", "apk", "ipa", "cbz", "cbr",
        "001", "z01", "r00",
    ]

    /// Additional extensions accepted best-effort in Open Panel & Drag-and-Drop only (never registered in Info.plist).
    public static let bestEffortOpenExtensions: [String] = [
        "epub", "pkg", "exe", "a",
    ]

    /// Full extension list allowed by Open Panel and window drag-and-drop.
    public static let openPanelAndDropExtensions: [String] = finderRegisteredExtensions + bestEffortOpenExtensions

    /// Backward-compatible alias for Finder-registered extensions.
    public static let supportedExtensions: [String] = finderRegisteredExtensions

    private static let openPanelAndDropExtensionSet: Set<String> = Set(
        openPanelAndDropExtensions.map { $0.lowercased() }
    )

    /// Returns whether a URL is accepted by Open Panel / drag-and-drop.
    public static func canOpenInApp(url: URL) -> Bool {
        if detect(from: url).isCompressedTar {
            return true
        }
        if VolumeSetResolver.isSplitVolumeFileName(url.lastPathComponent) {
            return true
        }
        let ext = url.pathExtension.lowercased()
        return !ext.isEmpty && openPanelAndDropExtensionSet.contains(ext)
    }
}
