import Foundation
import Darwin
import Testing
@testable import ArchiveKit
@testable import EngineHost
@testable import Domain

@Suite("D10 Quarantine Propagation (XATTR_NOFOLLOW) & Mtime Preservation Tests")
struct QuarantineAndMetadataTests {
    private static let sampleQuarantineData = Data("0081;674a1234;Safari;00000000-0000-0000-0000-000000000001".utf8)

    @Test("Propagates com.apple.quarantine across extract, drag-out, nested open, .app bundles, and skips non-quarantined sources")
    func quarantineAcrossAllExits() async throws {
        let engine = try TestFixtures.makeEngine()
        let workDir = try PrivateTempDirectory(prefix: "d10_quarantine")
        defer { workDir.cleanup() }

        // Build an archive containing a normal file, a fake .app bundle, and an inner.zip
        let srcDir = workDir.fileURL(named: "src")
        let appContents = srcDir.appendingPathComponent("Demo.app/Contents/MacOS")
        try FileManager.default.createDirectory(at: appContents, withIntermediateDirectories: true)
        try "#!/bin/sh\necho hi\n".write(to: appContents.appendingPathComponent("Demo"), atomically: true, encoding: .utf8)
        try "readme".write(to: srcDir.appendingPathComponent("note.txt"), atomically: true, encoding: .utf8)

        let innerZip = srcDir.appendingPathComponent("inner.zip")
        try FileManager.default.copyItem(at: TestFixtures.fixture("sample.zip"), to: innerZip)

        let quarantinedZip = workDir.fileURL(named: "downloaded.zip")
        _ = try await engine.create(
            request: CreateArchiveRequest(
                sourceURLs: [
                    srcDir.appendingPathComponent("Demo.app"),
                    srcDir.appendingPathComponent("note.txt"),
                    innerZip,
                ],
                destinationURL: quarantinedZip,
                options: CreateArchiveOptions(format: .zip)
            )
        )

        // Attach com.apple.quarantine to downloaded.zip
        let wroteQ = QuarantinePropagator.writeQuarantine(Self.sampleQuarantineData, toSingleItemAt: quarantinedZip)
        #expect(wroteQ)
        #expect(QuarantinePropagator.readQuarantine(from: quarantinedZip) == Self.sampleQuarantineData)

        // 1. Normal extraction -> files AND .app bundle inherit quarantine
        let outDir = workDir.fileURL(named: "out_q")
        _ = try await engine.extract(
            request: ExtractRequest(
                archiveURL: quarantinedZip,
                destinationURL: outDir,
                overwritePolicy: .overwriteAll
            )
        )
        #expect(QuarantinePropagator.readQuarantine(from: outDir.appendingPathComponent("note.txt")) == Self.sampleQuarantineData)
        #expect(QuarantinePropagator.readQuarantine(from: outDir.appendingPathComponent("Demo.app")) == Self.sampleQuarantineData)
        #expect(QuarantinePropagator.readQuarantine(from: outDir.appendingPathComponent("Demo.app/Contents/MacOS/Demo")) == Self.sampleQuarantineData)

        // 2. Drag-out promise -> inherits quarantine
        let listing = try await engine.list(url: quarantinedZip)
        let noteEntry = try #require(listing.entriesByPath["note.txt"])
        let draggedURL = workDir.fileURL(named: "dragged_note.txt")
        try await engine.extractEntryForPromise(
            archiveURL: quarantinedZip,
            listing: listing,
            entry: noteEntry,
            promisedURL: draggedURL,
            password: nil
        )
        #expect(QuarantinePropagator.readQuarantine(from: draggedURL) == Self.sampleQuarantineData)

        // 3. Nested archive open -> inner temp zip inherits quarantine
        let innerEntry = try #require(listing.entriesByPath["inner.zip"])
        let manager = NestedArchiveManager(registry: NestedArchiveTempRegistry())
        let extractedNested = try await manager.extractNestedArchive(
            engine: engine,
            outerArchiveURL: quarantinedZip,
            outerOriginDirectoryURL: nil,
            listing: listing,
            entry: innerEntry,
            password: nil
        )
        defer { extractedNested.cleanup() }
        #expect(QuarantinePropagator.readQuarantine(from: extractedNested.tempArchiveURL) == Self.sampleQuarantineData)

        // 4. Clean source archive WITHOUT quarantine -> MUST NOT fabricate quarantine on extracted files
        let cleanZip = workDir.fileURL(named: "clean.zip")
        try FileManager.default.copyItem(at: TestFixtures.fixture("sample.zip"), to: cleanZip)
        _ = Darwin.removexattr(cleanZip.path, QuarantinePropagator.attributeName, XATTR_NOFOLLOW)
        let outClean = workDir.fileURL(named: "out_clean")
        _ = try await engine.extract(
            request: ExtractRequest(
                archiveURL: cleanZip,
                destinationURL: outClean,
                overwritePolicy: .overwriteAll
            )
        )
        #expect(QuarantinePropagator.readQuarantine(from: outClean.appendingPathComponent("hello.txt")) == nil)
    }

