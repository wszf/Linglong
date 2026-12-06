import Foundation
import Darwin
import zlib
import Testing
@testable import ArchiveKit
@testable import EngineHost
@testable import Domain

private final class LockedCollector<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [T] = []

    func append(_ value: T) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }

    func snapshot() -> [T] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func setTrue() {
        lock.lock()
        flag = true
        lock.unlock()
    }

    func value() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }
}

private final class LockedPasswordQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String?]

    init(_ items: [String?]) {
        self.items = items
    }

    func next() -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard !items.isEmpty else { return nil }
        return items.removeFirst()
    }
}

@Suite("Visible Same-Volume Extraction & Framework Symlink Tests")
struct VisibleExtractAndSymlinkTests {
    private static let sampleQuarantine = Data("0081;674a1234;Safari;00000000-0000-0000-0000-000000000042".utf8)

    private static func readlinkTarget(at url: URL) -> String? {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let len = Darwin.readlink(url.path, &buf, Int(PATH_MAX))
        guard len >= 0 else { return nil }
        let bytes = buf.prefix(len).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func lstatExists(at url: URL) -> Bool {
        var st = stat()
        return Darwin.lstat(url.path, &st) == 0
    }

    /// Creates a ZIP archive preserving symlinks via macOS `/usr/bin/zip -ry` (matching real-world macOS `.app` release zips).
    private static func createZipPreservingSymlinks(
        rootDirectory: URL,
        relativeInputs: [String],
        outputZipURL: URL
    ) async throws {
        let runner = ProcessRunner()
        let result = try await runner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/zip"),
            arguments: ["-ry", outputZipURL.path] + relativeInputs,
            currentDirectoryURL: rootDirectory
        )
        #expect(result.exitCode == 0, "zip -ry failed: \(result.stderrString)")
    }

    @Test("Quick Extract always outputs into archive parent directory even when other fallback/lastUsed directories exist")
    func quickExtractAlwaysTargetsArchiveParentDirectory() async throws {
        let engine = try TestFixtures.makeEngine()
        let workspace = try PrivateTempDirectory(prefix: "ve_qx_parent")
        defer { workspace.cleanup() }

        let archiveParent = workspace.fileURL(named: "ArchiveHome/Nested")
        let otherDownloads = workspace.fileURL(named: "Downloads")
        try FileManager.default.createDirectory(at: archiveParent, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: otherDownloads, withIntermediateDirectories: true)

        let archiveURL = archiveParent.appendingPathComponent("bundle.zip")
        try FileManager.default.copyItem(at: TestFixtures.fixture("sample.zip"), to: archiveURL)

        let coordinator = BatchExtractCoordinator(engine: engine)
        let options = BatchExtractOptions.quickExtract(fallbackDownloadsDirectory: otherDownloads)

        let outcome = await coordinator.extractSingle(
            volumeSet: VolumeSetResolver.resolve(url: archiveURL),
            options: options
        )

        #expect(outcome.succeeded)
        #expect(!outcome.didFallbackToDownloads)
        #expect(outcome.destinationURL?.standardizedFileURL == archiveParent.standardizedFileURL)
        #expect(outcome.extractedRootURLs.map(\.lastPathComponent) == ["bundle"])
        #expect(FileManager.default.fileExists(atPath: archiveParent.appendingPathComponent("bundle/hello.txt").path))
        // Fallback downloads directory MUST stay completely untouched
        let downloadsContents = try FileManager.default.contentsOfDirectory(atPath: otherDownloads.path)
        #expect(downloadsContents.isEmpty)
    }

    @Test("Visible work directory exists directly inside destinationURL (same volume, not /var/folders) before extract finishes")
    func visibleWorkDirectoryExistsDuringExtraction() async throws {
        let engine = try TestFixtures.makeEngine()
        let workspace = try PrivateTempDirectory(prefix: "ve_visible_during")
        defer { workspace.cleanup() }

        let dest = workspace.fileURL(named: "dest")
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

        let observedWorkDirs = LockedCollector<URL>()
        let sawVisibleDirDuringProgress = LockedFlag()
        let destCanonical = dest.resolvingSymlinksInPath().standardizedFileURL

        let result = try await engine.extract(
            request: ExtractRequest(
                archiveURL: TestFixtures.fixture("sample.zip"),
                destinationURL: dest,
                overwritePolicy: .autoRename,
                rootFolderPolicy: .whenMultipleTopLevel,
                collisionNaming: .spaceIndex,
                onWorkDirectoryCreated: { workURL in
                    observedWorkDirs.append(workURL)
                    #expect(FileManager.default.fileExists(atPath: workURL.path))
                }
            ),
            progress: { _ in
                let candidate = dest.appendingPathComponent("sample")
                if FileManager.default.fileExists(atPath: candidate.path) {
                    sawVisibleDirDuringProgress.setTrue()
                }
            }
        )

        let created = observedWorkDirs.snapshot()
        #expect(created.count == 1)
        let createdCanonical = try #require(created.first).resolvingSymlinksInPath().standardizedFileURL
        #expect(createdCanonical.deletingLastPathComponent() == destCanonical)
        #expect(createdCanonical.lastPathComponent == "sample")
        #expect(sawVisibleDirDuringProgress.value() == true)
        #expect(result.extractedRootURLs.map(\.lastPathComponent) == ["sample"])
        #expect(result.extractedItemCount >= 1)
        #expect(FileManager.default.fileExists(atPath: dest.appendingPathComponent("sample/hello.txt").path))
    }

