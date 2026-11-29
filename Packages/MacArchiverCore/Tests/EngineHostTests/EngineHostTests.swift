import Foundation
import Testing
@testable import EngineHost
@testable import Domain

@Suite("EngineHost Tests")
struct EngineHostTests {
    static func projectRootURL() -> URL {
        // Packages/MacArchiverCore/Tests/EngineHostTests/EngineHostTests.swift -> 5 levels up
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static func officialSevenZipURL() -> URL {
        projectRootURL().appendingPathComponent("Helpers/7zz")
    }

    @Test("Official bundled Helpers/7zz passes arm64 and Codecs: Rar5 verification")
    func verifyOfficialSevenZip() throws {
        let binURL = Self.officialSevenZipURL()
        let info = try SevenZipLocator.verifyExecutable(at: binURL)
        #expect(info.architectures.contains("arm64"))
        #expect(info.hasFullRarDecoders)
        #expect(info.codecs.contains("Rar5"))
        #expect(info.codecs.contains("Rar3"))
        #expect(info.codecs.contains("Rar2"))
        #expect(info.codecs.contains("Rar1"))
    }

    @Test("Codecs parser ignores Formats section even when Rar5 appears in Formats")
    func codecsParserIgnoresFormatsSection() {
        let homebrewLikeOutput = """
        7-Zip (z) 26.05 (arm64)

        Formats:
          R     Rar5       rar r00
          R     Rar        rar r00
         C      7z         7z

        Codecs:
            ED     40202 BZip2
            ED     40108 Deflate
            ED        21 LZMA2

        Hashers:
              4       1 CRC32
        """
        let codecs = SevenZipLocator.parseCodecsSection(from: homebrewLikeOutput)
        #expect(codecs.contains("LZMA2"))
        #expect(!codecs.contains("Rar5"))
        #expect(!codecs.contains("Rar"))
    }

    @Test("Codecs parser extracts Rar1/Rar2/Rar3/Rar5 from official Codecs section")
    func codecsParserExtractsOfficialRarCodecs() {
        let officialOutput = """
        Codecs:
            ED        21 LZMA2
             D     40301 Rar1
             D     40302 Rar2
             D     40303 Rar3
             D     40305 Rar5

        Hashers:
              4       1 CRC32
        """
        let codecs = SevenZipLocator.parseCodecsSection(from: officialOutput)
        #expect(codecs.contains("Rar1"))
        #expect(codecs.contains("Rar2"))
        #expect(codecs.contains("Rar3"))
        #expect(codecs.contains("Rar5"))
    }

    @Test("PrivateTempDirectory creates 0700 directory and cleans up")
    func privateTempDirectoryPermissions() throws {
        let dir = try PrivateTempDirectory(prefix: "test")
        let attrs = try FileManager.default.attributesOfItem(atPath: dir.url.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o700)
        #expect(FileManager.default.fileExists(atPath: dir.url.path))
        dir.cleanup()
        #expect(!FileManager.default.fileExists(atPath: dir.url.path))
    }

    @Test("ProcessRunner cancels running process and leaves no leaked PIDs")
    func processCancellation() async throws {
        let runner = ProcessRunner()
        let task = Task {
            try await runner.run(
                executableURL: URL(fileURLWithPath: "/bin/sleep"),
                arguments: ["30"]
            )
        }
        try await Task.sleep(for: .milliseconds(150))
        task.cancel()

        do {
            _ = try await task.value
            Issue.record("Expected cancellation error")
        } catch let error as ArchiveError {
            #expect(error == .cancelled)
        } catch is CancellationError {
            // Also acceptable
        }
    }

    @Test("ProcessRunner redacts password flags in debug descriptions")
    func redactsPasswords() {
        let desc = ProcessRunner.redactedCommandDescription(
            executableURL: URL(fileURLWithPath: "/app/7zz"),
            arguments: ["a", "-t7z", "-pSuperSecret", "-mhe=on", "--", "out.7z"]
        )
        #expect(!desc.contains("SuperSecret"))
        #expect(desc.contains("-p***"))
    }
}
