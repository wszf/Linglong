import Foundation
import UniformTypeIdentifiers
import Testing
@testable import ArchiveKit
@testable import EngineHost
@testable import Domain

@Suite("Drag-Out Promise Tests")
struct DragOutPromiseTests {
    @Test("DragOutPathResolver computes stripped filename, UTType, and exact staged path")
    func pathResolverUnit() {
        let resolver = DragOutPathResolver()

        let fileEntry = ArchiveEntry(path: "docs/sub/report.pdf", isDirectory: false, uncompressedSize: 120)
        #expect(resolver.promisedFileName(for: fileEntry) == "report.pdf")
        #expect(resolver.promisedUTTypeIdentifier(for: fileEntry) == UTType.pdf.identifier)
        let stagedFile = resolver.stagedItemURL(in: URL(fileURLWithPath: "/tmp/stage"), for: fileEntry)
        #expect(stagedFile.path == "/tmp/stage/docs/sub/report.pdf")

        let dirEntry = ArchiveEntry(path: "docs/sub", isDirectory: true)
        #expect(resolver.promisedFileName(for: dirEntry) == "sub")
        #expect(resolver.promisedUTTypeIdentifier(for: dirEntry) == UTType.folder.identifier)
        let stagedDir = resolver.stagedItemURL(in: URL(fileURLWithPath: "/tmp/stage"), for: dirEntry)
        #expect(stagedDir.path == "/tmp/stage/docs/sub")
    }

    @Test("Promise extraction strips parent folders and lands file directly at promisedURL (zip & .tar.gz)")
    func promiseLandsFileDirectlyAtPromisedURL() async throws {
        let engine = try TestFixtures.makeEngine()

        for fixtureName in ["sample.zip", "sample.tar.gz"] {
            let archiveURL = TestFixtures.fixture(fixtureName)
            let listing = try await engine.list(url: archiveURL)
            let entry = try #require(listing.entriesByPath["docs/sub/notes.txt"])

            let dropDir = try PrivateTempDirectory(prefix: "drop-target")
            defer { dropDir.cleanup() }
            let promisedURL = dropDir.url.appendingPathComponent("notes.txt")

            try await engine.extractEntryForPromise(
                archiveURL: archiveURL,
                listing: listing,
                entry: entry,
                promisedURL: promisedURL,
                password: nil
            )

            // Exact promised file exists with exact content
            #expect(FileManager.default.fileExists(atPath: promisedURL.path))
            #expect(try String(contentsOf: promisedURL, encoding: .utf8) == "Deep file content with UTF-8 中文内容.\n")
            // Archive parent folder `docs/` MUST NOT leak into drop directory!
            #expect(!FileManager.default.fileExists(atPath: dropDir.url.appendingPathComponent("docs").path))
        }
    }

    @Test("Promise extraction for directory entry moves entire subtree to promised directory URL")
    func promiseLandsDirectorySubtree() async throws {
        let engine = try TestFixtures.makeEngine()
        let archiveURL = TestFixtures.fixture("sample.zip")
        let listing = try await engine.list(url: archiveURL)
        let dirEntry = try #require(listing.entriesByPath["docs"])

        let dropDir = try PrivateTempDirectory(prefix: "drop-dir")
        defer { dropDir.cleanup() }
        let promisedDirURL = dropDir.url.appendingPathComponent("docs")

        try await engine.extractEntryForPromise(
            archiveURL: archiveURL,
            listing: listing,
            entry: dirEntry,
            promisedURL: promisedDirURL,
            password: nil
        )

        #expect(FileManager.default.fileExists(atPath: promisedDirURL.appendingPathComponent("readme.md").path))
        #expect(FileManager.default.fileExists(atPath: promisedDirURL.appendingPathComponent("sub/notes.txt").path))
    }

    @Test("Promise extraction works for real compressed RAR5 fixture")
    func promiseRar5() async throws {
        let engine = try TestFixtures.makeEngine()
        let archiveURL = TestFixtures.fixture("sample_rar5_compressed.rar")
        let listing = try await engine.list(url: archiveURL)
        let entry = try #require(listing.entriesByPath["test.bin"])

        let dropDir = try PrivateTempDirectory(prefix: "drop-rar5")
        defer { dropDir.cleanup() }
        let promisedURL = dropDir.url.appendingPathComponent("test.bin")

        try await engine.extractEntryForPromise(
            archiveURL: archiveURL,
            listing: listing,
            entry: entry,
            promisedURL: promisedURL,
            password: nil
        )

        let attrs = try FileManager.default.attributesOfItem(atPath: promisedURL.path)
        #expect((attrs[.size] as? NSNumber)?.intValue == 1200)
    }
}
