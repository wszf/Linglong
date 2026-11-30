import Foundation
import zlib
import Testing
@testable import ArchiveKit
@testable import EngineHost
@testable import Domain

@Suite("D3 Filename Encoding & Dual-Track Path Tests")
struct FilenameEncodingTests {
    /// Pure-Swift minimal ZIP builder that writes raw filename bytes directly into Local & Central Directory headers.
    private static func buildRawZIP(
        entries: [(nameBytes: Data, content: Data, flags: UInt16, extra: Data)]
    ) -> Data {
        var fileData = Data()
        var centralDir = Data()

        func appendU16(_ buf: inout Data, _ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { buf.append(contentsOf: $0) }
        }
        func appendU32(_ buf: inout Data, _ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { buf.append(contentsOf: $0) }
        }

        for entry in entries {
            let offset = UInt32(fileData.count)
            let crc: UInt32 = entry.content.withUnsafeBytes { rawBuf in
                guard let ptr = rawBuf.bindMemory(to: Bytef.self).baseAddress else { return 0 }
                return UInt32(truncatingIfNeeded: zlib.crc32(0, ptr, uInt(entry.content.count)))
            }
            let size = UInt32(entry.content.count)

            // Local file header
            appendU32(&fileData, 0x0403_4b50)
            appendU16(&fileData, 20) // version needed
            appendU16(&fileData, entry.flags)
            appendU16(&fileData, 0) // Store
            appendU16(&fileData, 0)
            appendU16(&fileData, 0)
            appendU32(&fileData, crc)
            appendU32(&fileData, size)
            appendU32(&fileData, size)
            appendU16(&fileData, UInt16(entry.nameBytes.count))
            appendU16(&fileData, UInt16(entry.extra.count))
            fileData.append(entry.nameBytes)
            fileData.append(entry.extra)
            fileData.append(entry.content)

            // Central directory header
            appendU32(&centralDir, 0x0201_4b50)
            appendU16(&centralDir, 20) // made by FAT
            appendU16(&centralDir, 20) // version needed
            appendU16(&centralDir, entry.flags)
            appendU16(&centralDir, 0) // Store
            appendU16(&centralDir, 0)
            appendU16(&centralDir, 0)
            appendU32(&centralDir, crc)
            appendU32(&centralDir, size)
            appendU32(&centralDir, size)
            appendU16(&centralDir, UInt16(entry.nameBytes.count))
            appendU16(&centralDir, UInt16(entry.extra.count))
            appendU16(&centralDir, 0) // comment len
            appendU16(&centralDir, 0) // disk start
            appendU16(&centralDir, 0) // internal attrs
            appendU32(&centralDir, 0) // external attrs
            appendU32(&centralDir, offset)
            centralDir.append(entry.nameBytes)
            centralDir.append(entry.extra)
        }

        let cdOffset = UInt32(fileData.count)
        let cdSize = UInt32(centralDir.count)
        fileData.append(centralDir)

        // End of Central Directory
        appendU32(&fileData, 0x0605_4b50)
        appendU16(&fileData, 0)
        appendU16(&fileData, 0)
        appendU16(&fileData, UInt16(entries.count))
        appendU16(&fileData, UInt16(entries.count))
        appendU32(&fileData, cdSize)
        appendU32(&fileData, cdOffset)
        appendU16(&fileData, 0)

        return fileData
    }

    private static func makeInfoZipUnicodeExtra(rawNameBytes: Data, unicodeName: String) -> Data {
        let crc: UInt32 = rawNameBytes.withUnsafeBytes { rawBuf in
            guard let ptr = rawBuf.bindMemory(to: Bytef.self).baseAddress else { return 0 }
            return UInt32(truncatingIfNeeded: zlib.crc32(0, ptr, uInt(rawNameBytes.count)))
        }
        let utf8 = Data(unicodeName.utf8)
        let payloadLen = UInt16(1 + 4 + utf8.count)
        var extra = Data()
        var id = UInt16(0x7075).littleEndian
        var len = payloadLen.littleEndian
        var crcLE = crc.littleEndian
        withUnsafeBytes(of: &id) { extra.append(contentsOf: $0) }
        withUnsafeBytes(of: &len) { extra.append(contentsOf: $0) }
        extra.append(1) // version 1
        withUnsafeBytes(of: &crcLE) { extra.append(contentsOf: $0) }
        extra.append(utf8)
        return extra
    }

