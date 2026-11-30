import Foundation
import Domain

public struct TechnicalListParser: Sendable {
    public struct ParsedOutput: Sendable, Equatable {
        public let format: ArchiveFormat
        public let isSolid: Bool
        public let entries: [ArchiveEntry]
    }

    public init() {}

    /// Parse `7zz l -slt` stdout into an `ArchiveFormat`, solid flag, and `[ArchiveEntry]`.
    /// Tolerates unknown fields and derives missing names for single-file `.gz`/`.bz2`/`.xz` archives.
    public func parse(
        output: String,
        archiveURL: URL,
        overrideFormat: ArchiveFormat? = nil
    ) -> ParsedOutput {
        let lines = output.components(separatedBy: .newlines)

        var headerFields: [String: String] = [:]
        var inHeader = false
        var inEntries = false
        var currentBlock: [String: String] = [:]
        var blocks: [[String: String]] = []

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))

            if !inEntries {
                if line == "--" {
                    inHeader = true
                    continue
                }
                if line.hasPrefix("----------") {
                    inHeader = false
                    inEntries = true
                    continue
                }
                if inHeader {
                    if let (key, value) = splitKeyValue(line) {
                        headerFields[key] = value
                    }
                }
                continue
            }

            // Inside entries section
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if !currentBlock.isEmpty {
                    blocks.append(currentBlock)
                    currentBlock = [:]
                }
                continue
            }

            if let (key, value) = splitKeyValue(line) {
                currentBlock[key] = value
            }
        }

        if !currentBlock.isEmpty {
            blocks.append(currentBlock)
        }

        let headerType = headerFields["Type"] ?? ""
        let format: ArchiveFormat = overrideFormat ?? ArchiveFormat.fromSevenZipType(headerType, fallbackURL: archiveURL)
        let isSolid = (headerFields["Solid"] == "+")

        let isSingleStream = format.isSingleStream
        var entries: [ArchiveEntry] = []
        entries.reserveCapacity(blocks.count)

        for block in blocks {
            guard let entry = makeEntry(
                from: block,
                archiveURL: archiveURL,
                isSingleStream: isSingleStream
            ) else {
                continue
            }
            entries.append(entry)
        }

        return ParsedOutput(format: format, isSolid: isSolid, entries: entries)
    }

    private func splitKeyValue(_ line: String) -> (String, String)? {
        guard let eqRange = line.range(of: " =") else {
            return nil
        }
        let key = String(line[..<eqRange.lowerBound]).trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return nil }

        var afterEq = line[eqRange.upperBound...]
        if afterEq.first == " " {
            afterEq = afterEq.dropFirst()
        }
        return (key, String(afterEq))
    }

    private func makeEntry(
        from block: [String: String],
        archiveURL: URL,
        isSingleStream: Bool
    ) -> ArchiveEntry? {
        var rawPath = block["Path"] ?? ""
        if rawPath.isEmpty {
            if isSingleStream {
                rawPath = deriveSingleFileEntryName(from: archiveURL)
            } else {
                return nil
            }
        }

        let normalizedPath = ArchiveEntry.normalizePath(rawPath)
        guard !normalizedPath.isEmpty else { return nil }

        let folderField = block["Folder"]
        let attrs = block["Attributes"]
        let modeField = block["Mode"]
        let combinedAttrs = [attrs, modeField].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " ")

        let isDirectory: Bool = {
            if let folderField {
                if folderField == "+" { return true }
                if folderField == "-" { return false }
            }
            if rawPath.hasSuffix("/") || rawPath.hasSuffix("\\") {
                return true
            }
            if let modeField, modeField.first == "d" {
                return true
            }
            if let attrs {
                for token in attrs.split(separator: " ") {
                    if token == "D" || (token.count == 10 && token.first == "d") {
                        return true
                    }
                }
            }
            return false
        }()

        let size: UInt64 = block["Size"].flatMap { UInt64($0.trimmingCharacters(in: .whitespaces)) } ?? 0
        // Solid 7z / RAR5 subsequent entries often omit Packed Size -> keep nil so UI shows "—".
        let packedSize: UInt64? = {
            guard let raw = block["Packed Size"]?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else {
                return nil
            }
            return UInt64(raw)
        }()

        let modified = block["Modified"].flatMap(Self.parseDate)
        let encrypted = (block["Encrypted"] == "+")
        let method = nonEmpty(block["Method"])
        let crc = nonEmpty(block["CRC"])
        let symLink = nonEmpty(block["Symbolic Link"])
        let hardLink = nonEmpty(block["Hard Link"])
        let posixMode = parsePosixMode(from: modeField) ?? parsePosixMode(from: attrs)
        let localHeaderOffset = block["Offset"].flatMap { UInt64($0.trimmingCharacters(in: .whitespaces)) }

        return ArchiveEntry(
            path: normalizedPath,
            rawPath: rawPath,
            isDirectory: isDirectory,
            uncompressedSize: size,
            packedSize: packedSize,
            modified: modified,
            encrypted: encrypted,
            method: method,
            crc: crc,
            attributes: combinedAttrs.isEmpty ? nil : combinedAttrs,
            posixMode: posixMode,
            symbolicLinkTarget: symLink,
            hardLinkTarget: hardLink,
            isSynthetic: false,
            localHeaderOffset: localHeaderOffset
        )
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let v = value?.trimmingCharacters(in: .whitespaces), !v.isEmpty else {
            return nil
        }
        return v
    }

    private func deriveSingleFileEntryName(from archiveURL: URL) -> String {
        let name = archiveURL.lastPathComponent
        let lower = name.lowercased()
        if lower.hasSuffix(".cpgz") && name.count > 5 {
            return String(name.dropLast(5)) + ".cpio"
        }
        for ext in [".gz", ".gzip", ".bz2", ".xz", ".zst", ".lzma", ".z"] {
            if lower.hasSuffix(ext) && name.count > ext.count {
                return String(name.dropLast(ext.count))
            }
        }
        return name + ".out"
    }

    /// Parses either octal mode (e.g. "0120777") or ls-style string ("lrwxrwxrwx").
    private func parsePosixMode(from field: String?) -> UInt32? {
        guard let field, !field.isEmpty else { return nil }
        for token in field.split(separator: " ") {
            if token.count == 10 {
                let chars = Array(token)
                let fileType: UInt32
                switch chars[0] {
                case "l": fileType = 0o120000
                case "d": fileType = 0o040000
                case "-": fileType = 0o100000
                default: continue
                }
                var perms: UInt32 = 0
                if chars[1] == "r" { perms |= 0o400 }
                if chars[2] == "w" { perms |= 0o200 }
                if chars[3] == "x" || chars[3] == "s" { perms |= 0o100 }
                if chars[4] == "r" { perms |= 0o040 }
                if chars[5] == "w" { perms |= 0o020 }
                if chars[6] == "x" || chars[6] == "s" { perms |= 0o010 }
                if chars[7] == "r" { perms |= 0o004 }
                if chars[8] == "w" { perms |= 0o002 }
                if chars[9] == "x" || chars[9] == "t" { perms |= 0o001 }
                return fileType | perms
            }
        }
        return nil
    }

    /// Parse 7zz timestamps such as:
    /// - "2026-11-30 04:05:46"
    /// - "2026-11-30 04:05:46.1424970"
    /// - "2018-09-27 12:07:39.514660600"
    static func parseDate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 19 else { return nil }
        // Truncate subsecond digits to "YYYY-MM-DD HH:MM:SS"
        let base = String(trimmed.prefix(19))
        let parts = base.split(separator: " ")
        guard parts.count == 2 else { return nil }
        let dateParts = parts[0].split(separator: "-").compactMap { Int($0) }
        let timeParts = parts[1].split(separator: ":").compactMap { Int($0) }
        guard dateParts.count == 3, timeParts.count == 3 else { return nil }

        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = TimeZone.current
        comps.year = dateParts[0]
        comps.month = dateParts[1]
        comps.day = dateParts[2]
        comps.hour = timeParts[0]
        comps.minute = timeParts[1]
        comps.second = timeParts[2]
        return comps.date
    }
}
