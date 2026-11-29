import Foundation
import Testing
@testable import ArchiveKit
@testable import Domain

@Suite("TechnicalListParser Unit Tests")
struct TechnicalListParserTests {
    let parser = TechnicalListParser()

    @Test("Parses solid 7z with empty Packed Size, Windows backslashes, encrypted flag, and symlink/hardlink")
    func parsesComplexTechnicalListing() {
        let sampleOutput = """
        7-Zip (z) 26.05 (arm64) : Copyright (c) 1999-2026 Igor Pavlov

        Listing archive: sample.7z

        --
        Path = sample.7z
        Type = 7z
        Physical Size = 1024
        Solid = +
        Blocks = 1

        ----------
        Path = folder\\first.txt
        Size = 100
        Packed Size = 80
        Modified = 2026-05-01 12:30:45.1234567
        Attributes = A -rw-r--r--
        CRC = AABBCCDD
        Encrypted = +
        Method = LZMA2:12 7zAES:19
        UnknownFutureField = ignore-me

        Path = folder\\second.txt
        Size = 250
        Packed Size =
        Modified = 2026-05-01 12:31:00
        Attributes = A -rw-r--r--
        Encrypted = +
        Method = LZMA2:12 7zAES:19

        Path = links/sym
        Folder = -
        Size = 10
        Packed Size =
        Mode = lrwxrwxrwx
        Symbolic Link = ../outside.txt
        Hard Link =

        Path = links/hard
        Folder = -
        Size = 0
        Packed Size =
        Hard Link = folder/first.txt

        Path = empty_dir\\
        Folder = +
        Size = 0
        Packed Size = 0
        """

        let parsed = parser.parse(
            output: sampleOutput,
            archiveURL: URL(fileURLWithPath: "/tmp/sample.7z")
        )

        #expect(parsed.format == .sevenZ)
        #expect(parsed.isSolid == true)
        #expect(parsed.entries.count == 5)

        let first = parsed.entries[0]
        #expect(first.path == "folder/first.txt")
        #expect(first.rawPath == "folder\\first.txt")
        #expect(first.uncompressedSize == 100)
        #expect(first.packedSize == 80)
        #expect(first.encrypted == true)
        #expect(first.crc == "AABBCCDD")
        #expect(first.modified != nil)
        #expect(!first.isDirectory)

        let second = parsed.entries[1]
        #expect(second.path == "folder/second.txt")
        #expect(second.uncompressedSize == 250)
        #expect(second.packedSize == nil) // Solid subsequent entry must be nil, not 0

        let sym = parsed.entries[2]
        #expect(sym.path == "links/sym")
        #expect(sym.symbolicLinkTarget == "../outside.txt")
        #expect(sym.isSymbolicLink == true)

        let hard = parsed.entries[3]
        #expect(hard.path == "links/hard")
        #expect(hard.hardLinkTarget == "folder/first.txt")
        #expect(hard.isHardLink == true)

        let dir = parsed.entries[4]
        #expect(dir.path == "empty_dir")
        #expect(dir.isDirectory == true)
    }

    @Test("Derives entry filename for single-stream bz2/xz with no Path field")
    func derivesSingleStreamName() {
        let bz2Output = """
        --
        Path = /tmp/readme.txt.bz2
        Type = bzip2

        ----------
        Size =
        Packed Size =
        """
        let parsed = parser.parse(
            output: bz2Output,
            archiveURL: URL(fileURLWithPath: "/tmp/readme.txt.bz2")
        )
        #expect(parsed.format == .bz2)
        #expect(parsed.entries.count == 1)
        #expect(parsed.entries[0].path == "readme.txt")
        #expect(parsed.entries[0].packedSize == nil)
    }
}
