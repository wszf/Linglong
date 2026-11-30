import Foundation
import Testing
@testable import ArchiveKit
@testable import EngineHost
@testable import Domain

@Suite("D4 Smart Extraction & Destination Resolution Tests")
struct SmartExtractTests {
    @Test("ArchiveStemExtractor strips split volume suffixes and multi-segment tar extensions accurately")
    func archiveStemStripping() {
        #expect(ArchiveStemExtractor.stem(for: URL(fileURLWithPath: "/tmp/foo.tar.gz")) == "foo")
        #expect(ArchiveStemExtractor.stem(for: URL(fileURLWithPath: "/tmp/foo.tar.bz2")) == "foo")
        #expect(ArchiveStemExtractor.stem(for: URL(fileURLWithPath: "/tmp/foo.tar.zst")) == "foo")
        #expect(ArchiveStemExtractor.stem(for: URL(fileURLWithPath: "/tmp/foo.tar.Z")) == "foo")
        #expect(ArchiveStemExtractor.stem(for: URL(fileURLWithPath: "/tmp/foo.tgz")) == "foo")
        #expect(ArchiveStemExtractor.stem(for: URL(fileURLWithPath: "/tmp/foo.part01.rar")) == "foo")
        #expect(ArchiveStemExtractor.stem(for: URL(fileURLWithPath: "/tmp/foo.7z.001")) == "foo")
        #expect(ArchiveStemExtractor.stem(for: URL(fileURLWithPath: "/tmp/foo.zip.001")) == "foo")
        #expect(ArchiveStemExtractor.stem(for: URL(fileURLWithPath: "/tmp/foo.z01")) == "foo")
        #expect(ArchiveStemExtractor.stem(for: URL(fileURLWithPath: "/tmp/app.log.gz")) == "app.log")
    }

    @Test("ExtractDestinationResolver uses originDirectoryURL for nested archives and falls back on read-only source")
    func destinationResolutionAndFallback() {
        let tempNestedArchive = URL(fileURLWithPath: "/var/folders/private/tmp_nested/inner.zip")
        let outerUserDir = URL(fileURLWithPath: "/Users/test/Projects")
        let lastDir = URL(fileURLWithPath: "/Users/test/LastUsed")
        let downloadsDir = URL(fileURLWithPath: "/Users/test/Downloads")

        // Nested archive MUST resolve to outer originDirectoryURL, NEVER tempNestedArchive's directory
        let nestedRes = ExtractDestinationResolver.resolve(
            preference: .archiveDirectory,
            archiveURL: tempNestedArchive,
            originDirectoryURL: outerUserDir,
            lastUsedDirectoryURL: lastDir,
            downloadsDirectoryURL: downloadsDir,
            isWritableDirectory: { $0 == outerUserDir || $0 == downloadsDir }
        )
        #expect(nestedRes.url == outerUserDir)
        #expect(!nestedRes.requiresUserPrompt)
        #expect(!nestedRes.didFallbackFromUnwritableSource)

        // Read-only source directory falls back to lastUsed or downloads
        let readOnlyDir = URL(fileURLWithPath: "/Volumes/ReadOnlyDMG")
        let fallbackRes = ExtractDestinationResolver.resolve(
            preference: .archiveDirectory,
            archiveURL: readOnlyDir.appendingPathComponent("pkg.zip"),
            originDirectoryURL: nil,
            lastUsedDirectoryURL: lastDir,
            downloadsDirectoryURL: downloadsDir,
            isWritableDirectory: { $0 == lastDir || $0 == downloadsDir }
        )
        #expect(fallbackRes.url == lastDir)
        #expect(fallbackRes.didFallbackFromUnwritableSource == true)
        #expect(!fallbackRes.requiresUserPrompt)

        // Ask every time prompts user
        let askRes = ExtractDestinationResolver.resolve(
            preference: .askEveryTime,
            archiveURL: outerUserDir.appendingPathComponent("a.zip"),
            downloadsDirectoryURL: downloadsDir,
            isWritableDirectory: { _ in true }
        )
        #expect(askRes.requiresUserPrompt == true)
    }

