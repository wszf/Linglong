import Foundation
import Testing
@testable import ArchiveKit
@testable import EngineHost
@testable import Domain

/// Thread-safe scripted password supplier for tests.
private final class ScriptedPasswordSupplier: @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [String?]
    private(set) var contexts: [PasswordPromptContext] = []

    init(_ responses: [String?]) {
        self.responses = responses
    }

    func next(context: PasswordPromptContext) -> String? {
        lock.lock()
        defer { lock.unlock() }
        contexts.append(context)
        if responses.isEmpty { return nil }
        return responses.removeFirst()
    }
}

@Suite("ArchiveKit Password Integration Tests")
struct PasswordIntegrationTests {
    @Test("Encrypted header 7z: wrong password retries cleanly, right password lists and extracts")
    func encryptedHeader7zWrongThenRight() async throws {
        let engine = try TestFixtures.makeEngine()
        let supplier = ScriptedPasswordSupplier(["wrongPass1", TestFixtures.samplePassword])

        let (listing, usedPassword) = try await engine.listWithPasswordRetry(
            url: TestFixtures.fixture("encrypted_headers.7z"),
            initialPassword: nil,
            passwordProvider: { ctx in supplier.next(context: ctx) }
        )

        #expect(!listing.requiresPasswordToList)
        #expect(usedPassword == TestFixtures.samplePassword)
        #expect(listing.entriesByPath["hello.txt"] != nil)
        #expect(supplier.contexts.count == 2)
        #expect(supplier.contexts[0].isRetry == false)
        #expect(supplier.contexts[1].isRetry == true)

        // Extract using the cached password without prompting again
        let dest = try PrivateTempDirectory(prefix: "pw-7z-out")
        defer { dest.cleanup() }
        let noPromptSupplier = ScriptedPasswordSupplier([])
        let outcome = try await engine.extractWithPasswordRetry(
            request: ExtractRequest(
                archiveURL: TestFixtures.fixture("encrypted_headers.7z"),
                listing: listing,
                destinationURL: dest.url,
                overwritePolicy: .overwriteAll,
                password: usedPassword
            ),
            passwordProvider: { ctx in noPromptSupplier.next(context: ctx) }
        )
        #expect(noPromptSupplier.contexts.isEmpty)
        #expect(outcome.lastSuccessfulPassword == TestFixtures.samplePassword)
        #expect(try String(contentsOf: dest.fileURL(named: "hello.txt"), encoding: .utf8) == "Hello MacArchiver root file.\n")
    }

    @Test("AES-256 ZIP: wrong password distinguishes from corruption, cancel returns cancelled")
    func encryptedZipWrongAndCancel() async throws {
        let engine = try TestFixtures.makeEngine()
        let dest = try PrivateTempDirectory(prefix: "pw-zip-out")
        defer { dest.cleanup() }

        // 1. Direct wrong password throws .wrongPassword (NOT .corruptedArchive)
        do {
            _ = try await engine.extract(
                request: ExtractRequest(
                    archiveURL: TestFixtures.fixture("encrypted_zip_aes.zip"),
                    destinationURL: dest.url,
                    overwritePolicy: .overwriteAll,
                    password: "definitely-wrong"
                )
            )
            Issue.record("Expected wrongPassword")
        } catch let error as ArchiveError {
            if case .wrongPassword = error {
                // Expected
            } else {
                Issue.record("Expected wrongPassword, got \(error)")
            }
        }

        // 2. Cancelling password prompt returns .cancelled
        let cancelSupplier = ScriptedPasswordSupplier([nil])
        do {
            _ = try await engine.extractWithPasswordRetry(
                request: ExtractRequest(
                    archiveURL: TestFixtures.fixture("encrypted_zip_aes.zip"),
                    destinationURL: dest.url,
                    overwritePolicy: .overwriteAll
                ),
                passwordProvider: { ctx in cancelSupplier.next(context: ctx) }
            )
            Issue.record("Expected cancelled")
        } catch let error as ArchiveError {
            #expect(error == .cancelled)
        }
    }

