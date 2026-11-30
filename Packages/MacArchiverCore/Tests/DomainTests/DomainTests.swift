import Foundation
import Testing
@testable import Domain

@Suite("Domain Model Tests")
struct DomainTests {
    @Test("ArchiveFormat detects single and multi-segment tar extensions")
    func formatDetection() {
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.zip")) == .zip)
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.rar")) == .rar)
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.7z")) == .sevenZ)
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.tar")) == .tar)
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.gz")) == .gz)
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.bz2")) == .bz2)
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.xz")) == .xz)
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.tar.gz")) == .compressedTar(.gz))
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.tgz")) == .compressedTar(.gz))
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.tar.bz2")) == .compressedTar(.bz2))
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.tbz")) == .compressedTar(.bz2))
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.tbz2")) == .compressedTar(.bz2))
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.tar.xz")) == .compressedTar(.xz))
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.txz")) == .compressedTar(.xz))
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.tar.zst")) == .compressedTar(.zst))
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.tzst")) == .compressedTar(.zst))
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.tar.Z")) == .compressedTar(.z))
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.taz")) == .compressedTar(.z))
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.Z")) == .z)
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.zst")) == .zst)
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.lzma")) == .lzma)
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.cab")) == .cab)
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.cpgz")) == .cpgz)
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.cbz")) == .zip)
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.cbr")) == .rar)
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.001")) == .split)
        #expect(!ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.cpgz")).isCompressedTar)
    }

    @Test("ArchiveEntry normalizes Windows backslashes and preserves optional packedSize")
    func entryNormalization() {
        let entry = ArchiveEntry(
            path: "dir\\sub\\file.txt",
            isDirectory: false,
            uncompressedSize: 1024,
            packedSize: nil
        )
        #expect(entry.path == "dir/sub/file.txt")
        #expect(entry.name == "file.txt")
        #expect(entry.parentPath == "dir/sub")
        #expect(entry.packedSize == nil)
    }

    @Test("ArchiveListing synthesizes missing intermediate directories")
    func listingSynthesizesParentDirs() {
        let leaf = ArchiveEntry(path: "a/b/c.txt", isDirectory: false, uncompressedSize: 42, packedSize: 20)
        let listing = ArchiveListing(
            archiveURL: URL(fileURLWithPath: "/tmp/test.zip"),
            format: .zip,
            entries: [leaf]
        )
        #expect(listing.entriesByPath["a"]?.isDirectory == true)
        #expect(listing.entriesByPath["a"]?.isSynthetic == true)
        #expect(listing.entriesByPath["a/b"]?.isDirectory == true)
        #expect(listing.entriesByPath["a/b/c.txt"]?.uncompressedSize == 42)
        #expect(listing.rootChildren.count == 1)
        #expect(listing.rootChildren[0].name == "a")
        #expect(listing.rootChildren[0].children.count == 1)
        #expect(listing.rootChildren[0].children[0].name == "b")
        #expect(listing.rootChildren[0].children[0].children[0].name == "c.txt")
    }
}