    @Test("GBK ZIP: auto-detects GB18030, decodes Chinese paths + 0x5C trail byte, extracts full and single selected Chinese file")
    func gbkZipDetectionAndDualTrackExtraction() async throws {
        let engine = try TestFixtures.makeEngine()
        let workDir = try PrivateTempDirectory(prefix: "d3_gbk")
        defer { workDir.cleanup() }

        let name1 = try #require(FilenameEncoding.gb18030.encode("中文目录/项目报告.txt"))
        let name2 = try #require(FilenameEncoding.gb18030.encode("说明文档.txt"))
        // GBK char with 0x5C second byte: 0x8F 0x5C = "廫"
        let gbk5cChar = try #require(FilenameEncoding.gb18030.decode(Data([0x8F, 0x5C])))
        let name3 = Data([0x8F, 0x5C]) + Data(".txt".utf8)

        let zipURL = workDir.fileURL(named: "windows_gbk.zip")
        let zipData = Self.buildRawZIP(entries: [
            (name1, Data("GBK Report Content".utf8), 0, Data()),
            (name2, Data("GBK Readme Content".utf8), 0, Data()),
            (name3, Data("GBK 0x5C Content".utf8), 0, Data()),
        ])
        try zipData.write(to: zipURL)

        let listing = try await engine.list(url: zipURL)
        #expect(listing.supportsFilenameEncodingSelection == true)
        #expect(listing.resolvedEncoding == .gb18030)
        #expect(listing.entriesByPath["中文目录/项目报告.txt"] != nil)
        #expect(listing.entriesByPath["说明文档.txt"] != nil)
        #expect(listing.entriesByPath["\(gbk5cChar).txt"] != nil)

        // 1. Full extraction lands decoded Chinese filenames cleanly
        let fullDest = workDir.fileURL(named: "out_full")
        _ = try await engine.extract(
            request: ExtractRequest(
                archiveURL: zipURL,
                listing: listing,
                destinationURL: fullDest,
                overwritePolicy: .overwriteAll
            )
        )
        let reportData = try Data(contentsOf: fullDest.appendingPathComponent("中文目录/项目报告.txt"))
        #expect(String(data: reportData, encoding: .utf8) == "GBK Report Content")
        let gbk5cData = try Data(contentsOf: fullDest.appendingPathComponent("\(gbk5cChar).txt"))
        #expect(String(data: gbk5cData, encoding: .utf8) == "GBK 0x5C Content")

        // 2. Selected-entry extraction using decoded Chinese path extracts ONLY that file
        let selDest = workDir.fileURL(named: "out_selected")
        _ = try await engine.extract(
            request: ExtractRequest(
                archiveURL: zipURL,
                listing: listing,
                selectedEntryPaths: ["中文目录/项目报告.txt"],
                destinationURL: selDest,
                overwritePolicy: .overwriteAll
            )
        )
        #expect(FileManager.default.fileExists(atPath: selDest.appendingPathComponent("中文目录/项目报告.txt").path))
        #expect(!FileManager.default.fileExists(atPath: selDest.appendingPathComponent("说明文档.txt").path))
    }

