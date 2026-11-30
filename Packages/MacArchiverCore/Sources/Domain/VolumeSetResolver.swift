import Foundation

public enum VolumeScheme: String, Sendable, Equatable, Codable {
    case single
    case numericSplit   // e.g. archive.7z.001, archive.001, archive.zip.001
    case rarModern      // e.g. archive.part1.rar, archive.part01.rar
    case rarLegacy      // e.g. archive.rar + archive.r00, archive.r01...
    case zipSplit       // e.g. archive.z01, archive.z02... + archive.zip
}

public struct VolumeSetResolution: Sendable, Equatable {
    public let scheme: VolumeScheme
    public let requestedURL: URL
    /// The canonical entry volume URL that should be passed to 7zz (e.g., `.001`, `.part1.rar`, `.rar`, `.zip`).
    public let entryVolumeURL: URL
    /// Exact volume URLs belonging to this set found in the same directory, in logical order.
    public let volumeURLs: [URL]
    /// Missing volume file names inferred from numbering gaps or missing primary volumes.
    public let missingVolumeHints: [String]
    /// Non-nil when opening a secondary volume whose mandatory primary volume (e.g. `.zip` for `.z01`) is missing.
    public let missingPrimaryVolumeMessage: String?
    /// Friendly warning when macOS TCC blocks listing the containing directory (`EACCES`/`EPERM`).
    public let directoryAccessWarning: String?

    public var isMultiVolume: Bool {
        scheme != .single
    }

    public init(
        scheme: VolumeScheme,
        requestedURL: URL,
        entryVolumeURL: URL,
        volumeURLs: [URL],
        missingVolumeHints: [String] = [],
        missingPrimaryVolumeMessage: String? = nil,
        directoryAccessWarning: String? = nil
    ) {
        self.scheme = scheme
        self.requestedURL = requestedURL
        self.entryVolumeURL = entryVolumeURL
        self.volumeURLs = volumeURLs
        self.missingVolumeHints = missingVolumeHints
        self.missingPrimaryVolumeMessage = missingPrimaryVolumeMessage
        self.directoryAccessWarning = directoryAccessWarning
    }
}

/// Pure multi-volume archive resolver (D2).
/// Normalizes any volume in a split set to its canonical entry volume for 7zz and window deduplication.
public enum VolumeSetResolver {
    /// Resolves a volume set by inspecting siblings in the file's parent directory.
    /// Does not scan outside the parent directory and never touches `/Volumes`.
    public static func resolve(url: URL) -> VolumeSetResolution {
        let standardized = url.standardizedFileURL
        let parentDir = standardized.deletingLastPathComponent()

        do {
            let siblings = try FileManager.default.contentsOfDirectory(atPath: parentDir.path)
            return resolve(url: standardized, siblingFileNames: siblings)
        } catch let error as NSError {
            let warning = friendlyDirectoryAccessWarning(for: error, directoryURL: parentDir)
            // Fallback to pure single-file resolution with only the requested filename known
            let fallback = resolve(
                url: standardized,
                siblingFileNames: [standardized.lastPathComponent],
                directoryAccessWarning: warning
            )
            return fallback
        }
    }

