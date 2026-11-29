import Foundation
import Testing
@testable import ArchiveKit
@testable import EngineHost
@testable import Domain

@Suite("ArchiveKit Test Integrity Integration Tests")
struct TestIntegrityIntegrationTests {
    @Test("Intact archives (zip, 7z, compressed RAR5, .tar.gz, .tar.bz2, .tar.xz) pass integrity test")
    func intactArchivesPass() async throws {
        let engine = try TestFixtures.makeEngine()

        for (name, expectInnerTar) in [
            ("sample.zip", false),
            ("sample.7z", false),
            ("sample_rar5_compressed.rar", false),
            ("sample.tar.gz", true),
            ("sample.tar.bz2", true),
            ("sample.tar.xz", true),
        ] {
            let report = try await engine.test(url: TestFixtures.fixture(name))
            #expect(report.passed == true, "Expected intact archive \(name) to pass")
            #expect(report.testedInnerTar == expectInnerTar)
            #expect(report.failedEntries.isEmpty)
        }
    }

    @Test("Truncated 7z and zip fail integrity test with error detail")
    func corruptedZipAnd7zFail() async throws {
        let engine = try TestFixtures.makeEngine()

        for name in ["corrupted_truncated.7z", "corrupted_truncated.zip"] {
            let report = try await engine.test(url: TestFixtures.fixture(name))
            #expect(report.passed == false, "Expected corrupted \(name) to fail")
            #expect(report.firstError != nil && !report.firstError!.isEmpty)
        }
    }

    @Test("Compressed tar (.tar.gz) with valid outer gzip and corrupted inner tar FAILS integrity test")
    func corruptedInnerTarFails() async throws {
        let engine = try TestFixtures.makeEngine()
        let report = try await engine.test(url: TestFixtures.fixture("corrupted_inner_tar.tar.gz"))
        #expect(report.testedInnerTar == true)
        #expect(report.passed == false, "Must detect corrupted inner tar even when outer gzip stream is valid!")
        #expect(report.failedEntries.contains("large.bin"))
        #expect(report.firstError?.contains("Data Error") == true)
    }

    @Test("Encrypted archive integrity test prompts for password and passes with right password")
    func encryptedArchiveTestWithPassword() async throws {
        let engine = try TestFixtures.makeEngine()
        let (report, pw) = try await engine.testWithPasswordRetry(
            url: TestFixtures.fixture("encrypted_zip_aes.zip"),
            initialPassword: nil,
            passwordProvider: { _ in TestFixtures.samplePassword }
        )
        #expect(report.passed == true)
        #expect(pw == TestFixtures.samplePassword)
    }
}
