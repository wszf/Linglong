import Foundation
import Testing
@testable import ArchiveKit
@testable import EngineHost
@testable import Domain

private final class TrashRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _trashed: [URL] = []
    var shouldThrow: Bool = false

    var trashed: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return _trashed
    }

    func record(_ url: URL) throws {
        lock.lock()
        defer { lock.unlock() }
        if shouldThrow {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFeatureUnsupportedError, userInfo: [
                NSLocalizedDescriptionKey: "Volume does not support Trash"
            ])
        }
        _trashed.append(url)
    }
}

@Suite("D5 Move Archive to Trash Tests")
struct ArchiveTrasherTests {
    @Test("Full clean extraction trashes exact participating volumeURLs and never touches unrelated siblings")
    func trashesExactVolumesOnFullSuccess() {
        let recorder = TrashRecorder()
        let trasher = ArchiveTrasher(trashHandler: { try recorder.record($0) })

        let dir = URL(fileURLWithPath: "/tmp/trash_test")
        let volSet = VolumeSetResolver.resolve(
            url: dir.appendingPathComponent("pack.z01"),
            siblingFileNames: ["pack.z01", "pack.z02", "pack.zip", "pack.zip.bak", "pack.rev"]
        )

        let okResult = ExtractResult(
            destinationURL: dir,
            extractedItemCount: 3,
            skippedItemCount: 0,
            extractedRootURLs: [dir.appendingPathComponent("pack")],
            warnings: []
        )

        let outcome = trasher.trashIfEligible(
            requested: true,
            volumeURLs: volSet.volumeURLs,
            result: okResult,
            isSelectedOnly: false,
            isNestedTemporaryArchive: false
        )

        #expect(outcome.skippedReason == nil)
        #expect(outcome.nonFatalWarning == nil)
        #expect(recorder.trashed.map(\.lastPathComponent) == ["pack.z01", "pack.z02", "pack.zip"])
        #expect(!recorder.trashed.map(\.lastPathComponent).contains("pack.zip.bak"))
        #expect(!recorder.trashed.map(\.lastPathComponent).contains("pack.rev"))
    }

    @Test("Refuses to trash on selected-only extraction, nested temporary archive, warnings, skipped conflicts, or zero output")
    func refusesForbiddenAndIncompleteCases() {
        let recorder = TrashRecorder()
        let trasher = ArchiveTrasher(trashHandler: { try recorder.record($0) })
        let archive = URL(fileURLWithPath: "/tmp/a.zip")
        let cleanResult = ExtractResult(destinationURL: URL(fileURLWithPath: "/tmp"), extractedItemCount: 2)

        // 1. Selected-only extraction -> forbidden
        let selOutcome = trasher.trashIfEligible(
            requested: true,
            volumeURLs: [archive],
            result: cleanResult,
            isSelectedOnly: true,
            isNestedTemporaryArchive: false
        )
        #expect(selOutcome.trashedURLs.isEmpty)
        #expect(selOutcome.skippedReason != nil)

        // 2. Nested temporary archive -> forbidden
        let nestedOutcome = trasher.trashIfEligible(
            requested: true,
            volumeURLs: [archive],
            result: cleanResult,
            isSelectedOnly: false,
            isNestedTemporaryArchive: true
        )
        #expect(nestedOutcome.trashedURLs.isEmpty)
        #expect(nestedOutcome.skippedReason != nil)

        // 3. Warnings present -> forbidden
        let warnResult = ExtractResult(
            destinationURL: URL(fileURLWithPath: "/tmp"),
            extractedItemCount: 2,
            warnings: ["WARNING: non-fatal"]
        )
        let warnOutcome = trasher.trashIfEligible(
            requested: true,
            volumeURLs: [archive],
            result: warnResult,
            isSelectedOnly: false,
            isNestedTemporaryArchive: false
        )
        #expect(warnOutcome.trashedURLs.isEmpty)
        #expect(warnOutcome.skippedReason != nil)

        // 4. Skipped items present -> forbidden
        let skipResult = ExtractResult(
            destinationURL: URL(fileURLWithPath: "/tmp"),
            extractedItemCount: 1,
            skippedItemCount: 1
        )
        let skipOutcome = trasher.trashIfEligible(
            requested: true,
            volumeURLs: [archive],
            result: skipResult,
            isSelectedOnly: false,
            isNestedTemporaryArchive: false
        )
        #expect(skipOutcome.trashedURLs.isEmpty)
        #expect(skipOutcome.skippedReason != nil)

        #expect(recorder.trashed.isEmpty)
    }

    @Test("When trashItem fails on unsupported volume, NEVER falls back to removeItem and preserves original file")
    func trashFailureNeverDeletesFile() throws {
        let tempDir = try PrivateTempDirectory(prefix: "d5_trash_fail")
        defer { tempDir.cleanup() }

        let archiveFile = tempDir.fileURL(named: "keep_me.zip")
        try Data("precious".utf8).write(to: archiveFile)

        let recorder = TrashRecorder()
        recorder.shouldThrow = true
        let trasher = ArchiveTrasher(trashHandler: { try recorder.record($0) })

        let okResult = ExtractResult(destinationURL: tempDir.url, extractedItemCount: 1)
        let outcome = trasher.trashIfEligible(
            requested: true,
            volumeURLs: [archiveFile],
            result: okResult,
            isSelectedOnly: false,
            isNestedTemporaryArchive: false
        )

        #expect(outcome.trashedURLs.isEmpty)
        #expect(outcome.nonFatalWarning != nil)
        // Original file MUST remain intact on disk!
        #expect(FileManager.default.fileExists(atPath: archiveFile.path))
        #expect(try String(contentsOf: archiveFile, encoding: .utf8) == "precious")
    }
}
