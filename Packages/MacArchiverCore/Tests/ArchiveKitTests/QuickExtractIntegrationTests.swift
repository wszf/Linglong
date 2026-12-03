import Foundation
import Darwin
import Testing
@testable import ArchiveKit
@testable import EngineHost
@testable import Domain

private final class ScriptedPasswordQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [String?]

    init(_ responses: [String?]) {
        self.responses = responses
    }

    func next() -> String? {
        lock.lock()
        defer { lock.unlock() }
        if responses.isEmpty { return nil }
        return responses.removeFirst()
    }
}

private final class CapturedDestinations: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [ResolvedExtractDestination] = []

    func append(_ item: ResolvedExtractDestination) {
        lock.lock()
        defer { lock.unlock() }
        items.append(item)
    }

    func all() -> [ResolvedExtractDestination] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

@Suite("Quick Extract Collision Naming & Safety Integration Tests")
struct QuickExtractIntegrationTests {
    private static let sampleQuarantine = Data("0081;674a1234;Safari;00000000-0000-0000-0000-000000000009".utf8)

    @Test("StagingMover.makeUniqueDestinationURL skips existing spaceIndex candidates on disk and preserves parenthesized default")
    func stagingMoverUniqueDestinationOnDisk() throws {
        let dir = try PrivateTempDirectory(prefix: "qe_unique_disk")
        defer { dir.cleanup() }
        let mover = StagingMover()

        // Existing `x` and `x 2` -> `.spaceIndex` picks `x 3`
        try "0".write(to: dir.fileURL(named: "x"), atomically: true, encoding: .utf8)
        try "2".write(to: dir.fileURL(named: "x 2"), atomically: true, encoding: .utf8)
        let nextX = mover.makeUniqueDestinationURL(for: dir.fileURL(named: "x"), isDirectory: false, style: .spaceIndex)
        #expect(nextX.lastPathComponent == "x 3")

        // Default `.parenthesized` picks `x (1)`
        let parenX = mover.makeUniqueDestinationURL(for: dir.fileURL(named: "x"))
        #expect(parenX.lastPathComponent == "x (1)")

        // Extensioned file `file.txt` + `file 2.txt` -> `file 3.txt`
        try "0".write(to: dir.fileURL(named: "file.txt"), atomically: true, encoding: .utf8)
        try "2".write(to: dir.fileURL(named: "file 2.txt"), atomically: true, encoding: .utf8)
        let nextFile = mover.makeUniqueDestinationURL(for: dir.fileURL(named: "file.txt"), isDirectory: false, style: .spaceIndex)
        #expect(nextFile.lastPathComponent == "file 3.txt")

        // Dotfiles
        try "0".write(to: dir.fileURL(named: ".gitignore"), atomically: true, encoding: .utf8)
        let nextGitignore = mover.makeUniqueDestinationURL(for: dir.fileURL(named: ".gitignore"), isDirectory: false, style: .spaceIndex)
        #expect(nextGitignore.lastPathComponent == ".gitignore 2")

        try "0".write(to: dir.fileURL(named: ".env.local"), atomically: true, encoding: .utf8)
        let nextEnv = mover.makeUniqueDestinationURL(for: dir.fileURL(named: ".env.local"), isDirectory: false, style: .spaceIndex)
        #expect(nextEnv.lastPathComponent == ".env 2.local")

        // Dotted directory `release-1.2` -> `release-1.2 2` (NOT `release-1 2.2`)
        let dottedDir = dir.fileURL(named: "release-1.2")
        try FileManager.default.createDirectory(at: dottedDir, withIntermediateDirectories: true)
        let nextDir = mover.makeUniqueDestinationURL(for: dottedDir, isDirectory: true, style: .spaceIndex)
        #expect(nextDir.lastPathComponent == "release-1.2 2")
    }