    /// Pure deterministic resolution given a file URL and the filenames in its parent directory.
    public static func resolve(
        url: URL,
        siblingFileNames: [String],
        directoryAccessWarning: String? = nil
    ) -> VolumeSetResolution {
        let standardized = url.standardizedFileURL
        let parentDir = standardized.deletingLastPathComponent()
        let fileName = standardized.lastPathComponent

        // Ensure requested filename is considered even if caller omitted it
        var allNames = siblingFileNames
        if !allNames.contains(where: { $0.caseInsensitiveCompare(fileName) == .orderedSame }) {
            allNames.append(fileName)
        }

        // 1. RAR modern: `<prefix>.part<digits>.rar`
        if let parsed = parseRarModern(fileName) {
            return resolveRarModern(
                prefix: parsed.prefix,
                requestedURL: standardized,
                parentDir: parentDir,
                allNames: allNames,
                directoryAccessWarning: directoryAccessWarning
            )
        }

        // 2. Numeric split: `<prefix>.<3+ digits>` (e.g. `.7z.001`, `.001`, `.zip.001`)
        if let parsed = parseNumericSplit(fileName) {
            return resolveNumericSplit(
                prefix: parsed.prefix,
                digitWidth: parsed.digits.count,
                requestedURL: standardized,
                parentDir: parentDir,
                allNames: allNames,
                directoryAccessWarning: directoryAccessWarning
            )
        }

        // 3. ZIP split secondary volume: `<prefix>.z<2+ digits>`
        if let parsed = parseZipSplitPart(fileName) {
            return resolveZipSplit(
                prefix: parsed.prefix,
                requestedURL: standardized,
                parentDir: parentDir,
                allNames: allNames,
                directoryAccessWarning: directoryAccessWarning
            )
        }

        // 4. ZIP main file `<prefix>.zip` — check if sibling `<prefix>.z<2+ digits>` exists
        if let prefix = stripCaseInsensitiveSuffix(fileName, suffix: ".zip") {
            let hasZipParts = allNames.contains { name in
                guard let part = parseZipSplitPart(name) else { return false }
                return part.prefix.caseInsensitiveCompare(prefix) == .orderedSame
            }
            if hasZipParts {
                return resolveZipSplit(
                    prefix: prefix,
                    requestedURL: standardized,
                    parentDir: parentDir,
                    allNames: allNames,
                    directoryAccessWarning: directoryAccessWarning
                )
            }
        }

        // 5. RAR legacy secondary volume: `<prefix>.r<2 digits>`
        if let parsed = parseRarLegacyPart(fileName) {
            return resolveRarLegacy(
                prefix: parsed.prefix,
                requestedURL: standardized,
                parentDir: parentDir,
                allNames: allNames,
                directoryAccessWarning: directoryAccessWarning
            )
        }

        // 6. RAR main file `<prefix>.rar` — check if sibling `<prefix>.r<2 digits>` exists
        if let prefix = stripCaseInsensitiveSuffix(fileName, suffix: ".rar") {
            let hasLegacyParts = allNames.contains { name in
                guard let part = parseRarLegacyPart(name) else { return false }
                return part.prefix.caseInsensitiveCompare(prefix) == .orderedSame
            }
            if hasLegacyParts {
                return resolveRarLegacy(
                    prefix: prefix,
                    requestedURL: standardized,
                    parentDir: parentDir,
                    allNames: allNames,
                    directoryAccessWarning: directoryAccessWarning
                )
            }
        }

        return VolumeSetResolution(
            scheme: .single,
            requestedURL: standardized,
            entryVolumeURL: standardized,
            volumeURLs: [standardized],
            directoryAccessWarning: directoryAccessWarning
        )
    }

    /// Returns true if the filename matches any known multi-volume secondary/primary split naming pattern
    /// (used so drag-and-drop accepts `.002`, `.r01`, `.z02`, `.part2.rar`, etc.).
    public static func isSplitVolumeFileName(_ fileName: String) -> Bool {
        parseRarModern(fileName) != nil ||
        parseNumericSplit(fileName) != nil ||
        parseZipSplitPart(fileName) != nil ||
        parseRarLegacyPart(fileName) != nil
    }

    // MARK: - Scheme Resolvers

    private static func resolveNumericSplit(
        prefix: String,
        digitWidth: Int,
        requestedURL: URL,
        parentDir: URL,
        allNames: [String],
        directoryAccessWarning: String?
    ) -> VolumeSetResolution {
        var matched: [(num: Int, width: Int, name: String)] = []
        for name in allNames {
            guard let parsed = parseNumericSplit(name),
                  parsed.prefix.caseInsensitiveCompare(prefix) == .orderedSame,
                  parsed.digits.count == digitWidth else {
                continue
            }
            matched.append((parsed.number, parsed.digits.count, name))
        }
        matched.sort { $0.num < $1.num }

        let urls = matched.map { parentDir.appendingPathComponent($0.name).standardizedFileURL }
        let entryURL = urls.first ?? requestedURL

        var missing: [String] = []
        if let minNum = matched.first?.num, let maxNum = matched.last?.num {
            let present = Set(matched.map(\.num))
            let start = min(1, minNum)
            if maxNum >= start {
                for n in start...maxNum where !present.contains(n) {
                    let suffix = String(format: "%0*d", digitWidth, n)
                    missing.append("\(prefix).\(suffix)")
                }
            }
        }

        return VolumeSetResolution(
            scheme: .numericSplit,
            requestedURL: requestedURL,
            entryVolumeURL: entryURL,
            volumeURLs: urls.isEmpty ? [requestedURL] : urls,
            missingVolumeHints: missing,
            directoryAccessWarning: directoryAccessWarning
        )
    }

