import Foundation
import zlib

/// Metadata for a single entry read losslessly from a ZIP Central Directory (signature `0x02014b50`).
public struct ZipCentralDirectoryEntry: Sendable, Equatable {
    public let index: Int
    public let rawFileNameBytes: Data
    public let generalPurposeBitFlag: UInt16
    public let localHeaderOffset: UInt64
    /// Verified UTF-8 filename from Info-ZIP Unicode Path Extra Field (`0x7075`), if present and CRC-valid.
    public let unicodePathOverride: String?

    /// Bit 11 (`0x0800`): Language encoding flag (EFS) indicating filename is UTF-8.
    public var isUTF8Flagged: Bool {
        (generalPurposeBitFlag & 0x0800) != 0
    }

    public var isASCIIOnly: Bool {
        rawFileNameBytes.allSatisfy { $0 < 0x80 }
    }

    public var isValidUTF8: Bool {
        String(data: rawFileNameBytes, encoding: .utf8) != nil
    }

    /// Whether this entry already has a definitive Unicode name (ASCII, bit 11, valid `0x7075`, or valid UTF-8).
    public var hasDefinitiveUnicodeName: Bool {
        isASCIIOnly || isUTF8Flagged || unicodePathOverride != nil || isValidUTF8
    }

    public init(
        index: Int,
        rawFileNameBytes: Data,
        generalPurposeBitFlag: UInt16,
        localHeaderOffset: UInt64,
        unicodePathOverride: String?
    ) {
        self.index = index
        self.rawFileNameBytes = rawFileNameBytes
        self.generalPurposeBitFlag = generalPurposeBitFlag
        self.localHeaderOffset = localHeaderOffset
        self.unicodePathOverride = unicodePathOverride
    }
}

/// Pure Swift read-only ZIP Central Directory parser (D3).
/// Reads raw filename bytes, UTF-8 flag (bit 11), local header offset, and Info-ZIP `0x7075` Unicode Path extension
/// directly from the ZIP file without depending on `7zz -mcp=` or locale conversion.
public struct ZipCentralDirectoryReader: Sendable {
    private static let eocdSignature: UInt32 = 0x0605_4b50
    private static let zip64LocatorSignature: UInt32 = 0x0706_4b50
    private static let zip64EOCDSignature: UInt32 = 0x0606_4b50
    private static let cdHeaderSignature: UInt32 = 0x0201_4b50
    private static let zip64ExtraID: UInt16 = 0x0001
    private static let infoZipUnicodePathID: UInt16 = 0x7075

    public init() {}

    /// Reads all Central Directory entries from `url`. Returns `nil` if `url` is not a readable ZIP with a local CD.
    public func readEntries(from url: URL) -> [ZipCentralDirectoryEntry]? {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer { try? handle.close() }

        guard let fileSize = try? handle.seekToEnd(), fileSize >= 22 else {
            return nil
        }

        // EOCD can be up to 22 + 65535 bytes from end of file
        let maxTail = min(fileSize, UInt64(22 + 65_535))
        let tailStart = fileSize - maxTail
        guard (try? handle.seek(toOffset: tailStart)) != nil,
              let tailData = try? handle.read(upToCount: Int(maxTail)),
              tailData.count >= 22 else {
            return nil
        }

        guard let eocdRelOffset = findEOCDOffset(in: tailData) else {
            return nil
        }
        let eocdAbsOffset = tailStart + UInt64(eocdRelOffset)

        let diskNumber = readUInt16LE(tailData, at: eocdRelOffset + 4)
        let cdStartDisk = readUInt16LE(tailData, at: eocdRelOffset + 6)
        var totalEntries = UInt64(readUInt16LE(tailData, at: eocdRelOffset + 10))
        var cdSize = UInt64(readUInt32LE(tailData, at: eocdRelOffset + 12))
        var cdOffset = UInt64(readUInt32LE(tailData, at: eocdRelOffset + 16))

        // Check ZIP64 EOCD Locator immediately preceding EOCD (20 bytes)
        let needsZip64 = (totalEntries == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF)
        if needsZip64 && eocdAbsOffset >= 20 {
            let locatorOffset = eocdAbsOffset - 20
            if (try? handle.seek(toOffset: locatorOffset)) != nil,
               let locator = try? handle.read(upToCount: 20),
               locator.count == 20,
               readUInt32LE(locator, at: 0) == Self.zip64LocatorSignature {
                let zip64EOCDOffset = readUInt64LE(locator, at: 8)
                if zip64EOCDOffset + 56 <= fileSize,
                   (try? handle.seek(toOffset: zip64EOCDOffset)) != nil,
                   let z64 = try? handle.read(upToCount: 56),
                   z64.count == 56,
                   readUInt32LE(z64, at: 0) == Self.zip64EOCDSignature {
                    totalEntries = readUInt64LE(z64, at: 32)
                    cdSize = readUInt64LE(z64, at: 40)
                    cdOffset = readUInt64LE(z64, at: 48)
                }
            }
        }

        // If Central Directory itself spans multiple split disks, bail gracefully
        if diskNumber != cdStartDisk && !needsZip64 {
            return nil
        }

        // Guard against corrupt or absurdly huge CD sizes (> 128 MiB)
        guard cdSize > 0, cdSize <= 128 * 1024 * 1024, cdOffset + cdSize <= fileSize else {
            return nil
        }

        guard (try? handle.seek(toOffset: cdOffset)) != nil,
              let cdData = try? handle.read(upToCount: Int(cdSize)),
              cdData.count == Int(cdSize) else {
            return nil
        }

        var entries: [ZipCentralDirectoryEntry] = []
        entries.reserveCapacity(Int(min(totalEntries, 65_536)))

        var pos = 0
        var index = 0
        while pos + 46 <= cdData.count {
            let sig = readUInt32LE(cdData, at: pos)
            guard sig == Self.cdHeaderSignature else { break }

            let flags = readUInt16LE(cdData, at: pos + 8)
            let uncompressed32 = readUInt32LE(cdData, at: pos + 24)
            let compressed32 = readUInt32LE(cdData, at: pos + 20)
            let nameLen = Int(readUInt16LE(cdData, at: pos + 28))
            let extraLen = Int(readUInt16LE(cdData, at: pos + 30))
            let commentLen = Int(readUInt16LE(cdData, at: pos + 32))
            var localOffset = UInt64(readUInt32LE(cdData, at: pos + 42))

            let nameStart = pos + 46
            let extraStart = nameStart + nameLen
            let nextPos = extraStart + extraLen + commentLen
            guard nextPos <= cdData.count else { break }

            let nameBytes = cdData.subdata(in: nameStart..<(nameStart + nameLen))
            let extraBytes = extraLen > 0 ? cdData.subdata(in: extraStart..<(extraStart + extraLen)) : Data()

            let (unicodeOverride, zip64LocalOffset) = parseExtraFields(
                extraBytes,
                rawFileNameBytes: nameBytes,
                needsUncompressed64: uncompressed32 == 0xFFFF_FFFF,
                needsCompressed64: compressed32 == 0xFFFF_FFFF,
                needsLocalOffset64: localOffset == 0xFFFF_FFFF
            )
            if let z64Off = zip64LocalOffset {
                localOffset = z64Off
            }

            entries.append(
                ZipCentralDirectoryEntry(
                    index: index,
                    rawFileNameBytes: nameBytes,
                    generalPurposeBitFlag: flags,
                    localHeaderOffset: localOffset,
                    unicodePathOverride: unicodeOverride
                )
            )
            index += 1
            pos = nextPos
        }

        return entries.isEmpty ? nil : entries
    }

