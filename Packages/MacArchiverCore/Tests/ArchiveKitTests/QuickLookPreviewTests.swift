import Foundation
import zlib
import Testing
@testable import ArchiveKit
@testable import EngineHost
@testable import Domain

@Suite("D11 Quick Look Preview Extraction & Lifecycle Tests")
struct QuickLookPreviewTests {
    private static let sampleQuarantine = Data("0081;674a1234;Safari;00000000-0000-0000-0000-000000000002".utf8)

    @Test("QuickLook toggle decision state machine handles Spacebar open/close, search field focus, and directory rejection")
    func toggleDecisionStateMachine() {
        let file = ArchiveEntry(path: "docs/readme.md", isDirectory: false, uncompressedSize: 120)
        let dir = ArchiveEntry(path: "docs", isDirectory: true)
        let link = ArchiveEntry(path: "link.txt", isDirectory: false, symbolicLinkTarget: "readme.md")

        // Search field active -> always ignore Spacebar so user can type spaces
        #expect(QuickLookPreviewExtractor.decideToggle(
            isPanelVisible: false,
            isSearchFieldActive: true,
            selectedEntries: [file]
        ) == .ignore)

        // Panel already visible -> Spacebar closes panel
        #expect(QuickLookPreviewExtractor.decideToggle(
            isPanelVisible: true,
            isSearchFieldActive: false,
            selectedEntries: [file]
        ) == .closePanel)

        // Single regular file -> opens preview
        #expect(QuickLookPreviewExtractor.decideToggle(
            isPanelVisible: false,
            isSearchFieldActive: false,
            selectedEntries: [file]
        ) == .openPreview(entry: file))

        // Directory / symlink / multi-selection -> ignored
        #expect(QuickLookPreviewExtractor.decideToggle(isPanelVisible: false, isSearchFieldActive: false, selectedEntries: [dir]) == .ignore)
        #expect(QuickLookPreviewExtractor.decideToggle(isPanelVisible: false, isSearchFieldActive: false, selectedEntries: [link]) == .ignore)
        #expect(QuickLookPreviewExtractor.decideToggle(isPanelVisible: false, isSearchFieldActive: false, selectedEntries: [file, dir]) == .ignore)
    }

    @Test("Extracts preview file with D3 decoded extension, inherits quarantine xattr, and cleans up completely")
    func decodedExtensionQuarantineAndCleanup() async throws {
        let engine = try TestFixtures.makeEngine()
        let workDir = try PrivateTempDirectory(prefix: "d11_ql")
        defer { workDir.cleanup() }

        // Build a Shift-JIS ZIP containing 表.txt (0x5C trail byte) and attach com.apple.quarantine
        let hyoBytes = try #require(FilenameEncoding.shiftJIS.encode("表.txt"))
        let content = Data("Quick Look preview body".utf8)
        let crc: UInt32 = content.withUnsafeBytes { rawBuf in
            guard let ptr = rawBuf.bindMemory(to: Bytef.self).baseAddress else { return 0 }
            return UInt32(truncatingIfNeeded: zlib.crc32(0, ptr, uInt(content.count)))
        }

        var zipData = Data()
        var cd = Data()
        func u16(_ buf: inout Data, _ v: UInt16) { var le = v.littleEndian; withUnsafeBytes(of: &le) { buf.append(contentsOf: $0) } }
        func u32(_ buf: inout Data, _ v: UInt32) { var le = v.littleEndian; withUnsafeBytes(of: &le) { buf.append(contentsOf: $0) } }
        u32(&zipData, 0x0403_4b50); u16(&zipData, 20); u16(&zipData, 0); u16(&zipData, 0); u16(&zipData, 0); u16(&zipData, 0)
        u32(&zipData, crc); u32(&zipData, UInt32(content.count)); u32(&zipData, UInt32(content.count))
        u16(&zipData, UInt16(hyoBytes.count)); u16(&zipData, 0)
        zipData.append(hyoBytes); zipData.append(content)
        let cdOff = UInt32(zipData.count)
        u32(&cd, 0x0201_4b50); u16(&cd, 20); u16(&cd, 20); u16(&cd, 0); u16(&cd, 0); u16(&cd, 0); u16(&cd, 0)
        u32(&cd, crc); u32(&cd, UInt32(content.count)); u32(&cd, UInt32(content.count))
        u16(&cd, UInt16(hyoBytes.count)); u16(&cd, 0); u16(&cd, 0); u16(&cd, 0); u16(&cd, 0); u32(&cd, 0); u32(&cd, 0)
        cd.append(hyoBytes)
        zipData.append(cd)
        u32(&zipData, 0x0605_4b50); u16(&zipData, 0); u16(&zipData, 0); u16(&zipData, 1); u16(&zipData, 1)
        u32(&zipData, UInt32(cd.count)); u32(&zipData, cdOff); u16(&zipData, 0)

        let zipURL = workDir.fileURL(named: "sjis_ql.zip")
        try zipData.write(to: zipURL)
        #expect(QuarantinePropagator.writeQuarantine(Self.sampleQuarantine, toSingleItemAt: zipURL))

        let listing = try await engine.list(url: zipURL, filenameEncoding: .shiftJIS)
        let entry = try #require(listing.entriesByPath["表.txt"])

        let registry = QuickLookTempRegistry()
        let extractor = QuickLookPreviewExtractor(registry: registry)
        let previewItem = try await extractor.extractForPreview(
            engine: engine,
            archiveURL: zipURL,
            listing: listing,
            entry: entry,
            password: nil
        )

        // Preserves decoded filename & extension (.txt) so Quick Look selects the right previewer
        #expect(previewItem.fileURL.lastPathComponent == "表.txt")
        #expect(previewItem.fileURL.pathExtension == "txt")
        #expect(try String(contentsOf: previewItem.fileURL, encoding: .utf8) == "Quick Look preview body")
        // Inherits com.apple.quarantine
        #expect(QuarantinePropagator.readQuarantine(from: previewItem.fileURL) == Self.sampleQuarantine)

        // Cleanup removes temporary directory completely
        let tempDirPath = previewItem.tempDirectory.url.path
        previewItem.cleanup()
        #expect(!FileManager.default.fileExists(atPath: tempDirPath))
    }

    @Test("Rejects directory entries and insufficient disk space cleanly")
    func rejectsDirectoryAndLowDiskSpace() async throws {
        let engine = try TestFixtures.makeEngine()
        let listing = try await engine.list(url: TestFixtures.fixture("sample.zip"))

        let extractor = QuickLookPreviewExtractor(registry: QuickLookTempRegistry())
        let dirEntry = try #require(listing.entriesByPath["docs"])
        do {
            _ = try await extractor.extractForPreview(
                engine: engine,
                archiveURL: TestFixtures.fixture("sample.zip"),
                listing: listing,
                entry: dirEntry,
                password: nil
            )
            Issue.record("Expected error when previewing a directory")
        } catch {
            // Expected
        }

        let fileEntry = try #require(listing.entriesByPath["hello.txt"])
        let lowSpaceExtractor = QuickLookPreviewExtractor(
            registry: QuickLookTempRegistry(),
            availableSpaceProvider: { _ in 512 }
        )
        do {
            _ = try await lowSpaceExtractor.extractForPreview(
                engine: engine,
                archiveURL: TestFixtures.fixture("sample.zip"),
                listing: listing,
                entry: fileEntry,
                password: nil
            )
            Issue.record("Expected insufficientDiskSpace error")
        } catch ArchiveError.insufficientDiskSpace {
            // Expected
        }
    }
}