    @Test("QuarantinePropagator uses XATTR_NOFOLLOW and NEVER writes quarantine to external symlink targets")
    func quarantineNeverFollowsSymlinks() throws {
        let workDir = try PrivateTempDirectory(prefix: "d10_symlink_q")
        defer { workDir.cleanup() }

        let outsideFile = workDir.fileURL(named: "outside_target.txt")
        try "untouched".write(to: outsideFile, atomically: true, encoding: .utf8)
        _ = Darwin.removexattr(outsideFile.path, QuarantinePropagator.attributeName, XATTR_NOFOLLOW)

        let treeDir = workDir.fileURL(named: "tree")
        try FileManager.default.createDirectory(at: treeDir, withIntermediateDirectories: true)
        let normalFile = treeDir.appendingPathComponent("inside.txt")
        try "inside".write(to: normalFile, atomically: true, encoding: .utf8)
        let symlink = treeDir.appendingPathComponent("escape_link")
        try FileManager.default.createSymbolicLink(atPath: symlink.path, withDestinationPath: outsideFile.path)

        QuarantinePropagator.applyQuarantine(Self.sampleQuarantineData, recursivelyAt: treeDir)

        #expect(QuarantinePropagator.readQuarantine(from: normalFile) == Self.sampleQuarantineData)
        // External symlink target MUST remain completely untouched!
        #expect(QuarantinePropagator.readQuarantine(from: outsideFile) == nil)
    }

    @Test("Preserves original file mtime (within 2s FAT tolerance) across zip/7z extraction AND EXDEV copyItem fallback")
    func mtimePreservationIncludingCopyFallback() async throws {
        let engine = try TestFixtures.makeEngine()
        let workDir = try PrivateTempDirectory(prefix: "d10_mtime")
        defer { workDir.cleanup() }

        // Set a distinct historical mtime (2023-05-15 10:30:00 UTC) before archiving
        let expectedDate = Date(timeIntervalSince1970: 1_684_146_600)
        let srcFile = workDir.fileURL(named: "dated.txt")
        try "Timestamped content".write(to: srcFile, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: expectedDate], ofItemAtPath: srcFile.path)

        let preArchiveAttrs = try FileManager.default.attributesOfItem(atPath: srcFile.path)
        let originalMtime = try #require(preArchiveAttrs[.modificationDate] as? Date)

        for (ext, format) in [("zip", CreateArchiveFormat.zip), ("7z", CreateArchiveFormat.sevenZ)] {
            let archiveURL = workDir.fileURL(named: "dated.\(ext)")
            _ = try await engine.create(
                request: CreateArchiveRequest(
                    sourceURLs: [srcFile],
                    destinationURL: archiveURL,
                    options: CreateArchiveOptions(format: format)
                )
            )

            let outDir = workDir.fileURL(named: "out_\(ext)")
            _ = try await engine.extract(
                request: ExtractRequest(
                    archiveURL: archiveURL,
                    destinationURL: outDir,
                    overwritePolicy: .overwriteAll
                )
            )

            let extractedURL = outDir.appendingPathComponent("dated.txt")
            let postAttrs = try FileManager.default.attributesOfItem(atPath: extractedURL.path)
            let extractedMtime = try #require(postAttrs[.modificationDate] as? Date)
            // Allow 2s FAT precision tolerance
            #expect(abs(extractedMtime.timeIntervalSince(originalMtime)) <= 2.0, "mtime drift too large for .\(ext)")
        }

        // Explicitly exercise EXDEV copyItem fallback path in StagingMover
        let stageDir = workDir.fileURL(named: "fake_stage")
        try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)
        let stagedFile = stageDir.appendingPathComponent("copy_dated.txt")
        try "copy fallback".write(to: stagedFile, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: expectedDate], ofItemAtPath: stagedFile.path)

        let copyDest = workDir.fileURL(named: "copy_dest")
        let copyMover = StagingMover(forceCopyFallback: true)
        let outcome = try await copyMover.moveVerifiedTreeWithOutcome(
            from: stageDir,
            to: copyDest,
            overwritePolicy: .overwriteAll,
            rootFolderPolicy: .never,
            archiveStem: nil,
            isSelectedExtraction: false,
            conflictHandler: nil
        )
        #expect(outcome.movedItemCount == 1)
        let landedFile = copyDest.appendingPathComponent("copy_dated.txt")
        let copyAttrs = try FileManager.default.attributesOfItem(atPath: landedFile.path)
        let copiedMtime = try #require(copyAttrs[.modificationDate] as? Date)
        #expect(abs(copiedMtime.timeIntervalSince(originalMtime)) <= 1.0)
    }
}