    private func findEOCDOffset(in tail: Data) -> Int? {
        guard tail.count >= 22 else { return nil }
        var offset = tail.count - 22
        while offset >= 0 {
            if readUInt32LE(tail, at: offset) == Self.eocdSignature {
                let commentLen = Int(readUInt16LE(tail, at: offset + 20))
                if offset + 22 + commentLen == tail.count {
                    return offset
                }
            }
            if offset == 0 { break }
            offset -= 1
        }
        return nil
    }

    private func parseExtraFields(
        _ extra: Data,
        rawFileNameBytes: Data,
        needsUncompressed64: Bool,
        needsCompressed64: Bool,
        needsLocalOffset64: Bool
    ) -> (unicodePath: String?, zip64LocalOffset: UInt64?) {
        var unicodePath: String?
        var zip64LocalOffset: UInt64?
        var pos = 0

        while pos + 4 <= extra.count {
            let headerID = readUInt16LE(extra, at: pos)
            let dataSize = Int(readUInt16LE(extra, at: pos + 2))
            let bodyStart = pos + 4
            let bodyEnd = bodyStart + dataSize
            guard bodyEnd <= extra.count else { break }

            if headerID == Self.infoZipUnicodePathID && dataSize >= 5 {
                let version = extra[bodyStart]
                if version == 1 {
                    let expectedCRC = readUInt32LE(extra, at: bodyStart + 1)
                    let actualCRC = computeCRC32(rawFileNameBytes)
                    if expectedCRC == actualCRC {
                        let utf8Data = extra.subdata(in: (bodyStart + 5)..<bodyEnd)
                        if let str = String(data: utf8Data, encoding: .utf8), !str.isEmpty {
                            unicodePath = str
                        }
                    }
                }
            } else if headerID == Self.zip64ExtraID && needsLocalOffset64 {
                var fieldOffset = bodyStart
                if needsUncompressed64 { fieldOffset += 8 }
                if needsCompressed64 { fieldOffset += 8 }
                if fieldOffset + 8 <= bodyEnd {
                    zip64LocalOffset = readUInt64LE(extra, at: fieldOffset)
                }
            }

            pos = bodyEnd
        }

        return (unicodePath, zip64LocalOffset)
    }

    private func computeCRC32(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { rawBuf in
            guard let ptr = rawBuf.bindMemory(to: Bytef.self).baseAddress else { return 0 }
            let crc = zlib.crc32(0, ptr, uInt(data.count))
            return UInt32(truncatingIfNeeded: crc)
        }
    }

    private func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private func readUInt64LE(_ data: Data, at offset: Int) -> UInt64 {
        let lo = UInt64(readUInt32LE(data, at: offset))
        let hi = UInt64(readUInt32LE(data, at: offset + 4))
        return lo | (hi << 32)
    }
}