    private static func resolveRarModern(
        prefix: String,
        requestedURL: URL,
        parentDir: URL,
        allNames: [String],
        directoryAccessWarning: String?
    ) -> VolumeSetResolution {
        var matched: [(num: Int, width: Int, name: String)] = []
        for name in allNames {
            guard let parsed = parseRarModern(name),
                  parsed.prefix.caseInsensitiveCompare(prefix) == .orderedSame else {
                continue
            }
            matched.append((parsed.number, parsed.digits.count, name))
        }
        matched.sort { $0.num < $1.num }

        let urls = matched.map { parentDir.appendingPathComponent($0.name).standardizedFileURL }
        let entryURL = urls.first ?? requestedURL

        var missing: [String] = []
        if let first = matched.first, let last = matched.last {
            let present = Set(matched.map(\.num))
            let width = first.width
            if last.num >= 1 {
                for n in 1...last.num where !present.contains(n) {
                    let numStr = width > 1 ? String(format: "%0*d", width, n) : "\(n)"
                    missing.append("\(prefix).part\(numStr).rar")
                }
            }
        }

        return VolumeSetResolution(
            scheme: .rarModern,
            requestedURL: requestedURL,
            entryVolumeURL: entryURL,
            volumeURLs: urls.isEmpty ? [requestedURL] : urls,
            missingVolumeHints: missing,
            directoryAccessWarning: directoryAccessWarning
        )
    }

    private static func resolveRarLegacy(
        prefix: String,
        requestedURL: URL,
        parentDir: URL,
        allNames: [String],
        directoryAccessWarning: String?
    ) -> VolumeSetResolution {
        let rarName = allNames.first { name in
            guard let p = stripCaseInsensitiveSuffix(name, suffix: ".rar") else { return false }
            return p.caseInsensitiveCompare(prefix) == .orderedSame
        }

        var parts: [(num: Int, name: String)] = []
        for name in allNames {
            guard let parsed = parseRarLegacyPart(name),
                  parsed.prefix.caseInsensitiveCompare(prefix) == .orderedSame else {
                continue
            }
            parts.append((parsed.number, name))
        }
        parts.sort { $0.num < $1.num }

        var urls: [URL] = []
        var missing: [String] = []
        let entryURL: URL

        if let rarName {
            let rarURL = parentDir.appendingPathComponent(rarName).standardizedFileURL
            entryURL = rarURL
            urls.append(rarURL)
        } else {
            missing.append("\(prefix).rar")
            entryURL = parts.first.map { parentDir.appendingPathComponent($0.name).standardizedFileURL } ?? requestedURL
        }
        urls.append(contentsOf: parts.map { parentDir.appendingPathComponent($0.name).standardizedFileURL })

        if let maxNum = parts.last?.num {
            let present = Set(parts.map(\.num))
            for n in 0...maxNum where !present.contains(n) {
                missing.append("\(prefix).r\(String(format: "%02d", n))")
            }
        }

        return VolumeSetResolution(
            scheme: .rarLegacy,
            requestedURL: requestedURL,
            entryVolumeURL: entryURL,
            volumeURLs: urls.isEmpty ? [requestedURL] : urls,
            missingVolumeHints: missing,
            directoryAccessWarning: directoryAccessWarning
        )
    }

    private static func resolveZipSplit(
        prefix: String,
        requestedURL: URL,
        parentDir: URL,
        allNames: [String],
        directoryAccessWarning: String?
    ) -> VolumeSetResolution {
        let mainZipName = allNames.first { name in
            guard let p = stripCaseInsensitiveSuffix(name, suffix: ".zip") else { return false }
            return p.caseInsensitiveCompare(prefix) == .orderedSame
        }

        var parts: [(num: Int, width: Int, name: String)] = []
        for name in allNames {
            guard let parsed = parseZipSplitPart(name),
                  parsed.prefix.caseInsensitiveCompare(prefix) == .orderedSame else {
                continue
            }
            parts.append((parsed.number, parsed.digits.count, name))
        }
        parts.sort { $0.num < $1.num }

        var urls = parts.map { parentDir.appendingPathComponent($0.name).standardizedFileURL }
        var missing: [String] = []
        var missingPrimaryMessage: String?
        let entryURL: URL

        if let mainZipName {
            let zipURL = parentDir.appendingPathComponent(mainZipName).standardizedFileURL
            urls.append(zipURL)
            entryURL = zipURL
        } else {
            let expectedZip = "\(prefix).zip"
            missing.append(expectedZip)
            var detail = "缺少 ZIP 分卷主卷「\(expectedZip)」（包含中央目录），请将所有分卷置于同一目录后再打开。"
            if let directoryAccessWarning {
                detail += " \(directoryAccessWarning)"
            }
            missingPrimaryMessage = detail
            entryURL = requestedURL
        }

        if let maxNum = parts.last?.num {
            let present = Set(parts.map(\.num))
            let width = parts.first?.width ?? 2
            if maxNum >= 1 {
                for n in 1...maxNum where !present.contains(n) {
                    missing.append("\(prefix).z\(String(format: "%0*d", width, n))")
                }
            }
        }

        return VolumeSetResolution(
            scheme: .zipSplit,
            requestedURL: requestedURL,
            entryVolumeURL: entryURL,
            volumeURLs: urls.isEmpty ? [requestedURL] : urls,
            missingVolumeHints: missing,
            missingPrimaryVolumeMessage: missingPrimaryMessage,
            directoryAccessWarning: directoryAccessWarning
        )
    }

