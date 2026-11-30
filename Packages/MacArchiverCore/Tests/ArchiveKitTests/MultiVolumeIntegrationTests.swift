import Foundation
import CryptoKit
import Testing
@testable import ArchiveKit
@testable import EngineHost
@testable import Domain

@Suite("D2 Multi-Volume Integration Tests")
struct MultiVolumeIntegrationTests {
    @Test("7z split (.7z.001/.002/.003): opens from any volume, extracts exact bytes, fails cleanly on missing volume")
    func sevenZipSplitLifecycle() async throws {
        let engine = try TestFixtures.makeEngine()
        let workDir = try PrivateTempDirectory(prefix: "d2_7z_split")
        defer { workDir.cleanup() }

        // Deterministic incompressible payload so 7zz creates 3 volumes at 8 KiB each
        var payload = Data(count: 20_000)
        var state: UInt64 = 0x1234_5678_9ABC_DEF0
        payload.withUnsafeMutableBytes { buf in
            let bytes = buf.bindMemory(to: UInt8.self)
            for i in 0..<bytes.count {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                bytes[i] = UInt8(truncatingIfNeeded: state >> 33)
            }
        }
        let expectedHash = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()

        let srcFile = workDir.fileURL(named: "payload.bin")
        try payload.write(to: srcFile)

        let archiveBase = workDir.fileURL(named: "split.7z")
        let runner = ProcessRunner()
        let createResult = try await runner.run(
            executableURL: TestFixtures.sevenZipURL,
            arguments: ["a", "-v8k", "-y", "--", archiveBase.path, srcFile.path]
        )
        #expect(createResult.exitCode == 0)

        let vol1 = workDir.fileURL(named: "split.7z.001")
        let vol2 = workDir.fileURL(named: "split.7z.002")
        let vol3 = workDir.fileURL(named: "split.7z.003")
        #expect(FileManager.default.fileExists(atPath: vol1.path))
        #expect(FileManager.default.fileExists(atPath: vol2.path))
        #expect(FileManager.default.fileExists(atPath: vol3.path))

        // Open from .002 -> must normalize to .001 and track all 3 volumes
        let listing = try await engine.list(url: vol2)
        #expect(listing.archiveURL.lastPathComponent == "split.7z.001")
        #expect(listing.volumeURLs.count == 3)
        #expect(listing.entriesByPath["payload.bin"] != nil)

        // Extract from .002 -> exact SHA256 match
        let outDir = workDir.fileURL(named: "out_ok")
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let extractRes = try await engine.extract(
            request: ExtractRequest(archiveURL: vol2, destinationURL: outDir, overwritePolicy: .overwriteAll)
        )
        #expect(extractRes.extractedItemCount >= 1)
        let extractedData = try Data(contentsOf: outDir.appendingPathComponent("payload.bin"))
        let actualHash = SHA256.hash(data: extractedData).map { String(format: "%02x", $0) }.joined()
        #expect(actualHash == expectedHash)

        // Delete middle volume .002 -> must throw .missingVolume and NOT write to destination
        try FileManager.default.removeItem(at: vol2)
        let outFail = workDir.fileURL(named: "out_fail_gap")
        try FileManager.default.createDirectory(at: outFail, withIntermediateDirectories: true)
        do {
            _ = try await engine.extract(
                request: ExtractRequest(archiveURL: vol1, destinationURL: outFail, overwritePolicy: .overwriteAll)
            )
            Issue.record("Expected missingVolume error when .002 is deleted")
        } catch ArchiveError.missingVolume {
            // Expected
        }
        let remainingAfterGap = try FileManager.default.contentsOfDirectory(atPath: outFail.path)
        #expect(remainingAfterGap.isEmpty)
    }