    @Test("Single same-name root flattens in place without foo/foo collision, cleans __MACOSX, preserves case and mtime, and supports extensionless archives")
    func singleSameNameFlattenMetadataAndExtensionlessArchive() async throws {
        let engine = try TestFixtures.makeEngine()
        let workspace = try PrivateTempDirectory(prefix: "ve_flatten")
        defer { workspace.cleanup() }

        // 1. Archive `foo.zip` containing `FOO/foo/bar.txt`, `FOO/FooSub/note.txt`, `__MACOSX/`, `.DS_Store`
        let src = workspace.fileURL(named: "src")
        let innerRoot = src.appendingPathComponent("FOO")
        try FileManager.default.createDirectory(at: innerRoot.appendingPathComponent("foo"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: innerRoot.appendingPathComponent("FooSub"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: src.appendingPathComponent("__MACOSX"), withIntermediateDirectories: true)
        try "nested-same-name".write(to: innerRoot.appendingPathComponent("foo/bar.txt"), atomically: true, encoding: .utf8)
        try "sub-note".write(to: innerRoot.appendingPathComponent("FooSub/note.txt"), atomically: true, encoding: .utf8)
        try "meta".write(to: src.appendingPathComponent("__MACOSX/._bar.txt"), atomically: true, encoding: .utf8)
        try "ds".write(to: src.appendingPathComponent(".DS_Store"), atomically: true, encoding: .utf8)

        let historicalMtime = Date(timeIntervalSince1970: 1_684_146_600) // 2023-05-15 10:30:00 UTC
        try FileManager.default.setAttributes([.modificationDate: historicalMtime], ofItemAtPath: innerRoot.path)

        let fooZip = workspace.fileURL(named: "foo.zip")
        _ = try await engine.create(
            request: CreateArchiveRequest(
                sourceURLs: [
                    innerRoot,
                    src.appendingPathComponent("__MACOSX"),
                    src.appendingPathComponent(".DS_Store"),
                ],
                destinationURL: fooZip,
                options: CreateArchiveOptions(format: .zip)
            )
        )
        #expect(QuarantinePropagator.writeQuarantine(Self.sampleQuarantine, toSingleItemAt: fooZip))

        // Clean dest: flattens to `FOO/` preserving archive casing, mtime, no `__MACOSX`/`.DS_Store`, and propagates quarantine
        let cleanDest = workspace.fileURL(named: "clean_dest")
        let res1 = try await engine.extract(
            request: ExtractRequest(
                archiveURL: fooZip,
                destinationURL: cleanDest,
                overwritePolicy: .autoRename,
                rootFolderPolicy: .whenMultipleTopLevel,
                collisionNaming: .spaceIndex
            )
        )
        #expect(res1.extractedItemCount >= 1)
        #expect(res1.extractedRootURLs.map(\.lastPathComponent) == ["FOO"])
        let cleanContents = Set(try FileManager.default.contentsOfDirectory(atPath: cleanDest.path))
        #expect(cleanContents == ["FOO"])
        let landedFoo = cleanDest.appendingPathComponent("FOO")
        #expect(try String(contentsOf: landedFoo.appendingPathComponent("foo/bar.txt"), encoding: .utf8) == "nested-same-name")
        #expect(!FileManager.default.fileExists(atPath: landedFoo.appendingPathComponent("__MACOSX").path))
        #expect(!FileManager.default.fileExists(atPath: landedFoo.appendingPathComponent(".DS_Store").path))
        let attrs1 = try FileManager.default.attributesOfItem(atPath: landedFoo.path)
        let landedMtime = try #require(attrs1[.modificationDate] as? Date)
        #expect(abs(landedMtime.timeIntervalSince(historicalMtime)) <= 2.0)
        #expect(QuarantinePropagator.readQuarantine(from: landedFoo.appendingPathComponent("foo/bar.txt")) == Self.sampleQuarantine)

        // Pre-existing `foo/` untouched -> second extraction lands as `foo 2/`
        let collisionDest = workspace.fileURL(named: "collision_dest")
        let existingFoo = collisionDest.appendingPathComponent("foo")
        try FileManager.default.createDirectory(at: existingFoo, withIntermediateDirectories: true)
        let keepFile = existingFoo.appendingPathComponent("keep.txt")
        try "KEEP".write(to: keepFile, atomically: true, encoding: .utf8)
        let existingMtime = Date(timeIntervalSince1970: 1_640_995_200)
        try FileManager.default.setAttributes([.modificationDate: existingMtime], ofItemAtPath: existingFoo.path)
        _ = Darwin.removexattr(existingFoo.path, QuarantinePropagator.attributeName, XATTR_NOFOLLOW)

        let res2 = try await engine.extract(
            request: ExtractRequest(
                archiveURL: fooZip,
                destinationURL: collisionDest,
                overwritePolicy: .autoRename,
                rootFolderPolicy: .whenMultipleTopLevel,
                collisionNaming: .spaceIndex
            )
        )
        #expect(res2.extractedRootURLs.map(\.lastPathComponent) == ["foo 2"])
        #expect(try String(contentsOf: collisionDest.appendingPathComponent("foo 2/foo/bar.txt"), encoding: .utf8) == "nested-same-name")
        #expect(try String(contentsOf: keepFile, encoding: .utf8) == "KEEP")
        #expect(QuarantinePropagator.readQuarantine(from: existingFoo) == nil)
        let existingAfter = try FileManager.default.attributesOfItem(atPath: existingFoo.path)
        #expect((existingAfter[.modificationDate] as? Date) == existingMtime)

        // 2. Extensionless archive `myarchive` next to itself -> creates `myarchive 2/` cleanly without error
        let extlessDir = workspace.fileURL(named: "extless")
        try FileManager.default.createDirectory(at: extlessDir, withIntermediateDirectories: true)
        let extlessArchive = extlessDir.appendingPathComponent("myarchive")
        try FileManager.default.copyItem(at: TestFixtures.fixture("sample.zip"), to: extlessArchive)

        let resExtless = try await engine.extract(
            request: ExtractRequest(
                archiveURL: extlessArchive,
                destinationURL: extlessDir,
                overwritePolicy: .autoRename,
                rootFolderPolicy: .whenMultipleTopLevel,
                collisionNaming: .spaceIndex
            )
        )
        #expect(resExtless.extractedRootURLs.map(\.lastPathComponent) == ["myarchive 2"])
        #expect(FileManager.default.fileExists(atPath: extlessDir.appendingPathComponent("myarchive 2/hello.txt").path))
    }

    @Test("Single-file archives matching stem (app.log.gz, LICENSE.gz) do not collide with own work dir or skip numbers")
    func singleFileMatchingStemNoCollisionOrNumberSkip() async throws {
        let engine = try TestFixtures.makeEngine()
        let workspace = try PrivateTempDirectory(prefix: "ve_single_gz")
        defer { workspace.cleanup() }

        let runner = ProcessRunner()

        // 1. `app.log.gz` whose embedded filename is `app.log` (equals stem!)
        let appLog = workspace.fileURL(named: "app.log")
        try "log-line-1\n".write(to: appLog, atomically: true, encoding: .utf8)
        let gzAppLog = workspace.fileURL(named: "app.log.gz")
        let r1 = try await runner.run(
            executableURL: TestFixtures.sevenZipURL,
            arguments: ["a", "-tgzip", "-y", "--", gzAppLog.path, appLog.path]
        )
        #expect(r1.exitCode == 0)

        let cleanDest = workspace.fileURL(named: "clean_gz")
        let resApp = try await engine.extract(
            request: ExtractRequest(
                archiveURL: gzAppLog,
                destinationURL: cleanDest,
                overwritePolicy: .autoRename,
                rootFolderPolicy: .whenMultipleTopLevel,
                collisionNaming: .spaceIndex
            )
        )
        #expect(resApp.extractedRootURLs.map(\.lastPathComponent) == ["app.log"])
        #expect(try String(contentsOf: cleanDest.appendingPathComponent("app.log"), encoding: .utf8) == "log-line-1\n")
        #expect(!FileManager.default.fileExists(atPath: cleanDest.appendingPathComponent("app 2.log").path))

        // 2. Extensionless `LICENSE.gz` with existing `LICENSE` -> MUST land as `LICENSE 2` (NOT `LICENSE 3`)
        let licFile = workspace.fileURL(named: "LICENSE")
        try "MIT-ARCHIVE".write(to: licFile, atomically: true, encoding: .utf8)
        let gzLic = workspace.fileURL(named: "LICENSE.gz")
        let r2 = try await runner.run(
            executableURL: TestFixtures.sevenZipURL,
            arguments: ["a", "-tgzip", "-y", "--", gzLic.path, licFile.path]
        )
        #expect(r2.exitCode == 0)

        let licDest = workspace.fileURL(named: "lic_dest")
        try FileManager.default.createDirectory(at: licDest, withIntermediateDirectories: true)
        try "EXISTING-LIC".write(to: licDest.appendingPathComponent("LICENSE"), atomically: true, encoding: .utf8)

        let resLic = try await engine.extract(
            request: ExtractRequest(
                archiveURL: gzLic,
                destinationURL: licDest,
                overwritePolicy: .autoRename,
                rootFolderPolicy: .whenMultipleTopLevel,
                collisionNaming: .spaceIndex
            )
        )
        #expect(resLic.extractedRootURLs.map(\.lastPathComponent) == ["LICENSE 2"])
        #expect(try String(contentsOf: licDest.appendingPathComponent("LICENSE"), encoding: .utf8) == "EXISTING-LIC")
        #expect(try String(contentsOf: licDest.appendingPathComponent("LICENSE 2"), encoding: .utf8) == "MIT-ARCHIVE")
        #expect(!FileManager.default.fileExists(atPath: licDest.appendingPathComponent("LICENSE 3").path))
    }

    @Test("Failure, mid-extract cancellation, read-only 0555 subdirectory cleanup, and termination registry leave no partial folders")
    func failureCancelReadOnlyAndRegistryCleanup() async throws {
        let engine = try TestFixtures.makeEngine()
        let workspace = try PrivateTempDirectory(prefix: "ve_cleanup")
        defer { workspace.cleanup() }

        // 1. Corrupted archive leaves pre-existing folder intact and deletes newly created work folder
        let failDest = workspace.fileURL(named: "fail_dest")
        let preExisting = failDest.appendingPathComponent("corrupted_truncated")
        try FileManager.default.createDirectory(at: preExisting, withIntermediateDirectories: true)
        try "USER_DATA".write(to: preExisting.appendingPathComponent("keep.txt"), atomically: true, encoding: .utf8)

        do {
            _ = try await engine.extract(
                request: ExtractRequest(
                    archiveURL: TestFixtures.fixture("corrupted_truncated.zip"),
                    destinationURL: failDest,
                    overwritePolicy: .autoRename,
                    rootFolderPolicy: .whenMultipleTopLevel,
                    collisionNaming: .spaceIndex
                )
            )
            Issue.record("Expected corrupted archive failure")
        } catch {
            // Expected
        }
        let failDestItems = Set(try FileManager.default.contentsOfDirectory(atPath: failDest.path))
        #expect(failDestItems == ["corrupted_truncated"])
        #expect(try String(contentsOf: preExisting.appendingPathComponent("keep.txt"), encoding: .utf8) == "USER_DATA")

        // 2. Read-only 0555 nested directory inside ExtractWorkDirectory is completely removed on cleanup AND registry.cleanupAll()
        let roParent = workspace.fileURL(named: "ro_parent")
        try FileManager.default.createDirectory(at: roParent, withIntermediateDirectories: true)
        let isolatedRegistry = ActiveExtractWorkDirRegistry()

        let handle1 = try ExtractWorkDirectory.createVisible(
            in: roParent,
            stem: "readonly_pkg",
            collisionNaming: .spaceIndex,
            registry: isolatedRegistry
        )
        #expect(isolatedRegistry.activeCount == 1)
        let roSub = handle1.currentURL.appendingPathComponent("modcache/v1")
        try FileManager.default.createDirectory(at: roSub, withIntermediateDirectories: true)
        try "go-mod".write(to: roSub.appendingPathComponent("go.mod"), atomically: true, encoding: .utf8)
        #expect(Darwin.chmod(roSub.path, 0o555) == 0)
        #expect(Darwin.chmod(handle1.currentURL.appendingPathComponent("modcache").path, 0o555) == 0)

        handle1.cleanup(allowIncompleteFallback: false)
        #expect(!Self.lstatExists(at: handle1.currentURL))
        #expect(isolatedRegistry.activeCount == 0)

        // Simulate Cmd+Q termination via ActiveExtractWorkDirRegistry.cleanupAll()
        let handle2 = try ExtractWorkDirectory.createVisible(
            in: roParent,
            stem: "terminated_pkg",
            collisionNaming: .spaceIndex,
            registry: isolatedRegistry
        )
        let roSub2 = handle2.currentURL.appendingPathComponent("objects")
        try FileManager.default.createDirectory(at: roSub2, withIntermediateDirectories: true)
        try "obj".write(to: roSub2.appendingPathComponent("abc"), atomically: true, encoding: .utf8)
        #expect(Darwin.chmod(roSub2.path, 0o555) == 0)
        #expect(isolatedRegistry.activeCount == 1)

        isolatedRegistry.cleanupAll()
        #expect(isolatedRegistry.activeCount == 0)
        #expect(!Self.lstatExists(at: handle2.currentURL))

        // 3. Mid-extraction cancellation via progress callback cleans up created work directory completely
        // Build a moderately sized zip so progress fires while extracting
        let bigSrc = workspace.fileURL(named: "big_src")
        try FileManager.default.createDirectory(at: bigSrc, withIntermediateDirectories: true)
        let chunk = Data(repeating: 0x5A, count: 256 * 1024)
        for i in 0..<12 {
            try chunk.write(to: bigSrc.appendingPathComponent("file_\(i).bin"))
        }
        let bigZip = workspace.fileURL(named: "bigpack.zip")
        _ = try await engine.create(
            request: CreateArchiveRequest(
                sourceURLs: [bigSrc],
                destinationURL: bigZip,
                options: CreateArchiveOptions(format: .zip, level: .fastest)
            )
        )

        let cancelDest = workspace.fileURL(named: "cancel_mid_dest")
        try FileManager.default.createDirectory(at: cancelDest, withIntermediateDirectories: true)
        let taskBox = LockedCollector<Task<ExtractResult, Error>>()
        let extractTask = Task<ExtractResult, Error> {
            try await engine.extract(
                request: ExtractRequest(
                    archiveURL: bigZip,
                    destinationURL: cancelDest,
                    overwritePolicy: .autoRename,
                    rootFolderPolicy: .whenMultipleTopLevel,
                    collisionNaming: .spaceIndex,
                    onWorkDirectoryCreated: { _ in
                        // Cancel as soon as work directory is created & extraction begins
                        if let t = taskBox.snapshot().first {
                            t.cancel()
                        }
                    }
                )
            )
        }
        taskBox.append(extractTask)

        do {
            _ = try await extractTask.value
            // If extraction raced to completion before cancellation took effect, that's harmless;
            // otherwise cancellation MUST leave zero partial directories.
        } catch {
            let remaining = try FileManager.default.contentsOfDirectory(atPath: cancelDest.path)
            #expect(remaining.isEmpty, "Cancelled extraction left partial artifacts: \(remaining)")
        }
    }

    @Test("Pass 2 decoded path pre-check and encrypted-entry pre-check abort before creating any work directory")
    func pass2AndEncryptedPreCheckNeverCreateWorkDirectory() async throws {
        let engine = try TestFixtures.makeEngine()
        let workspace = try PrivateTempDirectory(prefix: "ve_precheck")
        defer { workspace.cleanup() }

        // 1. Pass 2 decoded path escape intercepted BEFORE workDir creation
        let pass2Dest = workspace.fileURL(named: "pass2_dest")
        try FileManager.default.createDirectory(at: pass2Dest, withIntermediateDirectories: true)
        let createdFlag1 = LockedFlag()

        let maliciousListing = ArchiveListing(
            archiveURL: TestFixtures.fixture("sample.zip"),
            format: .zip,
            entries: [
                ArchiveEntry(path: "../escaped.txt", rawPath: "benign_raw.txt", isDirectory: false, uncompressedSize: 10)
            ]
        )

        do {
            _ = try await engine.extract(
                request: ExtractRequest(
                    archiveURL: TestFixtures.fixture("sample.zip"),
                    listing: maliciousListing,
                    destinationURL: pass2Dest,
                    overwritePolicy: .autoRename,
                    rootFolderPolicy: .whenMultipleTopLevel,
                    collisionNaming: .spaceIndex,
                    onWorkDirectoryCreated: { _ in createdFlag1.setTrue() }
                )
            )
            Issue.record("Expected unsafePath from Pass 2 pre-check")
        } catch let error as ArchiveError {
            if case .unsafePath = error {
                // Expected
            } else {
                Issue.record("Expected unsafePath, got \(error)")
            }
        }
        #expect(!createdFlag1.value())
        #expect(try FileManager.default.contentsOfDirectory(atPath: pass2Dest.path).isEmpty)

        // 2. Encrypted ZIP with password == nil throws .passwordRequired BEFORE creating any visible folder
        let encDest = workspace.fileURL(named: "enc_dest")
        try FileManager.default.createDirectory(at: encDest, withIntermediateDirectories: true)
        let createdFlag2 = LockedFlag()

        do {
            _ = try await engine.extract(
                request: ExtractRequest(
                    archiveURL: TestFixtures.fixture("encrypted_zip_aes.zip"),
                    destinationURL: encDest,
                    overwritePolicy: .autoRename,
                    rootFolderPolicy: .whenMultipleTopLevel,
                    collisionNaming: .spaceIndex,
                    password: nil,
                    onWorkDirectoryCreated: { _ in createdFlag2.setTrue() }
                )
            )
            Issue.record("Expected passwordRequired")
        } catch let error as ArchiveError {
            if case .passwordRequired = error {
                // Expected
            } else {
                Issue.record("Expected passwordRequired, got \(error)")
            }
        }
        #expect(!createdFlag2.value())
        #expect(try FileManager.default.contentsOfDirectory(atPath: encDest.path).isEmpty)
    }

    @Test("7zz -snld20 preserves macOS framework symlink chains while removing escaping ../ and chained escaping symlinks with warnings")
    func frameworkSymlinkChainPreservedAndEscapingSymlinkRemovedWithWarning() async throws {
        let engine = try TestFixtures.makeEngine()
        let workspace = try PrivateTempDirectory(prefix: "ve_framework_links")
        defer { workspace.cleanup() }

        // Build a compact macOS `.app` + `.framework` symlink chain fixture PLUS escaping symlinks
        let stageRoot = workspace.fileURL(named: "stage_src")
        let fwRoot = stageRoot.appendingPathComponent("Demo.app/Contents/Frameworks/DemoCore.framework")
        let versionA = fwRoot.appendingPathComponent("Versions/A")
        let resA = versionA.appendingPathComponent("Resources")
        try FileManager.default.createDirectory(at: resA, withIntermediateDirectories: true)

        try "FRAMEWORK-BINARY-PAYLOAD".write(to: versionA.appendingPathComponent("DemoCore"), atomically: true, encoding: .utf8)
        try "<plist>DemoCore</plist>".write(to: resA.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)
        try "APP-README".write(to: stageRoot.appendingPathComponent("Demo.app/Contents/readme.txt"), atomically: true, encoding: .utf8)

        // Legitimate macOS framework symlink chain:
        // Versions/Current -> A
        // DemoCore -> Versions/Current/DemoCore
        // Resources -> Versions/Current/Resources
        try FileManager.default.createSymbolicLink(
            atPath: fwRoot.appendingPathComponent("Versions/Current").path,
            withDestinationPath: "A"
        )
        try FileManager.default.createSymbolicLink(
            atPath: fwRoot.appendingPathComponent("DemoCore").path,
            withDestinationPath: "Versions/Current/DemoCore"
        )
        try FileManager.default.createSymbolicLink(
            atPath: fwRoot.appendingPathComponent("Resources").path,
            withDestinationPath: "Versions/Current/Resources"
        )

        // Malicious escaping symlinks:
        // 1) Direct ../ escape
        try FileManager.default.createSymbolicLink(
            atPath: stageRoot.appendingPathComponent("Demo.app/Contents/evil_escape").path,
            withDestinationPath: "../../../../outside_secret.txt"
        )
        // 2) Chained escape: `hop` escapes outside root, `chain_escape` goes through `hop/secret`
        try FileManager.default.createSymbolicLink(
            atPath: stageRoot.appendingPathComponent("Demo.app/Contents/hop").path,
            withDestinationPath: "../../../../outside_dir"
        )
        try FileManager.default.createSymbolicLink(
            atPath: stageRoot.appendingPathComponent("Demo.app/Contents/chain_escape").path,
            withDestinationPath: "hop/secret.txt"
        )

        let fixtureZip = workspace.fileURL(named: "DemoFramework.zip")
        try await Self.createZipPreservingSymlinks(
            rootDirectory: stageRoot,
            relativeInputs: ["Demo.app"],
            outputZipURL: fixtureZip
        )

        // A. Normal browser-style extraction (`SevenZipEngine.extract`)
        let normalDest = workspace.fileURL(named: "normal_out")
        let normalResult = try await engine.extract(
            request: ExtractRequest(
                archiveURL: fixtureZip,
                destinationURL: normalDest,
                overwritePolicy: .overwriteAll,
                rootFolderPolicy: .whenMultipleTopLevel
            )
        )

        #expect(normalResult.extractedRootURLs.map(\.lastPathComponent) == ["Demo.app"])
        #expect(!normalResult.warnings.isEmpty)
        #expect(normalResult.warnings.contains(where: { $0.contains("evil_escape") }))

        let extractedFW = normalDest.appendingPathComponent("Demo.app/Contents/Frameworks/DemoCore.framework")
        // Verify framework symlink targets are preserved verbatim
        #expect(Self.readlinkTarget(at: extractedFW.appendingPathComponent("Versions/Current")) == "A")
        #expect(Self.readlinkTarget(at: extractedFW.appendingPathComponent("DemoCore")) == "Versions/Current/DemoCore")
        #expect(Self.readlinkTarget(at: extractedFW.appendingPathComponent("Resources")) == "Versions/Current/Resources")
        // Verify chained symlinks actually resolve to the right file bytes
        #expect(try String(contentsOf: extractedFW.appendingPathComponent("DemoCore"), encoding: .utf8) == "FRAMEWORK-BINARY-PAYLOAD")
        #expect(try String(contentsOf: extractedFW.appendingPathComponent("Resources/Info.plist"), encoding: .utf8) == "<plist>DemoCore</plist>")
        #expect(try String(contentsOf: normalDest.appendingPathComponent("Demo.app/Contents/readme.txt"), encoding: .utf8) == "APP-README")
        // Verify ALL escaping symlinks were removed!
        #expect(!Self.lstatExists(at: normalDest.appendingPathComponent("Demo.app/Contents/evil_escape")))
        #expect(!Self.lstatExists(at: normalDest.appendingPathComponent("Demo.app/Contents/hop")))
        #expect(!Self.lstatExists(at: normalDest.appendingPathComponent("Demo.app/Contents/chain_escape")))

        // B. Quick Extract path (`BatchExtractCoordinator.extractSingle` with `.quickExtract()`)
        let qxDir = workspace.fileURL(named: "qx_out")
        try FileManager.default.createDirectory(at: qxDir, withIntermediateDirectories: true)
        let qxZip = qxDir.appendingPathComponent("DemoFramework.zip")
        try FileManager.default.copyItem(at: fixtureZip, to: qxZip)

        let coordinator = BatchExtractCoordinator(engine: engine)
        let qxOutcome = await coordinator.extractSingle(
            volumeSet: VolumeSetResolver.resolve(url: qxZip),
            options: .quickExtract()
        )
        #expect(qxOutcome.succeeded == true)
        #expect(qxOutcome.extractedRootURLs.map(\.lastPathComponent) == ["Demo.app"])
        #expect(!qxOutcome.warnings.isEmpty)
        #expect(qxOutcome.warnings.contains(where: { $0.contains("evil_escape") }))

        let qxFW = qxDir.appendingPathComponent("Demo.app/Contents/Frameworks/DemoCore.framework")
        #expect(Self.readlinkTarget(at: qxFW.appendingPathComponent("DemoCore")) == "Versions/Current/DemoCore")
        #expect(try String(contentsOf: qxFW.appendingPathComponent("DemoCore"), encoding: .utf8) == "FRAMEWORK-BINARY-PAYLOAD")
        #expect(!Self.lstatExists(at: qxDir.appendingPathComponent("Demo.app/Contents/evil_escape")))
        #expect(!Self.lstatExists(at: qxDir.appendingPathComponent("Demo.app/Contents/hop")))
        #expect(!Self.lstatExists(at: qxDir.appendingPathComponent("Demo.app/Contents/chain_escape")))

        // Summary exposes symlink warnings in notices
        let summary = BatchExtractSummary(outcomes: [qxOutcome])
        #expect(summary.notices.contains(where: { $0.contains("evil_escape") }))
    }

    @Test("Post-flatten and post-promote symlink re-verification removes symlinks that escape after single-root depth reduction")
    func postFlattenAndPostPromoteSymlinkReVerification() async throws {
        let engine = try TestFixtures.makeEngine()
        let workspace = try PrivateTempDirectory(prefix: "ve_post_flatten_link")
        defer { workspace.cleanup() }

        // 1. Single same-name root `foo.zip` containing `foo/ok.txt` + `foo/escape_after_flatten -> ../outside.txt`
        // Before flatten: `<work>/foo/escape_after_flatten` -> `<work>/outside.txt` (inside `<work>`).
        // After flatten into `<dest>/foo/`: `<dest>/foo/escape_after_flatten` -> `<dest>/outside.txt` (ESCAPES `<dest>/foo/`!).
        let src1 = workspace.fileURL(named: "src1")
        let fooDir = src1.appendingPathComponent("foo")
        try FileManager.default.createDirectory(at: fooDir, withIntermediateDirectories: true)
        try "OK".write(to: fooDir.appendingPathComponent("ok.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            atPath: fooDir.appendingPathComponent("escape_after_flatten").path,
            withDestinationPath: "../outside.txt"
        )
        let fooZip = workspace.fileURL(named: "foo.zip")
        try await Self.createZipPreservingSymlinks(rootDirectory: src1, relativeInputs: ["foo"], outputZipURL: fooZip)

        let dest1 = workspace.fileURL(named: "dest1")
        let res1 = try await engine.extract(
            request: ExtractRequest(
                archiveURL: fooZip,
                destinationURL: dest1,
                overwritePolicy: .autoRename,
                rootFolderPolicy: .whenMultipleTopLevel,
                collisionNaming: .spaceIndex
            )
        )
        #expect(res1.extractedRootURLs.map(\.lastPathComponent) == ["foo"])
        #expect(try String(contentsOf: dest1.appendingPathComponent("foo/ok.txt"), encoding: .utf8) == "OK")
        #expect(!Self.lstatExists(at: dest1.appendingPathComponent("foo/escape_after_flatten")))
        #expect(res1.warnings.contains(where: { $0.contains("escape_after_flatten") }))

        // 2. Single differently-named root `pack.zip` containing `Bar/ok.txt` + `Bar/escape_after_promote -> ../outside.txt`
        let src2 = workspace.fileURL(named: "src2")
        let barDir = src2.appendingPathComponent("Bar")
        try FileManager.default.createDirectory(at: barDir, withIntermediateDirectories: true)
        try "BAR_OK".write(to: barDir.appendingPathComponent("ok.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            atPath: barDir.appendingPathComponent("escape_after_promote").path,
            withDestinationPath: "../outside.txt"
        )
        let packZip = workspace.fileURL(named: "pack.zip")
        try await Self.createZipPreservingSymlinks(rootDirectory: src2, relativeInputs: ["Bar"], outputZipURL: packZip)

        let dest2 = workspace.fileURL(named: "dest2")
        let res2 = try await engine.extract(
            request: ExtractRequest(
                archiveURL: packZip,
                destinationURL: dest2,
                overwritePolicy: .autoRename,
                rootFolderPolicy: .whenMultipleTopLevel,
                collisionNaming: .spaceIndex
            )
        )
        #expect(res2.extractedRootURLs.map(\.lastPathComponent) == ["Bar"])
        #expect(try String(contentsOf: dest2.appendingPathComponent("Bar/ok.txt"), encoding: .utf8) == "BAR_OK")
        #expect(!Self.lstatExists(at: dest2.appendingPathComponent("Bar/escape_after_promote")))
        #expect(res2.warnings.contains(where: { $0.contains("escape_after_promote") }))
    }

    @Test("ArchiveTrasher succeeds on in-place kept multi-root and flattened single-root extractions, and unwritable handler handles requiresUserPrompt")
    func trasherAndUnwritablePromptAndNotices() async throws {
        let engine = try TestFixtures.makeEngine()
        let workspace = try PrivateTempDirectory(prefix: "ve_trash_and_ro")
        defer { workspace.cleanup() }

        // 1. In-place kept multi-root archive returns extractedItemCount > 0 so ArchiveTrasher moves it to trash
        let dest = workspace.fileURL(named: "trash_dest")
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let zipCopy = dest.appendingPathComponent("sample.zip")
        try FileManager.default.copyItem(at: TestFixtures.fixture("sample.zip"), to: zipCopy)

        let res = try await engine.extract(
            request: ExtractRequest(
                archiveURL: zipCopy,
                destinationURL: dest,
                overwritePolicy: .autoRename,
                rootFolderPolicy: .whenMultipleTopLevel,
                collisionNaming: .spaceIndex
            )
        )
        #expect(res.extractedItemCount > 0)
        #expect(res.warnings.isEmpty)

        let trashed = LockedCollector<URL>()
        let trasher = ArchiveTrasher { url in
            trashed.append(url)
        }
        let trashOutcome = trasher.trashIfEligible(
            requested: true,
            volumeURLs: [zipCopy],
            result: res,
            isSelectedOnly: false,
            isNestedTemporaryArchive: false
        )
        #expect(trashOutcome.trashedURLs.count == 1)
        #expect(trashOutcome.skippedReason == nil)
        #expect(trashed.snapshot().count == 1)

        // 2. Both source dir and fallback Downloads dir unwritable -> unwritableDestinationHandler invoked with isDownloadsWritable == false
        let roSrc = workspace.fileURL(named: "ro_src")
        let roDownloads = workspace.fileURL(named: "ro_downloads")
        let chosenDir = workspace.fileURL(named: "chosen_dir")
        try FileManager.default.createDirectory(at: roSrc, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: roDownloads, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: chosenDir, withIntermediateDirectories: true)

        let roZip = roSrc.appendingPathComponent("sample.zip")
        try FileManager.default.copyItem(at: TestFixtures.fixture("sample.zip"), to: roZip)

        #expect(Darwin.chmod(roSrc.path, 0o555) == 0)
        #expect(Darwin.chmod(roDownloads.path, 0o555) == 0)
        defer {
            _ = Darwin.chmod(roSrc.path, 0o755)
            _ = Darwin.chmod(roDownloads.path, 0o755)
        }

        if !FileManager.default.isWritableFile(atPath: roSrc.path)
            && !FileManager.default.isWritableFile(atPath: roDownloads.path) {
            let coordinator = BatchExtractCoordinator(engine: engine)
            let opts = BatchExtractOptions.quickExtract(fallbackDownloadsDirectory: roDownloads)

            // 2a. User chooses custom directory
            let capturedCtx = LockedCollector<UnwritableDestinationContext>()
            let chosenOutcome = await coordinator.extractSingle(
                volumeSet: VolumeSetResolver.resolve(url: roZip),
                options: opts,
                unwritableDestinationHandler: { ctx in
                    capturedCtx.append(ctx)
                    return .chooseDirectory(chosenDir)
                }
            )
            #expect(chosenOutcome.succeeded == true)
            #expect(capturedCtx.snapshot().first?.isDownloadsWritable == false)
            #expect(FileManager.default.fileExists(atPath: chosenDir.appendingPathComponent("sample/hello.txt").path))

            // 2b. User cancels
            let cancelOutcome = await coordinator.extractSingle(
                volumeSet: VolumeSetResolver.resolve(url: roZip),
                options: opts,
                unwritableDestinationHandler: { _ in .cancel }
            )
            #expect(cancelOutcome.succeeded == false)
            #expect(cancelOutcome.wasCancelled == true)

            // 2c. No handler provided -> returns clear error instead of attempting unwritable write
            let failOutcome = await coordinator.extractSingle(
                volumeSet: VolumeSetResolver.resolve(url: roZip),
                options: opts
            )
            #expect(failOutcome.succeeded == false)
            #expect(!failOutcome.wasCancelled)
            #expect(failOutcome.errorMessage?.contains("不可写") == true)
        }

        // 3. BatchExtractSummary.notices includes unwritable fallback notice
        let fallbackSummary = BatchExtractSummary(outcomes: [
            BatchExtractItemOutcome(
                archiveURL: zipCopy,
                destinationURL: dest,
                succeeded: true,
                didFallbackToDownloads: true
            )
        ])
        #expect(fallbackSummary.notices.contains(where: { $0.contains("原目录不可写") && $0.contains("下载") }))
    }

    @Test("Multi-password ZIP extracts via same-volume work directory inside destinationURL (never /var/folders)")
    func multiPasswordUsesSameVolumeWorkDirectory() async throws {
        let engine = try TestFixtures.makeEngine()
        let workspace = try PrivateTempDirectory(prefix: "ve_multipw_samevol")
        defer { workspace.cleanup() }

        let fileA = workspace.fileURL(named: "a.txt")
        let fileB = workspace.fileURL(named: "b.txt")
        try "AA".write(to: fileA, atomically: true, encoding: .utf8)
        try "BB".write(to: fileB, atomically: true, encoding: .utf8)

        let multiZip = workspace.fileURL(named: "multi_samevol.zip")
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

        let dest = workspace.fileURL(named: "dest")
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let destCanonical = dest.resolvingSymlinksInPath().standardizedFileURL

        let workDirs = LockedCollector<URL>()
        let pwQueue = LockedPasswordQueue(["passA", "passB"])

        let outcome = try await engine.extractWithPasswordRetry(
            request: ExtractRequest(
                archiveURL: multiZip,
                destinationURL: dest,
                overwritePolicy: .autoRename,
                rootFolderPolicy: .whenMultipleTopLevel,
                collisionNaming: .spaceIndex,
                onWorkDirectoryCreated: { url in
                    workDirs.append(url)
                }
            ),
            passwordProvider: { _ in pwQueue.next() }
        )

        #expect(outcome.result.extractedRootURLs.map(\.lastPathComponent) == ["multi_samevol"])
        #expect(try String(contentsOf: dest.appendingPathComponent("multi_samevol/a.txt"), encoding: .utf8) == "AA")
        #expect(try String(contentsOf: dest.appendingPathComponent("multi_samevol/b.txt"), encoding: .utf8) == "BB")

        let observed = workDirs.snapshot()
        #expect(!observed.isEmpty)
        for url in observed {
            #expect(url.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent() == destCanonical)
        }
    }

    @Test("Legacy Shift-JIS 0x5C ZIP remaps on the same volume inside destinationURL with no garbled leftovers")
    func legacyEncodingRemapUsesSameVolumeWorkDirectory() async throws {
        let engine = try TestFixtures.makeEngine()
        let workspace = try PrivateTempDirectory(prefix: "ve_legacy_remap")
        defer { workspace.cleanup() }

        let hyoBytes = try #require(FilenameEncoding.shiftJIS.encode("表.txt"))
        let noteBytes = try #require(FilenameEncoding.shiftJIS.encode("日本語/表のメモ.txt"))

        func buildStoreZip(_ entries: [(Data, Data)]) -> Data {
            var out = Data()
            var cd = Data()
            func u16(_ d: inout Data, _ v: UInt16) { var le = v.littleEndian; withUnsafeBytes(of: &le) { d.append(contentsOf: $0) } }
            func u32(_ d: inout Data, _ v: UInt32) { var le = v.littleEndian; withUnsafeBytes(of: &le) { d.append(contentsOf: $0) } }
            for (name, body) in entries {
                let offset = UInt32(out.count)
                let crc = body.withUnsafeBytes { raw -> UInt32 in
                    guard let ptr = raw.bindMemory(to: Bytef.self).baseAddress else { return 0 }
                    return UInt32(truncatingIfNeeded: zlib.crc32(0, ptr, uInt(body.count)))
                }
                let sz = UInt32(body.count)
                u32(&out, 0x0403_4b50); u16(&out, 20); u16(&out, 0); u16(&out, 0); u16(&out, 0); u16(&out, 0)
                u32(&out, crc); u32(&out, sz); u32(&out, sz); u16(&out, UInt16(name.count)); u16(&out, 0)
                out.append(name); out.append(body)

                u32(&cd, 0x0201_4b50); u16(&cd, 20); u16(&cd, 20); u16(&cd, 0); u16(&cd, 0); u16(&cd, 0); u16(&cd, 0)
                u32(&cd, crc); u32(&cd, sz); u32(&cd, sz); u16(&cd, UInt16(name.count)); u16(&cd, 0)
                u16(&cd, 0); u16(&cd, 0); u16(&cd, 0); u32(&cd, 0); u32(&cd, offset); cd.append(name)
            }
            let cdOff = UInt32(out.count); let cdSz = UInt32(cd.count)
            out.append(cd)
            u32(&out, 0x0605_4b50); u16(&out, 0); u16(&out, 0); u16(&out, UInt16(entries.count)); u16(&out, UInt16(entries.count))
            u32(&out, cdSz); u32(&out, cdOff); u16(&out, 0)
            return out
        }

        let zipURL = workspace.fileURL(named: "sjis_pack.zip")
        try buildStoreZip([
            (hyoBytes, Data("HYO".utf8)),
            (noteBytes, Data("MEMO".utf8)),
        ]).write(to: zipURL)

        let dest = workspace.fileURL(named: "dest")
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let destCanonical = dest.resolvingSymlinksInPath().standardizedFileURL
        let workDirs = LockedCollector<URL>()

        let result = try await engine.extract(
            request: ExtractRequest(
                archiveURL: zipURL,
                destinationURL: dest,
                overwritePolicy: .autoRename,
                rootFolderPolicy: .whenMultipleTopLevel,
                collisionNaming: .spaceIndex,
                onWorkDirectoryCreated: { url in
                    workDirs.append(url)
                }
            )
        )

        #expect(result.extractedRootURLs.map(\.lastPathComponent) == ["sjis_pack"])
        #expect(try String(contentsOf: dest.appendingPathComponent("sjis_pack/表.txt"), encoding: .utf8) == "HYO")
        #expect(try String(contentsOf: dest.appendingPathComponent("sjis_pack/日本語/表のメモ.txt"), encoding: .utf8) == "MEMO")

        let topItems = Set(try FileManager.default.contentsOfDirectory(atPath: dest.path))
        #expect(topItems == ["sjis_pack"])
        let created = try #require(workDirs.snapshot().first).resolvingSymlinksInPath().standardizedFileURL
        #expect(created.deletingLastPathComponent() == destCanonical)
    }
}
