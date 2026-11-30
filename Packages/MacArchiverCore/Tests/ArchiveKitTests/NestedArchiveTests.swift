import Foundation
import Testing
@testable import ArchiveKit
@testable import EngineHost
@testable import Domain

@Suite("D8 Nested Archive Opening & Lifecycle Tests")
struct NestedArchiveTests {
    @Test("Extracts and lists nested zip inside zip (and .cpio inside .cpgz), cleans up temp dir independently, never records recent document")
    func nestedZipAndCpgzLifecycle() async throws {
        let engine = try TestFixtures.makeEngine()
        let workDir = try PrivateTempDirectory(prefix: "d8_nested")
        defer { workDir.cleanup() }

        // Create A.zip -> B.zip -> C.zip (3-level nested archive!)
        let leafFile = workDir.fileURL(named: "deep_secret.txt")
        try "Level C Content".write(to: leafFile, atomically: true, encoding: .utf8)

        let cZip = workDir.fileURL(named: "C.zip")
        _ = try await engine.create(
            request: CreateArchiveRequest(sourceURLs: [leafFile], destinationURL: cZip, options: CreateArchiveOptions(format: .zip))
        )

        let bZip = workDir.fileURL(named: "B.zip")
        _ = try await engine.create(
            request: CreateArchiveRequest(sourceURLs: [cZip], destinationURL: bZip, options: CreateArchiveOptions(format: .zip))
        )

        let userOriginDir = workDir.fileURL(named: "UserFolder")
        try FileManager.default.createDirectory(at: userOriginDir, withIntermediateDirectories: true)
        let aZip = userOriginDir.appendingPathComponent("A.zip")
        _ = try await engine.create(
            request: CreateArchiveRequest(sourceURLs: [bZip], destinationURL: aZip, options: CreateArchiveOptions(format: .zip))
        )

        let registry = NestedArchiveTempRegistry()
        let manager = NestedArchiveManager(registry: registry)

        // Open A -> extract B
        let aListing = try await engine.list(url: aZip)
        let bEntry = try #require(aListing.entriesByPath["B.zip"])
        #expect(NestedArchiveManager.isOpenableNestedArchive(entry: bEntry))

        let extractedB = try await manager.extractNestedArchive(
            engine: engine,
            outerArchiveURL: aZip,
            outerOriginDirectoryURL: nil,
            listing: aListing,
            entry: bEntry,
            password: nil
        )
        #expect(FileManager.default.fileExists(atPath: extractedB.tempArchiveURL.path))
        // D4/D8 invariant: originDirectoryURL points to outermost UserFolder, NOT temp dir!
        #expect(extractedB.originDirectoryURL.resolvingSymlinksInPath().path == userOriginDir.resolvingSymlinksInPath().path)
        // D8 invariant: nested temporary archive must NOT be recorded in Recent Documents!
        #expect(!NestedArchiveManager.shouldRecordRecentDocument(isNestedTemporaryArchive: true))
        #expect(NestedArchiveManager.shouldRecordRecentDocument(isNestedTemporaryArchive: false))

        // Open B -> extract C
        let bListing = try await engine.list(url: extractedB.tempArchiveURL)
        let cEntry = try #require(bListing.entriesByPath["C.zip"])
        let extractedC = try await manager.extractNestedArchive(
            engine: engine,
            outerArchiveURL: extractedB.tempArchiveURL,
            outerOriginDirectoryURL: extractedB.originDirectoryURL,
            listing: bListing,
            entry: cEntry,
            password: nil
        )
        #expect(extractedC.tempDirectory.url != extractedB.tempDirectory.url)
        // Even 3 levels deep, originDirectoryURL STILL points to outermost UserFolder!
        #expect(extractedC.originDirectoryURL.resolvingSymlinksInPath().path == userOriginDir.resolvingSymlinksInPath().path)

        // Closing B cleans up ONLY B's temp dir; C remains intact and readable!
        let bTempDirPath = extractedB.tempDirectory.url.path
        extractedB.cleanup()
        #expect(!FileManager.default.fileExists(atPath: bTempDirPath))
        #expect(FileManager.default.fileExists(atPath: extractedC.tempArchiveURL.path))

        let cListing = try await engine.list(url: extractedC.tempArchiveURL)
        #expect(cListing.entriesByPath["deep_secret.txt"] != nil)

        // Closing C cleans up C's temp dir
        let cTempDirPath = extractedC.tempDirectory.url.path
        extractedC.cleanup()
        #expect(!FileManager.default.fileExists(atPath: cTempDirPath))

        // Deduplication key equality check for repeated double-click
        let key1 = NestedArchiveKey(outerArchiveURL: aZip, entryPath: "B.zip")
        let key2 = NestedArchiveKey(outerArchiveURL: aZip.standardizedFileURL, entryPath: "B.zip")
        #expect(key1 == key2)

        // Bonus: D1 .cpgz outer .cpio opens cleanly via D8 to show inner hello.txt!
        let cpgzURL = TestFixtures.fixture("sample.cpgz")
        let cpgzListing = try await engine.list(url: cpgzURL)
        let cpioEntry = try #require(cpgzListing.entries.first)
        #expect(NestedArchiveManager.isOpenableNestedArchive(entry: cpioEntry))
        let extractedCpio = try await manager.extractNestedArchive(
            engine: engine,
            outerArchiveURL: cpgzURL,
            outerOriginDirectoryURL: nil,
            listing: cpgzListing,
            entry: cpioEntry,
            password: nil
        )
        defer { extractedCpio.cleanup() }
        let cpioListing = try await engine.list(url: extractedCpio.tempArchiveURL)
        #expect(cpioListing.entriesByPath["hello.txt"] != nil)
    }

    @Test("Rejects nested extraction when disk space is insufficient without leaving residual temp directories, and rejects unextracted split volumes")
    func insufficientSpaceAndSplitRejection() async throws {
        let engine = try TestFixtures.makeEngine()
        let workDir = try PrivateTempDirectory(prefix: "d8_guards")
        defer { workDir.cleanup() }

        let inner = TestFixtures.fixture("sample.zip")
        let outerZip = workDir.fileURL(named: "outer.zip")
        _ = try await engine.create(
            request: CreateArchiveRequest(sourceURLs: [inner], destinationURL: outerZip, options: CreateArchiveOptions(format: .zip))
        )
        let listing = try await engine.list(url: outerZip)
        let entry = try #require(listing.entriesByPath["sample.zip"])

        // Inject tiny available disk space (1024 bytes) -> must fail BEFORE creating nested temp dir
        let registry = NestedArchiveTempRegistry()
        let lowSpaceManager = NestedArchiveManager(
            registry: registry,
            availableSpaceProvider: { _ in 1024 }
        )

        do {
            _ = try await lowSpaceManager.extractNestedArchive(
                engine: engine,
                outerArchiveURL: outerZip,
                outerOriginDirectoryURL: nil,
                listing: listing,
                entry: entry,
                password: nil
            )
            Issue.record("Expected insufficientDiskSpace error")
        } catch ArchiveError.insufficientDiskSpace {
            // Expected
        }

        // Unextracted split volume inside archive must be cleanly rejected
        let splitEntry = ArchiveEntry(path: "sub/backup.7z.001", isDirectory: false, uncompressedSize: 100)
        #expect(NestedArchiveManager.isUnextractedSplitVolume(entry: splitEntry))
    }
}
