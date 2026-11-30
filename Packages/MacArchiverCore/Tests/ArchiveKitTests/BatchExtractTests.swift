import Foundation
import Testing
@testable import ArchiveKit
@testable import EngineHost
@testable import Domain

@Suite("D6 Batch Extraction & Finder Services Tests")
struct BatchExtractTests {
    @Test("Deduplicates multi-volume selections and extracts a 3-volume split set only once")
    func multiVolumeDeduplicationInBatch() async throws {
        let engine = try TestFixtures.makeEngine()
        let workDir = try PrivateTempDirectory(prefix: "d6_batch_mv")
        defer { workDir.cleanup() }

        // Create a real 3-volume .7z.001/.002/.003 archive
        var payload = Data(count: 20_000)
        payload.withUnsafeMutableBytes { buf in
            let bytes = buf.bindMemory(to: UInt8.self)
            var s: UInt64 = 42
            for i in 0..<bytes.count {
                s = s &* 6364136223846793005 &+ 1
                bytes[i] = UInt8(truncatingIfNeeded: s >> 33)
            }
        }
        let srcFile = workDir.fileURL(named: "data.bin")
        try payload.write(to: srcFile)

        let runner = ProcessRunner()
        let createRes = try await runner.run(
            executableURL: TestFixtures.sevenZipURL,
            arguments: ["a", "-v8k", "-y", "--", workDir.fileURL(named: "multi.7z").path, srcFile.path]
        )
        #expect(createRes.exitCode == 0)

        let v1 = workDir.fileURL(named: "multi.7z.001")
        let v2 = workDir.fileURL(named: "multi.7z.002")
        let v3 = workDir.fileURL(named: "multi.7z.003")

        // Pure deduplication check
        let deduped = BatchExtractCoordinator.deduplicateArchiveURLs([v3, v1, v2])
        #expect(deduped.count == 1)
        #expect(deduped[0].entryVolumeURL.lastPathComponent == "multi.7z.001")

        // Run batch passing all 3 volume URLs -> must extract ONLY ONCE
        let outDir = workDir.fileURL(named: "out")
        let coordinator = BatchExtractCoordinator(engine: engine)
        let summary = await coordinator.runBatch(
            urls: [v3, v1, v2],
            options: BatchExtractOptions(destinationMode: .customDirectory(outDir))
        )

        #expect(summary.outcomes.count == 1)
        #expect(summary.succeededCount == 1)
        #expect(summary.failedCount == 0)
        #expect(FileManager.default.fileExists(atPath: outDir.appendingPathComponent("data.bin").path))
    }

    @Test("Serial batch extracts two ZIPs cleanly and isolates single-archive failure without aborting remaining archives")
    func twoZipsAndFailureIsolation() async throws {
        let engine = try TestFixtures.makeEngine()
        let workDir = try PrivateTempDirectory(prefix: "d6_batch_two")
        defer { workDir.cleanup() }

        let zipA = workDir.fileURL(named: "alpha.zip")
        let zipB = workDir.fileURL(named: "beta.zip")
        let badZip = workDir.fileURL(named: "broken.zip")
        try FileManager.default.copyItem(at: TestFixtures.fixture("sample.zip"), to: zipA)
        try FileManager.default.copyItem(at: TestFixtures.fixture("sample.zip"), to: zipB)
        try FileManager.default.copyItem(at: TestFixtures.fixture("corrupted_truncated.zip"), to: badZip)

        let outDir = workDir.fileURL(named: "out_dir")
        let coordinator = BatchExtractCoordinator(engine: engine)
        let summary = await coordinator.runBatch(
            urls: [zipA, badZip, zipB],
            options: BatchExtractOptions(
                destinationMode: .customDirectory(outDir),
                rootFolderPolicy: .whenMultipleTopLevel,
                overwritePolicy: .autoRename
            )
        )

        #expect(summary.outcomes.count == 3)
        #expect(summary.succeededCount == 2)
        #expect(summary.failedCount == 1)
        #expect(!summary.wasCancelled)
        #expect(FileManager.default.fileExists(atPath: outDir.appendingPathComponent("alpha/hello.txt").path))
        #expect(FileManager.default.fileExists(atPath: outDir.appendingPathComponent("beta/hello.txt").path))
    }
}