    @Test("Single top-level directory conflict renames entire folder without merging, altering mtime, or spreading quarantine (zip and 7z)")
    func singleTopLevelDirectoryConflictSafety() async throws {
        let engine = try TestFixtures.makeEngine()
        let workDir = try PrivateTempDirectory(prefix: "qe_single_dir_safe")
        defer { workDir.cleanup() }

        let srcTree = workDir.fileURL(named: "src")
        let srcFolder = srcTree.appendingPathComponent("MyFolder")
        try FileManager.default.createDirectory(at: srcFolder, withIntermediateDirectories: true)
        try "FROM_ARCHIVE".write(to: srcFolder.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)

        for (ext, format) in [("zip", CreateArchiveFormat.zip), ("7z", CreateArchiveFormat.sevenZ)] {
            let archiveURL = workDir.fileURL(named: "SinglePack.\(ext)")
            _ = try await engine.create(
                request: CreateArchiveRequest(
                    sourceURLs: [srcFolder],
                    destinationURL: archiveURL,
                    options: CreateArchiveOptions(format: format)
                )
            )
            // Quarantine the archive so we can verify quarantine does NOT leak into pre-existing user folder
            #expect(QuarantinePropagator.writeQuarantine(Self.sampleQuarantine, toSingleItemAt: archiveURL))

            let dest = workDir.fileURL(named: "dest_\(ext)")
            let existingFolder = dest.appendingPathComponent("MyFolder")
            try FileManager.default.createDirectory(at: existingFolder, withIntermediateDirectories: true)
            let existingA = existingFolder.appendingPathComponent("a.txt")
            let existingKeep = existingFolder.appendingPathComponent("existing.txt")
            try "ORIGINAL".write(to: existingA, atomically: true, encoding: .utf8)
            try "KEEP".write(to: existingKeep, atomically: true, encoding: .utf8)

            // Assign a distinct historical mtime to the pre-existing folder and strip any quarantine xattr
            let originalMtime = Date(timeIntervalSince1970: 1_640_995_200) // 2022-01-01 00:00:00 UTC
            try FileManager.default.setAttributes([.modificationDate: originalMtime], ofItemAtPath: existingFolder.path)
            _ = Darwin.removexattr(existingFolder.path, QuarantinePropagator.attributeName, XATTR_NOFOLLOW)
            _ = Darwin.removexattr(existingA.path, QuarantinePropagator.attributeName, XATTR_NOFOLLOW)
            _ = Darwin.removexattr(existingKeep.path, QuarantinePropagator.attributeName, XATTR_NOFOLLOW)

            let beforeAttrs = try FileManager.default.attributesOfItem(atPath: existingFolder.path)
            let beforeMtime = try #require(beforeAttrs[.modificationDate] as? Date)

            // First extraction collides with pre-existing MyFolder -> must create MyFolder 2 without touching MyFolder!
            let res2 = try await engine.extract(
                request: ExtractRequest(
                    archiveURL: archiveURL,
                    destinationURL: dest,
                    overwritePolicy: .autoRename,
                    rootFolderPolicy: .whenMultipleTopLevel,
                    collisionNaming: .spaceIndex
                )
            )

            #expect(res2.extractedRootURLs.map(\.lastPathComponent) == ["MyFolder 2"])
            #expect(try String(contentsOf: existingA, encoding: .utf8) == "ORIGINAL")
            #expect(try String(contentsOf: existingKeep, encoding: .utf8) == "KEEP")
            #expect(!FileManager.default.fileExists(atPath: existingFolder.appendingPathComponent("a 2.txt").path))

            let afterAttrs = try FileManager.default.attributesOfItem(atPath: existingFolder.path)
            let afterMtime = try #require(afterAttrs[.modificationDate] as? Date)
            #expect(afterMtime == beforeMtime, "Pre-existing folder mtime was modified for .\(ext)")

            // Original folder & files must NOT receive quarantine; newly extracted MyFolder 2 MUST receive it
            #expect(QuarantinePropagator.readQuarantine(from: existingFolder) == nil)
            #expect(QuarantinePropagator.readQuarantine(from: existingKeep) == nil)
            #expect(QuarantinePropagator.readQuarantine(from: dest.appendingPathComponent("MyFolder 2/a.txt")) == Self.sampleQuarantine)
            #expect(try String(contentsOf: dest.appendingPathComponent("MyFolder 2/a.txt"), encoding: .utf8) == "FROM_ARCHIVE")

            // Second extraction creates MyFolder 3
            let res3 = try await engine.extract(
                request: ExtractRequest(
                    archiveURL: archiveURL,
                    destinationURL: dest,
                    overwritePolicy: .autoRename,
                    rootFolderPolicy: .whenMultipleTopLevel,
                    collisionNaming: .spaceIndex
                )
            )
            #expect(res3.extractedRootURLs.map(\.lastPathComponent) == ["MyFolder 3"])
            #expect(try String(contentsOf: dest.appendingPathComponent("MyFolder 3/a.txt"), encoding: .utf8) == "FROM_ARCHIVE")

            // Clean destination: single-root extracts directly as MyFolder without extra SinglePack wrapper
            let cleanDest = workDir.fileURL(named: "clean_\(ext)")
            let cleanRes = try await engine.extract(
                request: ExtractRequest(
                    archiveURL: archiveURL,
                    destinationURL: cleanDest,
                    overwritePolicy: .autoRename,
                    rootFolderPolicy: .whenMultipleTopLevel,
                    collisionNaming: .spaceIndex
                )
            )
            #expect(cleanRes.extractedRootURLs.map(\.lastPathComponent) == ["MyFolder"])
            #expect(FileManager.default.fileExists(atPath: cleanDest.appendingPathComponent("MyFolder/a.txt").path))
            #expect(!FileManager.default.fileExists(atPath: cleanDest.appendingPathComponent("SinglePack").path))
        }
    }