    @Test("Shift-JIS ZIP with 0x5C trail byte (表.txt): auto-detects Shift-JIS, extracts & drags out cleanly without backslash splitting")
    func shiftJIS0x5CDetectionAndExtraction() async throws {
        let engine = try TestFixtures.makeEngine()
        let workDir = try PrivateTempDirectory(prefix: "d3_sjis")
        defer { workDir.cleanup() }

        let hyoBytes = try #require(FilenameEncoding.shiftJIS.encode("表.txt"))
        #expect(hyoBytes.contains(0x5C)) // Confirm 0x5C trail byte is present
        let memoBytes = try #require(FilenameEncoding.shiftJIS.encode("日本語/表のメモ.txt"))

        let zipURL = workDir.fileURL(named: "sjis_0x5c.zip")
        let zipData = Self.buildRawZIP(entries: [
            (hyoBytes, Data("HYO_DATA".utf8), 0, Data()),
            (memoBytes, Data("MEMO_DATA".utf8), 0, Data()),
        ])
        try zipData.write(to: zipURL)

        let listing = try await engine.list(url: zipURL)
        #expect(listing.resolvedEncoding == .shiftJIS)
        #expect(listing.entriesByPath["表.txt"] != nil)
        #expect(listing.entriesByPath["日本語/表のメモ.txt"] != nil)

        // Full extraction
        let fullDest = workDir.fileURL(named: "out_full")
        _ = try await engine.extract(
            request: ExtractRequest(
                archiveURL: zipURL,
                listing: listing,
                destinationURL: fullDest,
                overwritePolicy: .overwriteAll
            )
        )
        #expect(try String(contentsOf: fullDest.appendingPathComponent("表.txt"), encoding: .utf8) == "HYO_DATA")
        #expect(try String(contentsOf: fullDest.appendingPathComponent("日本語/表のメモ.txt"), encoding: .utf8) == "MEMO_DATA")

        // Selected extraction of 0x5C file
        let selDest = workDir.fileURL(named: "out_sel")
        _ = try await engine.extract(
            request: ExtractRequest(
                archiveURL: zipURL,
                listing: listing,
                selectedEntryPaths: ["表.txt"],
                destinationURL: selDest,
                overwritePolicy: .overwriteAll
            )
        )
        #expect(try String(contentsOf: selDest.appendingPathComponent("表.txt"), encoding: .utf8) == "HYO_DATA")
        #expect(!FileManager.default.fileExists(atPath: selDest.appendingPathComponent("日本語").path))

        // Drag-out promise extraction of 0x5C file
        let entry = try #require(listing.entriesByPath["表.txt"])
        let promisedURL = workDir.fileURL(named: "dragged_表.txt")
        try await engine.extractEntryForPromise(
            archiveURL: zipURL,
            listing: listing,
            entry: entry,
            promisedURL: promisedURL,
            password: nil
        )
        #expect(try String(contentsOf: promisedURL, encoding: .utf8) == "HYO_DATA")
    }

    @Test("UTF-8 bit 11, Info-ZIP 0x7075, 7z, and RAR5 names are never corrupted by encoding switching")
    func unicodeAndNonZipRegression() async throws {
        let engine = try TestFixtures.makeEngine()
        let workDir = try PrivateTempDirectory(prefix: "d3_unicode")
        defer { workDir.cleanup() }

        // ZIP with bit-11 UTF-8 entry AND Info-ZIP 0x7075 entry
        let utf8Name = Data("中文UTF8.txt".utf8)
        let legacyPlaceholder = Data("legacy_name.txt".utf8)
        let extra7075 = Self.makeInfoZipUnicodeExtra(rawNameBytes: legacyPlaceholder, unicodeName: "来自7075扩展.txt")

        let zipURL = workDir.fileURL(named: "unicode_meta.zip")
        let zipData = Self.buildRawZIP(entries: [
            (utf8Name, Data("u8".utf8), 0x0800, Data()),
            (legacyPlaceholder, Data("7075".utf8), 0, extra7075),
        ])
        try zipData.write(to: zipURL)

        let listing = try await engine.list(url: zipURL)
        #expect(listing.entriesByPath["中文UTF8.txt"] != nil)
        #expect(listing.entriesByPath["来自7075扩展.txt"] != nil)

        // Switching to CP437 must NOT corrupt bit-11 UTF-8 or 0x7075 names
        let switched = SevenZipEngine.redecode(listing: listing, encoding: .cp437)
        #expect(switched.entriesByPath["中文UTF8.txt"] != nil)
        #expect(switched.entriesByPath["来自7075扩展.txt"] != nil)

        // 7z & RAR5 must disable encoding selection and treat redecode as strict no-op
        let sevenZ = try await engine.list(url: TestFixtures.fixture("sample.7z"))
        #expect(sevenZ.supportsFilenameEncodingSelection == false)
        let sevenZAfter = SevenZipEngine.redecode(listing: sevenZ, encoding: .cp437)
        #expect(sevenZAfter == sevenZ)

        let rar5 = try await engine.list(url: TestFixtures.fixture("sample_rar5_compressed.rar"))
        #expect(rar5.supportsFilenameEncodingSelection == false)
        let rar5After = SevenZipEngine.redecode(listing: rar5, encoding: .shiftJIS)
        #expect(rar5After == rar5)
    }

    @Test("Second-pass PathGuard rejects malicious decoded path even if rawPath was benign")
    func secondPassPathGuardOnDecodedPaths() {
        let guarder = PathGuard()
        let entry = ArchiveEntry(
            path: "../escaped.txt",
            rawPath: "safe_raw_name.txt",
            isDirectory: false
        )
        #expect(throws: ArchiveError.self) {
            try guarder.validateDecodedPaths(entries: [entry], allowLinks: true)
        }
    }
}