    @Test("ZIP split (.z01/.z02 + .zip): rejects missing .zip without invoking 7zz, opens from .z01/.zip when complete, rejects missing .z01 without moving staging")
    func zipSplitLifecycle() async throws {
        let engine = try TestFixtures.makeEngine()
        let workDir = try PrivateTempDirectory(prefix: "d2_zip_split")
        defer { workDir.cleanup() }

        var payload = Data(count: 140_000)
        var state: UInt64 = 0xCAFE_BABE_DEAD_BEEF
        payload.withUnsafeMutableBytes { buf in
            let bytes = buf.bindMemory(to: UInt8.self)
            for i in 0..<bytes.count {
                state = state &* 6364136223846793005 &+ 1
                bytes[i] = UInt8(truncatingIfNeeded: state >> 32)
            }
        }
        let expectedHash = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()

        let srcFile = workDir.fileURL(named: "big.bin")
        try payload.write(to: srcFile)

        let zipMain = workDir.fileURL(named: "multi.zip")
        let runner = ProcessRunner()
        let zipResult = try await runner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/zip"),
            arguments: ["-q", "-s", "64k", "-j", zipMain.path, srcFile.path]
        )
        #expect(zipResult.exitCode == 0)

        let z01 = workDir.fileURL(named: "multi.z01")
        #expect(FileManager.default.fileExists(atPath: z01.path))
        #expect(FileManager.default.fileExists(atPath: zipMain.path))

        // 1. Complete set: open from .z01 -> normalizes to .zip and extracts exact bytes
        let listingFromZ01 = try await engine.list(url: z01)
        #expect(listingFromZ01.archiveURL.lastPathComponent == "multi.zip")
        #expect(listingFromZ01.volumeURLs.count >= 2)
        #expect(listingFromZ01.entriesByPath["big.bin"] != nil)

        let outFromZ01 = workDir.fileURL(named: "out_z01")
        try FileManager.default.createDirectory(at: outFromZ01, withIntermediateDirectories: true)
        _ = try await engine.extract(
            request: ExtractRequest(archiveURL: z01, destinationURL: outFromZ01, overwritePolicy: .overwriteAll)
        )
        let extractedData = try Data(contentsOf: outFromZ01.appendingPathComponent("big.bin"))
        let actualHash = SHA256.hash(data: extractedData).map { String(format: "%02x", $0) }.joined()
        #expect(actualHash == expectedHash)

        // 2. Missing .zip primary volume -> opening .z01 fails immediately with .missingVolume
        let backupZip = workDir.fileURL(named: "multi_hidden_zip")
        try FileManager.default.moveItem(at: zipMain, to: backupZip)
        do {
            _ = try await engine.list(url: z01)
            Issue.record("Expected missingVolume when .zip primary volume is absent")
        } catch ArchiveError.missingVolume {
            // Expected
        }
        try FileManager.default.moveItem(at: backupZip, to: zipMain)

        // 3. Missing .z01 while .zip exists -> extraction fails with .missingVolume and destination stays clean
        try FileManager.default.removeItem(at: z01)
        let outMissingZ01 = workDir.fileURL(named: "out_missing_z01")
        try FileManager.default.createDirectory(at: outMissingZ01, withIntermediateDirectories: true)
        do {
            _ = try await engine.extract(
                request: ExtractRequest(archiveURL: zipMain, destinationURL: outMissingZ01, overwritePolicy: .overwriteAll)
            )
            Issue.record("Expected missingVolume when .z01 is missing")
        } catch ArchiveError.missingVolume {
            // Expected
        }
        let destContents = try FileManager.default.contentsOfDirectory(atPath: outMissingZ01.path)
        #expect(destContents.isEmpty)
    }

    @Test("SevenZipErrorMapper maps exit code 1 with Missing volume to .missingVolume instead of .warning")
    func errorMapperMissingVolumeOnExitCode1() {
        let mapper = SevenZipErrorMapper()
        let mapped = mapper.mapError(
            exitCode: 1,
            stdout: "ERROR = Missing volume : test.z01",
            stderr: "",
            passwordWasProvided: false
        )
        if case .missingVolume(let msg) = mapped {
            #expect(msg.contains("Missing volume"))
        } else {
            Issue.record("Expected .missingVolume on exit code 1, got \(String(describing: mapped))")
        }
    }
}