    // MARK: - Pattern Parsers

    private static func parseNumericSplit(_ fileName: String) -> (prefix: String, digits: String, number: Int)? {
        guard let dotIdx = fileName.lastIndex(of: ".") else { return nil }
        let prefix = String(fileName[..<dotIdx])
        let ext = String(fileName[fileName.index(after: dotIdx)...])
        guard !prefix.isEmpty, ext.count >= 3, ext.allSatisfy({ $0.isASCII && $0.isNumber }),
              let number = Int(ext), number >= 1 else {
            return nil
        }
        return (prefix, ext, number)
    }

    private static func parseRarModern(_ fileName: String) -> (prefix: String, digits: String, number: Int)? {
        guard let withoutRar = stripCaseInsensitiveSuffix(fileName, suffix: ".rar") else { return nil }
        let lower = withoutRar.lowercased()
        guard let partRange = lower.range(of: ".part", options: .backwards) else { return nil }
        let digitsStart = withoutRar.index(withoutRar.startIndex, offsetBy: lower.distance(from: lower.startIndex, to: partRange.upperBound))
        let prefixEnd = withoutRar.index(withoutRar.startIndex, offsetBy: lower.distance(from: lower.startIndex, to: partRange.lowerBound))
        let prefix = String(withoutRar[..<prefixEnd])
        let digits = String(withoutRar[digitsStart...])
        guard !prefix.isEmpty, !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
              let number = Int(digits), number >= 1 else {
            return nil
        }
        return (prefix, digits, number)
    }

    private static func parseRarLegacyPart(_ fileName: String) -> (prefix: String, number: Int)? {
        guard let dotIdx = fileName.lastIndex(of: ".") else { return nil }
        let prefix = String(fileName[..<dotIdx])
        let ext = String(fileName[fileName.index(after: dotIdx)...]).lowercased()
        guard !prefix.isEmpty, ext.count == 3, ext.first == "r" else { return nil }
        let digits = String(ext.dropFirst())
        guard digits.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(digits) else { return nil }
        return (prefix, number)
    }

    private static func parseZipSplitPart(_ fileName: String) -> (prefix: String, digits: String, number: Int)? {
        guard let dotIdx = fileName.lastIndex(of: ".") else { return nil }
        let prefix = String(fileName[..<dotIdx])
        let ext = String(fileName[fileName.index(after: dotIdx)...]).lowercased()
        guard !prefix.isEmpty, ext.count >= 3, ext.first == "z" else { return nil }
        let digits = String(ext.dropFirst())
        guard digits.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(digits), number >= 1 else {
            return nil
        }
        return (prefix, digits, number)
    }

    private static func stripCaseInsensitiveSuffix(_ value: String, suffix: String) -> String? {
        guard value.count > suffix.count else { return nil }
        let start = value.index(value.endIndex, offsetBy: -suffix.count)
        guard value[start...].caseInsensitiveCompare(suffix) == .orderedSame else { return nil }
        return String(value[..<start])
    }

    private static func friendlyDirectoryAccessWarning(for error: NSError, directoryURL: URL) -> String? {
        let posixCode: Int32? = {
            if error.domain == NSPOSIXErrorDomain {
                return Int32(error.code)
            }
            if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError,
               underlying.domain == NSPOSIXErrorDomain {
                return Int32(underlying.code)
            }
            if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoPermissionError {
                return EACCES
            }
            return nil
        }()

        if posixCode == EACCES || posixCode == EPERM {
            return "无法读取所在目录「\(directoryURL.lastPathComponent)」中的其余分卷（系统隐私权限受限）。请在「系统设置 → 隐私与安全性 → 文件与文件夹」中允许 MacArchiver 访问该目录。"
        }
        return nil
    }
}