    @Test("Multi-root zip/7z and dotted directory names auto-rename with spaceIndex without splitting version dots")
    func multiRootAndDottedDirectoryCollision() async throws {
        let engine = try TestFixtures.makeEngine()
        let workDir = try PrivateTempDirectory(prefix: "qe_dotted_multi")
        defer { workDir.cleanup() }

        // 1. Multi-root fixtures (sample.zip and sample.7z) -> sample/, sample 2/
        for fixtureName in ["sample.zip", "sample.7z"] {
            let dest = workDir.fileURL(named: "dest_\(fixtureName)")
            let r1 = try await engine.extract(
                request: ExtractRequest(
                    archiveURL: TestFixtures.fixture(fixtureName),
                    destinationURL: dest,
                    overwritePolicy: .autoRename,
                    rootFolderPolicy: .whenMultipleTopLevel,
                    collisionNaming: .spaceIndex
                )
            )
            #expect(r1.extractedRootURLs.map(\.lastPathComponent) == ["sample"])

            let r2 = try await engine.extract(
                request: ExtractRequest(
                    archiveURL: TestFixtures.fixture(fixtureName),
                    destinationURL: dest,
                    overwritePolicy: .autoRename,
                    rootFolderPolicy: .whenMultipleTopLevel,
                    collisionNaming: .spaceIndex
                )
            )
            #expect(r2.extractedRootURLs.map(\.lastPathComponent) == ["sample 2"])
            #expect(FileManager.default.fileExists(atPath: dest.appendingPathComponent("sample 2/hello.txt").path))
        }

        // 2. Multi-root archive named app-1.0.zip -> app-1.0/, app-1.0 2/ (NOT app-1 2.0)
        let appZip = workDir.fileURL(named: "app-1.0.zip")
        try FileManager.default.copyItem(at: TestFixtures.fixture("sample.zip"), to: appZip)
        let destApp = workDir.fileURL(named: "dest_app")
        let a1 = try await engine.extract(
            request: ExtractRequest(
                archiveURL: appZip,
                destinationURL: destApp,
                overwritePolicy: .autoRename,
                rootFolderPolicy: .whenMultipleTopLevel,
                collisionNaming: .spaceIndex
            )
        )
        let a2 = try await engine.extract(
            request: ExtractRequest(
                archiveURL: appZip,
                destinationURL: destApp,
                overwritePolicy: .autoRename,
                rootFolderPolicy: .whenMultipleTopLevel,
                collisionNaming: .spaceIndex
            )
        )
        #expect(a1.extractedRootURLs.map(\.lastPathComponent) == ["app-1.0"])
        #expect(a2.extractedRootURLs.map(\.lastPathComponent) == ["app-1.0 2"])
        #expect(FileManager.default.fileExists(atPath: destApp.appendingPathComponent("app-1.0 2/hello.txt").path))

        // 3. Single-directory archive containing release-1.2/ -> release-1.2/, release-1.2 2/
        let relSrc = workDir.fileURL(named: "rel_src/release-1.2")
        try FileManager.default.createDirectory(at: relSrc, withIntermediateDirectories: true)
        try "v1.2".write(to: relSrc.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        let relZip = workDir.fileURL(named: "rel.zip")
        _ = try await engine.create(
            request: CreateArchiveRequest(
                sourceURLs: [relSrc],
                destinationURL: relZip,
                options: CreateArchiveOptions(format: .zip)
            )
        )
        let destRel = workDir.fileURL(named: "dest_rel")
        let d1 = try await engine.extract(
            request: ExtractRequest(
                archiveURL: relZip,
                destinationURL: destRel,
                overwritePolicy: .autoRename,
                rootFolderPolicy: .whenMultipleTopLevel,
                collisionNaming: .spaceIndex
            )
        )
        let d2 = try await engine.extract(
            request: ExtractRequest(
                archiveURL: relZip,
                destinationURL: destRel,
                overwritePolicy: .autoRename,
                rootFolderPolicy: .whenMultipleTopLevel,
                collisionNaming: .spaceIndex
            )
        )
        #expect(d1.extractedRootURLs.map(\.lastPathComponent) == ["release-1.2"])
        #expect(d2.extractedRootURLs.map(\.lastPathComponent) == ["release-1.2 2"])
        #expect(FileManager.default.fileExists(atPath: destRel.appendingPathComponent("release-1.2 2/notes.txt").path))
    }

    @Test("Single top-level file conflicts preserve original bytes and use spaceIndex naming for extensioned, extensionless, and dotfiles")
    func singleTopLevelFileConflicts() async throws {
        let engine = try TestFixtures.makeEngine()
        let workDir = try PrivateTempDirectory(prefix: "qe_single_file")
        defer { workDir.cleanup() }

        let cases: [(name: String, expected2: String, expected3: String?)] = [
            ("report.txt", "report 2.txt", "report 3.txt"),
            ("LICENSE", "LICENSE 2", nil),
            (".gitignore", ".gitignore 2", nil),
            (".env.local", ".env 2.local", nil),
        ]

        for (index, item) in cases.enumerated() {
            let srcDir = workDir.fileURL(named: "src_\(index)")
            try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
            let srcFile = srcDir.appendingPathComponent(item.name)
            try "ARCHIVE_DATA".write(to: srcFile, atomically: true, encoding: .utf8)

            let zipURL = workDir.fileURL(named: "pack_\(index).zip")
            _ = try await engine.create(
                request: CreateArchiveRequest(
                    sourceURLs: [srcFile],
                    destinationURL: zipURL,
                    options: CreateArchiveOptions(format: .zip)
                )
            )

            let dest = workDir.fileURL(named: "dest_\(index)")
            try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
            let existing = dest.appendingPathComponent(item.name)
            try "ORIGINAL_BYTES".write(to: existing, atomically: true, encoding: .utf8)

            let r2 = try await engine.extract(
                request: ExtractRequest(
                    archiveURL: zipURL,
                    destinationURL: dest,
                    overwritePolicy: .autoRename,
                    rootFolderPolicy: .whenMultipleTopLevel,
                    collisionNaming: .spaceIndex
                )
            )
            #expect(r2.extractedRootURLs.map(\.lastPathComponent) == [item.expected2])
            #expect(try String(contentsOf: existing, encoding: .utf8) == "ORIGINAL_BYTES")
            #expect(try String(contentsOf: dest.appendingPathComponent(item.expected2), encoding: .utf8) == "ARCHIVE_DATA")

            if let expected3 = item.expected3 {
                let r3 = try await engine.extract(
                    request: ExtractRequest(
                        archiveURL: zipURL,
                        destinationURL: dest,
                        overwritePolicy: .autoRename,
                        rootFolderPolicy: .whenMultipleTopLevel,
                        collisionNaming: .spaceIndex
                    )
                )
                #expect(r3.extractedRootURLs.map(\.lastPathComponent) == [expected3])
                #expect(try String(contentsOf: dest.appendingPathComponent(expected3), encoding: .utf8) == "ARCHIVE_DATA")
            }
        }
    }

    @Test("Repeated extraction of single folder with __MACOSX and .DS_Store skips metadata artifacts completely")
    func macMetadataSkippedOnRepeatedExtract() async throws {
        let engine = try TestFixtures.makeEngine()
        let workDir = try PrivateTempDirectory(prefix: "qe_macosx")
        defer { workDir.cleanup() }

        let src = workDir.fileURL(named: "src")
        try FileManager.default.createDirectory(at: src.appendingPathComponent("MyFolder"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: src.appendingPathComponent("__MACOSX"), withIntermediateDirectories: true)
        try "hello".write(to: src.appendingPathComponent("MyFolder/a.txt"), atomically: true, encoding: .utf8)
        try "meta".write(to: src.appendingPathComponent("__MACOSX/._a.txt"), atomically: true, encoding: .utf8)
        try "ds".write(to: src.appendingPathComponent(".DS_Store"), atomically: true, encoding: .utf8)

        let zipURL = workDir.fileURL(named: "FinderArchive.zip")
        _ = try await engine.create(
            request: CreateArchiveRequest(
                sourceURLs: [
                    src.appendingPathComponent("MyFolder"),
                    src.appendingPathComponent("__MACOSX"),
                    src.appendingPathComponent(".DS_Store"),
                ],
                destinationURL: zipURL,
                options: CreateArchiveOptions(format: .zip)
            )
        )

        let dest = workDir.fileURL(named: "dest")
        let r1 = try await engine.extract(
            request: ExtractRequest(
                archiveURL: zipURL,
                destinationURL: dest,
                overwritePolicy: .autoRename,
                rootFolderPolicy: .whenMultipleTopLevel,
                collisionNaming: .spaceIndex
            )
        )
        let r2 = try await engine.extract(
            request: ExtractRequest(
                archiveURL: zipURL,
                destinationURL: dest,
                overwritePolicy: .autoRename,
                rootFolderPolicy: .whenMultipleTopLevel,
                collisionNaming: .spaceIndex
            )
        )

        #expect(r1.extractedRootURLs.map(\.lastPathComponent) == ["MyFolder"])
        #expect(r2.extractedRootURLs.map(\.lastPathComponent) == ["MyFolder 2"])
        let destContents = Set(try FileManager.default.contentsOfDirectory(atPath: dest.path))
        #expect(destContents == ["MyFolder", "MyFolder 2"])
    }

    @Test("Encrypted archives preserve spaceIndex collisionNaming through extractWithPasswordRetry, multi-password ZIP, and BatchExtractCoordinator")
    func encryptedArchivesPreserveSpaceIndex() async throws {
        let engine = try TestFixtures.makeEngine()
        let workDir = try PrivateTempDirectory(prefix: "qe_encrypted")
        defer { workDir.cleanup() }

        // 1. encrypted_zip_aes.zip & encrypted_headers.7z through extractWithPasswordRetry
        for (fixtureName, stem) in [("encrypted_zip_aes.zip", "encrypted_zip_aes"), ("encrypted_headers.7z", "encrypted_headers")] {
            let dest = workDir.fileURL(named: "dest_\(stem)")
            for expectedRoot in [stem, "\(stem) 2"] {
                let supplier = ScriptedPasswordQueue([TestFixtures.samplePassword])
                let outcome = try await engine.extractWithPasswordRetry(
                    request: ExtractRequest(
                        archiveURL: TestFixtures.fixture(fixtureName),
                        destinationURL: dest,
                        overwritePolicy: .autoRename,
                        rootFolderPolicy: .whenMultipleTopLevel,
                        collisionNaming: .spaceIndex
                    ),
                    passwordProvider: { _ in supplier.next() }
                )
                #expect(outcome.result.extractedRootURLs.map(\.lastPathComponent) == [expectedRoot])
                #expect(FileManager.default.fileExists(atPath: dest.appendingPathComponent("\(expectedRoot)/hello.txt").path))
            }
            #expect(!FileManager.default.fileExists(atPath: dest.appendingPathComponent("\(stem) (1)").path))
        }

        // 2. Multi-password ZIP honors rootFolderPolicy, collisionNaming, and extractedRootURLs
        let fileA = workDir.fileURL(named: "a.txt")
        let fileB = workDir.fileURL(named: "b.txt")
        try "A".write(to: fileA, atomically: true, encoding: .utf8)
        try "B".write(to: fileB, atomically: true, encoding: .utf8)
        let multiZip = workDir.fileURL(named: "multipw.zip")
        let runner = ProcessRunner()
        let c1 = try await runner.run(
            executableURL: TestFixtures.sevenZipURL,
            arguments: ["a", "-tzip", "-mem=AES256", "-p", "-y", "--", multiZip.path, fileA.path],
            stdinData: Data("passA\n".utf8)
        )
        #expect(c1.exitCode == 0)
        let c2 = try await runner.run(
            executableURL: TestFixtures.sevenZipURL,
            arguments: ["a", "-tzip", "-mem=AES256", "-p", "-y", "--", multiZip.path, fileB.path],
            stdinData: Data("passB\n".utf8)
        )
        #expect(c2.exitCode == 0)

        let multiDest = workDir.fileURL(named: "dest_multipw")
        for expectedRoot in ["multipw", "multipw 2"] {
            let supplier = ScriptedPasswordQueue(["passA", "passB"])
            let outcome = try await engine.extractWithPasswordRetry(
                request: ExtractRequest(
                    archiveURL: multiZip,
                    destinationURL: multiDest,
                    overwritePolicy: .autoRename,
                    rootFolderPolicy: .whenMultipleTopLevel,
                    collisionNaming: .spaceIndex
                ),
                passwordProvider: { _ in supplier.next() }
            )
            #expect(outcome.result.extractedRootURLs.map(\.lastPathComponent) == [expectedRoot])
            #expect(FileManager.default.fileExists(atPath: multiDest.appendingPathComponent("\(expectedRoot)/a.txt").path))
            #expect(FileManager.default.fileExists(atPath: multiDest.appendingPathComponent("\(expectedRoot)/b.txt").path))
        }

        // 3. BatchExtractCoordinator propagates collisionNaming = .spaceIndex
        let batchDest = workDir.fileURL(named: "dest_batch")
        let coordinator = BatchExtractCoordinator(engine: engine)
        let batchOptions = BatchExtractOptions(
            destinationMode: .customDirectory(batchDest),
            rootFolderPolicy: .whenMultipleTopLevel,
            overwritePolicy: .autoRename,
            collisionNaming: .spaceIndex
        )
        let first = await coordinator.extractSingle(
            volumeSet: VolumeSetResolver.resolve(url: TestFixtures.fixture("sample.zip")),
            options: batchOptions
        )
        let second = await coordinator.extractSingle(
            volumeSet: VolumeSetResolver.resolve(url: TestFixtures.fixture("sample.zip")),
            options: batchOptions
        )
        #expect(first.succeeded && first.extractedRootURLs.map(\.lastPathComponent) == ["sample"])
        #expect(second.succeeded && second.extractedRootURLs.map(\.lastPathComponent) == ["sample 2"])
    }

    @Test("Cancelling password prompt on one archive marks it cancelled without aborting subsequent archives in extractSingle queue")
    func passwordCancelDoesNotAbortNextItem() async throws {
        let engine = try TestFixtures.makeEngine()
        let workDir = try PrivateTempDirectory(prefix: "qe_pw_cancel")
        defer { workDir.cleanup() }

        let outDir = workDir.fileURL(named: "out")
        let coordinator = BatchExtractCoordinator(engine: engine)
        let options = BatchExtractOptions(
            destinationMode: .customDirectory(outDir),
            rootFolderPolicy: .whenMultipleTopLevel,
            overwritePolicy: .autoRename,
            collisionNaming: .spaceIndex
        )

        let queue = BatchExtractCoordinator.deduplicateArchiveURLs([
            TestFixtures.fixture("encrypted_zip_aes.zip"),
            TestFixtures.fixture("sample.zip"),
        ])
        #expect(queue.count == 2)

        var outcomes: [BatchExtractItemOutcome] = []
        for item in queue {
            let outcome = await coordinator.extractSingle(
                volumeSet: item,
                options: options,
                passwordProvider: { _ in nil }
            )
            outcomes.append(outcome)
        }

        #expect(outcomes.count == 2)
        #expect(outcomes[0].succeeded == false)
        #expect(outcomes[0].wasCancelled == true)
        #expect(outcomes[0].errorMessage == nil)

        #expect(outcomes[1].succeeded == true)
        #expect(outcomes[1].wasCancelled == false)
        #expect(outcomes[1].extractedRootURLs.map(\.lastPathComponent) == ["sample"])
        #expect(FileManager.default.fileExists(atPath: outDir.appendingPathComponent("sample/hello.txt").path))
    }

    @Test("Unwritable source directory falls back to fallbackDownloadsDirectory and reports didFallbackToDownloads")
    func unwritableSourceFallsBackToDownloads() async throws {
        let engine = try TestFixtures.makeEngine()
        let workDir = try PrivateTempDirectory(prefix: "qe_ro_fallback")
        defer { workDir.cleanup() }

        let readOnlyDir = workDir.fileURL(named: "readonly_src")
        let fallbackDir = workDir.fileURL(named: "downloads_fallback")
        try FileManager.default.createDirectory(at: readOnlyDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fallbackDir, withIntermediateDirectories: true)

        let archiveInRO = readOnlyDir.appendingPathComponent("sample.zip")
        try FileManager.default.copyItem(at: TestFixtures.fixture("sample.zip"), to: archiveInRO)

        // Make source directory read-only and guarantee permissions are restored before temp cleanup
        #expect(Darwin.chmod(readOnlyDir.path, 0o555) == 0)
        defer { _ = Darwin.chmod(readOnlyDir.path, 0o755) }

        // Confirm filesystem actually treats the directory as unwritable (skip assertion only if running as root)
        guard !FileManager.default.isWritableFile(atPath: readOnlyDir.path) else {
            return
        }

        let coordinator = BatchExtractCoordinator(engine: engine)
        let captured = CapturedDestinations()
        let outcome = await coordinator.extractSingle(
            volumeSet: VolumeSetResolver.resolve(url: archiveInRO),
            options: BatchExtractOptions(
                destinationMode: .currentFolder,
                rootFolderPolicy: .whenMultipleTopLevel,
                overwritePolicy: .autoRename,
                collisionNaming: .spaceIndex,
                fallbackDownloadsDirectory: fallbackDir
            ),
            onDestinationResolved: { resolved in
                captured.append(resolved)
            }
        )

        #expect(outcome.succeeded == true)
        #expect(outcome.didFallbackToDownloads == true)
        #expect(outcome.destinationURL?.standardizedFileURL == fallbackDir.standardizedFileURL)
        #expect(captured.all().first?.didFallbackFromUnwritableSource == true)
        #expect(FileManager.default.fileExists(atPath: fallbackDir.appendingPathComponent("sample/hello.txt").path))
    }
}