    @Test("SmartExtractPlanner handles single root, single file, __MACOSX, multi-top-level, case-insensitive dedupe, and selected extraction")
    func plannerMatrix() {
        // Single folder -> no wrapper under whenMultipleTopLevel
        #expect(!SmartExtractPlanner.shouldCreateRootFolder(
            topLevelItems: [StagedTopLevelItem(name: "MyFolder", isDirectory: true)],
            policy: .whenMultipleTopLevel,
            archiveStem: "Archive",
            isSelectedExtraction: false
        ))

        // Single folder + __MACOSX + .DS_Store -> effective count == 1 -> no wrapper!
        #expect(!SmartExtractPlanner.shouldCreateRootFolder(
            topLevelItems: [
                StagedTopLevelItem(name: "MyFolder", isDirectory: true),
                StagedTopLevelItem(name: "__MACOSX", isDirectory: true),
                StagedTopLevelItem(name: ".DS_Store", isDirectory: false),
            ],
            policy: .whenMultipleTopLevel,
            archiveStem: "Archive",
            isSelectedExtraction: false
        ))

        // Single file -> no wrapper under whenMultipleTopLevel
        #expect(!SmartExtractPlanner.shouldCreateRootFolder(
            topLevelItems: [StagedTopLevelItem(name: "app.log", isDirectory: false)],
            policy: .whenMultipleTopLevel,
            archiveStem: "app.log",
            isSelectedExtraction: false
        ))

        // Multiple top-level items -> wrap under whenMultipleTopLevel
        #expect(SmartExtractPlanner.shouldCreateRootFolder(
            topLevelItems: [
                StagedTopLevelItem(name: "a.txt", isDirectory: false),
                StagedTopLevelItem(name: "b.txt", isDirectory: false),
            ],
            policy: .whenMultipleTopLevel,
            archiveStem: "Bundle",
            isSelectedExtraction: false
        ))

        // Always mode avoids case-insensitive Archive/archive double nesting on APFS
        #expect(!SmartExtractPlanner.shouldCreateRootFolder(
            topLevelItems: [StagedTopLevelItem(name: "myarchive", isDirectory: true)],
            policy: .always,
            archiveStem: "MyArchive",
            isSelectedExtraction: false
        ))

        // Selected extraction: never wraps under whenMultipleTopLevel even with multiple top-level items
        #expect(!SmartExtractPlanner.shouldCreateRootFolder(
            topLevelItems: [
                StagedTopLevelItem(name: "a.txt", isDirectory: false),
                StagedTopLevelItem(name: "b.txt", isDirectory: false),
            ],
            policy: .whenMultipleTopLevel,
            archiveStem: "Bundle",
            isSelectedExtraction: true
        ))

        // Selected extraction: wraps under .always
        #expect(SmartExtractPlanner.shouldCreateRootFolder(
            topLevelItems: [StagedTopLevelItem(name: "docs", isDirectory: true)],
            policy: .always,
            archiveStem: "Bundle",
            isSelectedExtraction: true
        ))
    }

    @Test("End-to-end smart extract: multi-top-level creates stem dir, __MACOSX ignored, collision auto-renames, selected follows D4 rules")
    func endToEndSmartExtract() async throws {
        let engine = try TestFixtures.makeEngine()
        let workDir = try PrivateTempDirectory(prefix: "d4_e2e")
        defer { workDir.cleanup() }

        // 1. Multi-top-level sample.zip under .whenMultipleTopLevel -> creates dest/sample/
        let dest1 = workDir.fileURL(named: "dest1")
        let res1 = try await engine.extract(
            request: ExtractRequest(
                archiveURL: TestFixtures.fixture("sample.zip"),
                destinationURL: dest1,
                overwritePolicy: .autoRename,
                rootFolderPolicy: .whenMultipleTopLevel
            )
        )
        #expect(FileManager.default.fileExists(atPath: dest1.appendingPathComponent("sample/hello.txt").path))
        #expect(res1.extractedRootURLs.map(\.lastPathComponent) == ["sample"])

        // 2. Second extraction into same dest1 with .autoRename -> creates dest1/sample (1)/
        let res2 = try await engine.extract(
            request: ExtractRequest(
                archiveURL: TestFixtures.fixture("sample.zip"),
                destinationURL: dest1,
                overwritePolicy: .autoRename,
                rootFolderPolicy: .whenMultipleTopLevel
            )
        )
        #expect(FileManager.default.fileExists(atPath: dest1.appendingPathComponent("sample (1)/hello.txt").path))
        #expect(res2.extractedRootURLs.map(\.lastPathComponent) == ["sample (1)"])

        // 3. Single-stream .txt.gz under .whenMultipleTopLevel -> NO wrapper folder! (embedded FNAME is single.txt)
        let destGz = workDir.fileURL(named: "dest_gz")
        let resGz = try await engine.extract(
            request: ExtractRequest(
                archiveURL: TestFixtures.fixture("sample.txt.gz"),
                destinationURL: destGz,
                overwritePolicy: .overwriteAll,
                rootFolderPolicy: .whenMultipleTopLevel
            )
        )
        #expect(FileManager.default.fileExists(atPath: destGz.appendingPathComponent("single.txt").path))
        #expect(!FileManager.default.fileExists(atPath: destGz.appendingPathComponent("sample.txt").path))
        #expect(resGz.extractedRootURLs.map(\.lastPathComponent) == ["single.txt"])

        // 4. Archive with MyFolder/ + __MACOSX/ under .whenMultipleTopLevel -> NO wrapper folder!
        let srcTree = workDir.fileURL(named: "mac_src")
        try FileManager.default.createDirectory(at: srcTree.appendingPathComponent("MyFolder"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: srcTree.appendingPathComponent("__MACOSX"), withIntermediateDirectories: true)
        try "hello".write(to: srcTree.appendingPathComponent("MyFolder/a.txt"), atomically: true, encoding: .utf8)
        try "meta".write(to: srcTree.appendingPathComponent("__MACOSX/._a.txt"), atomically: true, encoding: .utf8)
        let macZip = workDir.fileURL(named: "FinderPack.zip")
        _ = try await engine.create(
            request: CreateArchiveRequest(
                sourceURLs: [srcTree.appendingPathComponent("MyFolder"), srcTree.appendingPathComponent("__MACOSX")],
                destinationURL: macZip,
                options: CreateArchiveOptions(format: .zip)
            )
        )
        let destMac = workDir.fileURL(named: "dest_mac")
        let resMac = try await engine.extract(
            request: ExtractRequest(
                archiveURL: macZip,
                destinationURL: destMac,
                overwritePolicy: .overwriteAll,
                rootFolderPolicy: .whenMultipleTopLevel
            )
        )
        #expect(FileManager.default.fileExists(atPath: destMac.appendingPathComponent("MyFolder/a.txt").path))
        #expect(!FileManager.default.fileExists(atPath: destMac.appendingPathComponent("FinderPack").path))
        #expect(resMac.extractedRootURLs.map(\.lastPathComponent) == ["MyFolder"])

        // 5. Selected extraction under .whenMultipleTopLevel -> NO wrapper; under .always -> wrapped in stem/
        let destSelSmart = workDir.fileURL(named: "dest_sel_smart")
        _ = try await engine.extract(
            request: ExtractRequest(
                archiveURL: TestFixtures.fixture("sample.zip"),
                selectedEntryPaths: ["hello.txt", "docs/sub/notes.txt"],
                destinationURL: destSelSmart,
                overwritePolicy: .overwriteAll,
                rootFolderPolicy: .whenMultipleTopLevel
            )
        )
        #expect(FileManager.default.fileExists(atPath: destSelSmart.appendingPathComponent("hello.txt").path))
        #expect(FileManager.default.fileExists(atPath: destSelSmart.appendingPathComponent("docs/sub/notes.txt").path))
        #expect(!FileManager.default.fileExists(atPath: destSelSmart.appendingPathComponent("sample").path))

        let destSelAlways = workDir.fileURL(named: "dest_sel_always")
        _ = try await engine.extract(
            request: ExtractRequest(
                archiveURL: TestFixtures.fixture("sample.zip"),
                selectedEntryPaths: ["docs/sub/notes.txt"],
                destinationURL: destSelAlways,
                overwritePolicy: .overwriteAll,
                rootFolderPolicy: .always
            )
        )
        #expect(FileManager.default.fileExists(atPath: destSelAlways.appendingPathComponent("sample/docs/sub/notes.txt").path))
    }
}
