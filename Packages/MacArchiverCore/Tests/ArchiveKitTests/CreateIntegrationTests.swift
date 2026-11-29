import Foundation
import Testing
@testable import ArchiveKit
@testable import EngineHost
@testable import Domain

@Suite("ArchiveKit Create Integration Tests")
struct CreateIntegrationTests {
    @Test("Creates plain zip and 7z archives and verifies listing & extracted contents")
    func createPlainZipAnd7z() async throws {
        let engine = try TestFixtures.makeEngine()
        let workspace = try PrivateTempDirectory(prefix: "create-plain")
        defer { workspace.cleanup() }

        let folder = workspace.fileURL(named: "project")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fileA = workspace.fileURL(named: "readme.txt")
        let fileB = folder.appendingPathComponent("code.swift")
        try "Hello root!".write(to: fileA, atomically: true, encoding: .utf8)
        try "let x = 42\n".write(to: fileB, atomically: true, encoding: .utf8)

        for (format, level) in [(CreateArchiveFormat.zip, CompressionLevel.fast), (.sevenZ, .normal)] {
            let outURL = workspace.fileURL(named: "out.\(format.fileExtension)")
            let created = try await engine.create(
                request: CreateArchiveRequest(
                    sourceURLs: [fileA, folder],
                    destinationURL: outURL,
                    options: CreateArchiveOptions(format: format, level: level)
                )
            )
            #expect(created == outURL)

            let listing = try await engine.list(url: created)
            #expect(listing.entriesByPath["readme.txt"] != nil)
            #expect(listing.entriesByPath["project/code.swift"] != nil)

            let extractDir = try PrivateTempDirectory(prefix: "verify-create")
            defer { extractDir.cleanup() }
            _ = try await engine.extract(
                request: ExtractRequest(archiveURL: created, destinationURL: extractDir.url, overwritePolicy: .overwriteAll)
            )
            #expect(try String(contentsOf: extractDir.fileURL(named: "project/code.swift"), encoding: .utf8) == "let x = 42\n")
        }
    }

    @Test("Creates encrypted 7z (-mhe=on) and AES-256 zip; unauthenticated access fails as expected")
    func createEncryptedArchives() async throws {
        let engine = try TestFixtures.makeEngine()
        let workspace = try PrivateTempDirectory(prefix: "create-enc")
        defer { workspace.cleanup() }

        let secretFile = workspace.fileURL(named: "topsecret.txt")
        try "classified data".write(to: secretFile, atomically: true, encoding: .utf8)
        let pw = "MyStrongPass!99"

        // 1. 7z with header encryption (-mhe=on)
        let out7z = workspace.fileURL(named: "vault.7z")
        _ = try await engine.create(
            request: CreateArchiveRequest(
                sourceURLs: [secretFile],
                destinationURL: out7z,
                options: CreateArchiveOptions(format: .sevenZ, level: .normal, password: pw, encryptHeaders: true)
            )
        )
        let noPwListing = try await engine.list(url: out7z, password: nil)
        #expect(noPwListing.requiresPasswordToList == true)

        let authedListing = try await engine.list(url: out7z, password: pw)
        #expect(!authedListing.requiresPasswordToList)
        #expect(authedListing.entriesByPath["topsecret.txt"]?.encrypted == true)

        // 2. ZIP with AES-256
        let outZip = workspace.fileURL(named: "vault.zip")
        _ = try await engine.create(
            request: CreateArchiveRequest(
                sourceURLs: [secretFile],
                destinationURL: outZip,
                options: CreateArchiveOptions(format: .zip, level: .normal, password: pw)
            )
        )
        let zipListing = try await engine.list(url: outZip)
        let zipEntry = try #require(zipListing.entriesByPath["topsecret.txt"])
        #expect(zipEntry.encrypted == true)
        #expect(zipEntry.method?.localizedCaseInsensitiveContains("AES") == true)

        let verifyOut = try PrivateTempDirectory(prefix: "verify-zip-enc")
        defer { verifyOut.cleanup() }
        do {
            _ = try await engine.extract(
                request: ExtractRequest(archiveURL: outZip, destinationURL: verifyOut.url, overwritePolicy: .overwriteAll, password: nil)
            )
            Issue.record("Expected passwordRequired when extracting AES zip without password")
        } catch let error as ArchiveError {
            if case .passwordRequired = error {
                // Expected
            } else {
                Issue.record("Expected passwordRequired, got \(error)")
            }
        }

        _ = try await engine.extract(
            request: ExtractRequest(archiveURL: outZip, destinationURL: verifyOut.url, overwritePolicy: .overwriteAll, password: pw)
        )
        #expect(try String(contentsOf: verifyOut.fileURL(named: "topsecret.txt"), encoding: .utf8) == "classified data")
    }

    @Test("Overwriting an existing archive atomically replaces it so NO stale old entries remain (M6)")
    func overwriteExistingArchiveLeavesNoStaleEntries() async throws {
        let engine = try TestFixtures.makeEngine()
        let workspace = try PrivateTempDirectory(prefix: "create-overwrite")
        defer { workspace.cleanup() }

        let oldFile = workspace.fileURL(named: "old_file.txt")
        let newFile = workspace.fileURL(named: "new_file.txt")
        try "OLD".write(to: oldFile, atomically: true, encoding: .utf8)
        try "NEW".write(to: newFile, atomically: true, encoding: .utf8)

        let targetZip = workspace.fileURL(named: "target.zip")

        // First create with old_file.txt
        _ = try await engine.create(
            request: CreateArchiveRequest(
                sourceURLs: [oldFile],
                destinationURL: targetZip,
                options: CreateArchiveOptions(format: .zip)
            )
        )
        let firstListing = try await engine.list(url: targetZip)
        #expect(firstListing.entriesByPath["old_file.txt"] != nil)

        // Now overwrite target.zip with ONLY new_file.txt
        _ = try await engine.create(
            request: CreateArchiveRequest(
                sourceURLs: [newFile],
                destinationURL: targetZip,
                options: CreateArchiveOptions(format: .zip)
            )
        )
        let secondListing = try await engine.list(url: targetZip)
        #expect(secondListing.entriesByPath["new_file.txt"] != nil)
        #expect(secondListing.entriesByPath["old_file.txt"] == nil, "Stale entry from overwritten archive must NOT remain!")
    }

    @Test("Cross-directory duplicate entry names are rejected before invoking 7zz")
    func crossDirectoryDuplicatePreCheck() async throws {
        let engine = try TestFixtures.makeEngine()
        let workspace = try PrivateTempDirectory(prefix: "create-dup")
        defer { workspace.cleanup() }

        let dirA = workspace.fileURL(named: "dirA")
        let dirB = workspace.fileURL(named: "dirB")
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

        let fileA = dirA.appendingPathComponent("readme.md")
        let fileB = dirB.appendingPathComponent("readme.md")
        try "A".write(to: fileA, atomically: true, encoding: .utf8)
        try "B".write(to: fileB, atomically: true, encoding: .utf8)

        let targetZip = workspace.fileURL(named: "dup.zip")

        do {
            _ = try await engine.create(
                request: CreateArchiveRequest(
                    sourceURLs: [fileA, fileB],
                    destinationURL: targetZip,
                    options: CreateArchiveOptions(format: .zip)
                )
            )
            Issue.record("Expected duplicateEntryName error")
        } catch let error as ArchiveError {
            if case .duplicateEntryName(let name, _) = error {
                #expect(name == "readme.md")
            } else {
                Issue.record("Unexpected error: \(error)")
            }
        }
        #expect(!FileManager.default.fileExists(atPath: targetZip.path))
    }
}
