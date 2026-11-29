import Foundation
import CryptoKit
import Testing
@testable import ArchiveKit
@testable import EngineHost
@testable import Domain

@Suite("ArchiveKit Extract Integration Tests")
struct ExtractIntegrationTests {
    private func sha256Hex(of fileURL: URL) throws -> String {
        let data = try Data(contentsOf: fileURL)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    @Test("Extracts real compressed (non-Store) RAR5 fixture and verifies exact byte SHA256")
    func extractRealCompressedRar5() async throws {
        let engine = try TestFixtures.makeEngine()
        let dest = try PrivateTempDirectory(prefix: "rar5-out")
        defer { dest.cleanup() }

        let result = try await engine.extract(
            request: ExtractRequest(
                archiveURL: TestFixtures.fixture("sample_rar5_compressed.rar"),
                destinationURL: dest.url,
                overwritePolicy: .overwriteAll
            )
        )

        #expect(result.extractedItemCount >= 1)
        let extractedFile = dest.url.appendingPathComponent("test.bin")
        #expect(FileManager.default.fileExists(atPath: extractedFile.path))
        let attrs = try FileManager.default.attributesOfItem(atPath: extractedFile.path)
        #expect((attrs[.size] as? NSNumber)?.intValue == 1200)
        // Expected SHA256 of libarchive's test_read_format_rar5_compressed.rar -> test.bin
        let hash = try sha256Hex(of: extractedFile)
        #expect(hash == "588870a2dade35c2650fbb7898c9a9c7f21fce7c281198604e8d0c9737f2c375")
    }

    @Test("Extracts full zip, 7z, and compressed tars (.tar.gz/.tar.bz2/.tar.xz/renamed .tgz) with exact contents")
    func extractAllFormats() async throws {
        let engine = try TestFixtures.makeEngine()
        let expectedHello = "Hello MacArchiver root file.\n"
        let expectedNotes = "Deep file content with UTF-8 中文内容.\n"

        for fixtureName in [
            "sample.zip",
            "sample.7z",
            "sample.tar.gz",
            "sample.tar.bz2",
            "sample.tar.xz",
            "renamed_archive.tgz",
        ] {
            let dest = try PrivateTempDirectory(prefix: "extract-all")
            defer { dest.cleanup() }

            _ = try await engine.extract(
                request: ExtractRequest(
                    archiveURL: TestFixtures.fixture(fixtureName),
                    destinationURL: dest.url,
                    overwritePolicy: .overwriteAll
                )
            )

            let helloPath = dest.url.appendingPathComponent("hello.txt")
            let notesPath = dest.url.appendingPathComponent("docs/sub/notes.txt")
            #expect(try String(contentsOf: helloPath, encoding: .utf8) == expectedHello, "hello.txt mismatch in \(fixtureName)")
            #expect(try String(contentsOf: notesPath, encoding: .utf8) == expectedNotes, "notes.txt mismatch in \(fixtureName)")
            // Ensure compressed tar did NOT leave a raw `.tar` file
            #expect(!FileManager.default.fileExists(atPath: dest.url.appendingPathComponent("sample.tar").path))
        }
    }

    @Test("Extracts selected entries preserving archive-internal relative paths for zip, 7z, and .tar.gz")
    func extractSelectedPreservingRelativeHierarchy() async throws {
        let engine = try TestFixtures.makeEngine()

        for fixtureName in ["sample.zip", "sample.7z", "sample.tar.gz"] {
            let dest = try PrivateTempDirectory(prefix: "extract-sel")
            defer { dest.cleanup() }

            _ = try await engine.extract(
                request: ExtractRequest(
                    archiveURL: TestFixtures.fixture(fixtureName),
                    selectedEntryPaths: ["docs/sub/notes.txt"],
                    destinationURL: dest.url,
                    overwritePolicy: .overwriteAll
                )
            )

            // Per PLAN.md §4.2: selected extraction preserves archive relative hierarchy (`dest/docs/sub/notes.txt`)
            let expectedFile = dest.url.appendingPathComponent("docs/sub/notes.txt")
            #expect(FileManager.default.fileExists(atPath: expectedFile.path), "Missing selected file for \(fixtureName)")
            #expect(try String(contentsOf: expectedFile, encoding: .utf8) == "Deep file content with UTF-8 中文内容.\n")

            // Unselected files MUST NOT be extracted, and stripped flat path MUST NOT exist
            #expect(!FileManager.default.fileExists(atPath: dest.url.appendingPathComponent("hello.txt").path))
            #expect(!FileManager.default.fileExists(atPath: dest.url.appendingPathComponent("notes.txt").path))
        }
    }

    @Test("Rejects all malicious path-escape fixtures before touching destination")
    func rejectsMaliciousFixtures() async throws {
        let engine = try TestFixtures.makeEngine()

        for fixtureName in [
            "malicious_zip_slip.zip",
            "malicious_abs_path.tar",
            "malicious_symlink_escape.tar",
            "malicious_two_stage_symlink.tar",
            "malicious_hardlink_escape.tar",
        ] {
            let dest = try PrivateTempDirectory(prefix: "malicious-dest")
            defer { dest.cleanup() }

            do {
                _ = try await engine.extract(
                    request: ExtractRequest(
                        archiveURL: TestFixtures.fixture(fixtureName),
                        destinationURL: dest.url,
                        overwritePolicy: .overwriteAll
                    )
                )
                Issue.record("Expected unsafePath rejection for \(fixtureName)")
            } catch let error as ArchiveError {
                if case .unsafePath = error {
                    // Expected!
                } else {
                    Issue.record("Expected unsafePath for \(fixtureName), got \(error)")
                }
            }

            // Destination directory must remain completely empty
            let contents = try FileManager.default.contentsOfDirectory(atPath: dest.url.path)
            #expect(contents.isEmpty, "Destination was modified for malicious fixture \(fixtureName)")
        }
    }

    @Test("Overwrite policies (skip, overwriteAll, autoRename, ask) behave consistently in staging mover")
    func overwritePolicies() async throws {
        let engine = try TestFixtures.makeEngine()
        let dest = try PrivateTempDirectory(prefix: "overwrite-dest")
        defer { dest.cleanup() }

        let existingHello = dest.url.appendingPathComponent("hello.txt")
        try "ORIGINAL CONTENT".write(to: existingHello, atomically: true, encoding: .utf8)

        // 1. Skip preserves original
        _ = try await engine.extract(
            request: ExtractRequest(
                archiveURL: TestFixtures.fixture("sample.zip"),
                selectedEntryPaths: ["hello.txt"],
                destinationURL: dest.url,
                overwritePolicy: .skip
            )
        )
        #expect(try String(contentsOf: existingHello, encoding: .utf8) == "ORIGINAL CONTENT")

        // 2. AutoRename creates "hello (1).txt" and keeps original
        _ = try await engine.extract(
            request: ExtractRequest(
                archiveURL: TestFixtures.fixture("sample.zip"),
                selectedEntryPaths: ["hello.txt"],
                destinationURL: dest.url,
                overwritePolicy: .autoRename
            )
        )
        #expect(try String(contentsOf: existingHello, encoding: .utf8) == "ORIGINAL CONTENT")
        let renamed = dest.url.appendingPathComponent("hello (1).txt")
        #expect(try String(contentsOf: renamed, encoding: .utf8) == "Hello MacArchiver root file.\n")

        // 3. Ask invokes handler and honors overwrite
        _ = try await engine.extract(
            request: ExtractRequest(
                archiveURL: TestFixtures.fixture("sample.zip"),
                selectedEntryPaths: ["hello.txt"],
                destinationURL: dest.url,
                overwritePolicy: .ask
            ),
            conflictHandler: { conflict in
                #expect(conflict.relativePath == "hello.txt")
                return ConflictResolution(action: .overwrite, applyToAll: false)
            }
        )
        #expect(try String(contentsOf: existingHello, encoding: .utf8) == "Hello MacArchiver root file.\n")
    }

    @Test("Pre-cancelled extraction task aborts without launching 7zz or touching destination")
    func preCancelledExtraction() async throws {
        let engine = try TestFixtures.makeEngine()
        let dest = try PrivateTempDirectory(prefix: "cancel-dest")
        defer { dest.cleanup() }

        let task = Task {
            try await Task.sleep(for: .milliseconds(50))
            return try await engine.extract(
                request: ExtractRequest(
                    archiveURL: TestFixtures.fixture("sample.zip"),
                    destinationURL: dest.url,
                    overwritePolicy: .overwriteAll
                )
            )
        }
        task.cancel()

        do {
            _ = try await task.value
            Issue.record("Expected cancellation")
        } catch is CancellationError {
            // Expected
        } catch ArchiveError.cancelled {
            // Expected
        }

        let contents = try FileManager.default.contentsOfDirectory(atPath: dest.url.path)
        #expect(contents.isEmpty)
    }
}