    @Test("Multi-password ZIP: re-prompts when second entry fails cached password instead of looping")
    func multiPasswordZipRePromptsForSecondEntry() async throws {
        let engine = try TestFixtures.makeEngine()
        let workspace = try PrivateTempDirectory(prefix: "multi-pw")
        defer { workspace.cleanup() }

        let fileA = workspace.fileURL(named: "a.txt")
        let fileB = workspace.fileURL(named: "b.txt")
        try "CONTENT_A".write(to: fileA, atomically: true, encoding: .utf8)
        try "CONTENT_B".write(to: fileB, atomically: true, encoding: .utf8)

        let multiZip = workspace.fileURL(named: "multi.zip")
        let runner = ProcessRunner()
        // Add a.txt with passA, then append b.txt with passB using official 7zz
        let r1 = try await runner.run(
            executableURL: TestFixtures.sevenZipURL,
            arguments: ["a", "-tzip", "-mem=AES256", "-p", "-y", "--", multiZip.path, fileA.path],
            stdinData: Data("passA\n".utf8)
        )
        #expect(r1.exitCode == 0)
        let r2 = try await runner.run(
            executableURL: TestFixtures.sevenZipURL,
            arguments: ["a", "-tzip", "-mem=AES256", "-p", "-y", "--", multiZip.path, fileB.path],
            stdinData: Data("passB\n".utf8)
        )
        #expect(r2.exitCode == 0)

        // Scenario A: cached password "passA" fails on extracting b.txt -> re-prompts specifically for b.txt!
        let destSingle = try PrivateTempDirectory(prefix: "multi-pw-single")
        defer { destSingle.cleanup() }
        let singleSupplier = ScriptedPasswordSupplier(["passB"])

        let singleOutcome = try await engine.extractWithPasswordRetry(
            request: ExtractRequest(
                archiveURL: multiZip,
                selectedEntryPaths: ["b.txt"],
                destinationURL: destSingle.url,
                overwritePolicy: .overwriteAll,
                password: "passA"
            ),
            passwordProvider: { ctx in singleSupplier.next(context: ctx) }
        )
        #expect(singleSupplier.contexts.count == 1)
        #expect(singleSupplier.contexts[0].isRetry == true)
        #expect(singleSupplier.contexts[0].entryPath == "b.txt")
        #expect(singleOutcome.lastSuccessfulPassword == "passB")
        #expect(try String(contentsOf: destSingle.fileURL(named: "b.txt"), encoding: .utf8) == "CONTENT_B")

        // Scenario B: full extraction of multi.zip prompts for passA then passB and extracts BOTH files cleanly!
        let destAll = try PrivateTempDirectory(prefix: "multi-pw-all")
        defer { destAll.cleanup() }
        let allSupplier = ScriptedPasswordSupplier(["passA", "passB"])

        _ = try await engine.extractWithPasswordRetry(
            request: ExtractRequest(
                archiveURL: multiZip,
                destinationURL: destAll.url,
                overwritePolicy: .overwriteAll,
                password: nil
            ),
            passwordProvider: { ctx in allSupplier.next(context: ctx) }
        )
        #expect(allSupplier.contexts.count == 2)
        #expect(try String(contentsOf: destAll.fileURL(named: "a.txt"), encoding: .utf8) == "CONTENT_A")
        #expect(try String(contentsOf: destAll.fileURL(named: "b.txt"), encoding: .utf8) == "CONTENT_B")
    }

    @Test("Unencrypted archive extraction never prompts for password (C3 regression check)")
    func unencryptedNeverPrompts() async throws {
        let engine = try TestFixtures.makeEngine()
        let dest = try PrivateTempDirectory(prefix: "pw-regression")
        defer { dest.cleanup() }
        let supplier = ScriptedPasswordSupplier(["should-not-be-used"])

        _ = try await engine.extractWithPasswordRetry(
            request: ExtractRequest(
                archiveURL: TestFixtures.fixture("sample.zip"),
                destinationURL: dest.url,
                overwritePolicy: .overwriteAll
            ),
            passwordProvider: { ctx in supplier.next(context: ctx) }
        )
        #expect(supplier.contexts.isEmpty)
        #expect(try String(contentsOf: dest.fileURL(named: "hello.txt"), encoding: .utf8) == "Hello MacArchiver root file.\n")
    }
}
