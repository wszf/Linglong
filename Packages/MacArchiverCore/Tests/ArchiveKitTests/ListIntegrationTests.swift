import Foundation
import Testing
@testable import ArchiveKit
@testable import EngineHost
@testable import Domain

enum TestFixtures {
    static let projectRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    static let sevenZipURL: URL = projectRoot.appendingPathComponent("Helpers/7zz")
    static let fixturesDir: URL = projectRoot.appendingPathComponent("Tests/Fixtures")

    static let samplePassword = "secret123"

    static func fixture(_ name: String) -> URL {
        fixturesDir.appendingPathComponent(name)
    }

    static func makeEngine() throws -> SevenZipEngine {
        try SevenZipEngine(customExecutableURL: sevenZipURL)
    }
}

@Suite("ArchiveKit List Integration Tests")
struct ListIntegrationTests {
    @Test("Lists zip archive with nested directories")
    func listZip() async throws {
        let engine = try TestFixtures.makeEngine()
        let listing = try await engine.list(url: TestFixtures.fixture("sample.zip"))
        #expect(listing.format == .zip)
        #expect(!listing.requiresPasswordToList)
        #expect(listing.entriesByPath["hello.txt"] != nil)
        #expect(listing.entriesByPath["docs/readme.md"] != nil)
        #expect(listing.entriesByPath["docs/sub/notes.txt"] != nil)
        #expect(listing.entriesByPath["empty_dir"]?.isDirectory == true)
    }

    @Test("Lists solid 7z archive and preserves nil packedSize for solid subsequent entries")
    func listSolid7z() async throws {
        let engine = try TestFixtures.makeEngine()
        let listing = try await engine.list(url: TestFixtures.fixture("sample.7z"))
        #expect(listing.format == .sevenZ)
        #expect(listing.isSolid)
        let files = listing.entries.filter { !$0.isDirectory }
        #expect(files.count == 3)
        // At least one subsequent entry in a solid block has nil packedSize
        #expect(files.contains { $0.packedSize == nil })
    }

    @Test("Lists real compressed RAR5 fixture")
    func listRar5() async throws {
        let engine = try TestFixtures.makeEngine()
        let listing = try await engine.list(url: TestFixtures.fixture("sample_rar5_compressed.rar"))
        #expect(listing.format == .rar5)
        let entry = try #require(listing.entriesByPath["test.bin"])
        #expect(entry.uncompressedSize == 1200)
        #expect(entry.packedSize == 361)
    }

    @Test("Lists RAR4 fixture including symlink entry")
    func listRar4() async throws {
        let engine = try TestFixtures.makeEngine()
        let listing = try await engine.list(url: TestFixtures.fixture("sample_rar4.rar"))
        #expect(listing.format == .rar)
        #expect(listing.entriesByPath["test.txt"] != nil)
        #expect(listing.entriesByPath["testdir/test.txt"] != nil)
        #expect(listing.entriesByPath["testlink"]?.isSymbolicLink == true)
    }

    @Test("Lists tar, gz, bz2, and xz archives")
    func listTarAndSingleStreams() async throws {
        let engine = try TestFixtures.makeEngine()

        let tarListing = try await engine.list(url: TestFixtures.fixture("sample.tar"))
        #expect(tarListing.format == .tar)
        #expect(tarListing.entriesByPath["docs/sub/notes.txt"] != nil)

        let gzListing = try await engine.list(url: TestFixtures.fixture("sample.txt.gz"))
        #expect(gzListing.format == .gz)
        #expect(gzListing.entries.count == 1)

        let bz2Listing = try await engine.list(url: TestFixtures.fixture("sample.txt.bz2"))
        #expect(bz2Listing.format == .bz2)
        #expect(bz2Listing.entries.count == 1)
        #expect(bz2Listing.entries[0].path == "sample.txt")

        let xzListing = try await engine.list(url: TestFixtures.fixture("sample.txt.xz"))
        #expect(xzListing.format == .xz)
        #expect(xzListing.entries.count == 1)
        #expect(xzListing.entries[0].path == "sample.txt")
    }

    @Test("Lists compressed tar archives (.tar.gz, .tar.bz2, .tar.xz, renamed .tgz) drilling into inner tar files")
    func listCompressedTars() async throws {
        let engine = try TestFixtures.makeEngine()

        for (filename, expectedOuter) in [
            ("sample.tar.gz", OuterCompressionFormat.gz),
            ("sample.tar.bz2", OuterCompressionFormat.bz2),
            ("sample.tar.xz", OuterCompressionFormat.xz),
            ("renamed_archive.tgz", OuterCompressionFormat.gz),
        ] {
            let listing = try await engine.list(url: TestFixtures.fixture(filename))
            #expect(listing.format == .compressedTar(expectedOuter))
            #expect(listing.usesCompressedTarPipeline == true)
            // Must show inner tar files, NOT a single outer `.tar` entry!
            #expect(listing.entriesByPath["hello.txt"] != nil, "Missing inner hello.txt for \(filename)")
            #expect(listing.entriesByPath["docs/readme.md"] != nil, "Missing inner docs/readme.md for \(filename)")
            #expect(listing.entriesByPath["docs/sub/notes.txt"] != nil, "Missing inner docs/sub/notes.txt for \(filename)")
            #expect(listing.entriesByPath["sample.tar"] == nil, "Must not stop at outer .tar for \(filename)")
        }
    }

    @Test("Encrypted header 7z without password returns requiresPasswordToList placeholder without hanging")
    func listEncryptedHeadersWithoutPassword() async throws {
        let engine = try TestFixtures.makeEngine()
        let listing = try await engine.list(url: TestFixtures.fixture("encrypted_headers.7z"), password: nil)
        #expect(listing.requiresPasswordToList == true)
        #expect(listing.entries.isEmpty)
    }

    @Test("Encrypted header 7z with correct password lists entries cleanly")
    func listEncryptedHeadersWithPassword() async throws {
        let engine = try TestFixtures.makeEngine()
        let listing = try await engine.list(
            url: TestFixtures.fixture("encrypted_headers.7z"),
            password: TestFixtures.samplePassword
        )
        #expect(!listing.requiresPasswordToList)
        #expect(listing.entriesByPath["hello.txt"] != nil)
        #expect(listing.entriesByPath["docs/sub/notes.txt"] != nil)
    }
}
