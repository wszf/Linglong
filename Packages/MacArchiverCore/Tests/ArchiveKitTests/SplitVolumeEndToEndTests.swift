import Foundation
import Testing
@testable import ArchiveKit
@testable import EngineHost
@testable import Domain

/// End-to-end split-volume coverage through the same path Finder "open to extract" uses
/// (`BatchExtractCoordinator.extractSingle`), plus the browse path (`engine.list`).
@Suite("Split volume end-to-end (open-to-extract and browse)")
struct SplitVolumeEndToEndTests {
    private enum Kind: String, CaseIterable {
        case sevenZip = "7z.001"
        case zipNumeric = "zip.001"
        case zipClassic = "z01"
    }

    /// Source tree with a multi-top-level layout, nested dir, non-ASCII names and incompressible data.
    private static func makeSourceTree(at root: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("sub"), withIntermediateDirectories: true)
        var payload = Data(count: 150_000)
        var state: UInt64 = 0xDEAD_BEEF_CAFE_F00D
        payload.withUnsafeMutableBytes { buf in
            let bytes = buf.bindMemory(to: UInt8.self)
            for i in 0..<bytes.count {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                bytes[i] = UInt8(truncatingIfNeeded: state >> 33)
            }
        }
        try payload.write(to: root.appendingPathComponent("rand.bin"))
        let text = (1...300).map { "line \($0) hello 玲珑 split test" }.joined(separator: "\n")
        try Data(text.utf8).write(to: root.appendingPathComponent("text.txt"))
        try Data("nested".utf8).write(to: root.appendingPathComponent("sub/n.txt"))
        try Data("x".utf8).write(to: root.appendingPathComponent("中文 名.txt"))
    }

    /// Creates the volume set inside `volumesDir` and returns its volume URLs in logical order.
    private static func makeVolumes(kind: Kind, source: URL, volumesDir: URL) async throws -> [URL]? {
        try FileManager.default.createDirectory(at: volumesDir, withIntermediateDirectories: true)
        let runner = ProcessRunner()
        let contents = try FileManager.default.contentsOfDirectory(atPath: source.path).sorted()
        switch kind {
        case .sevenZip, .zipNumeric:
            let base = volumesDir.appendingPathComponent(kind == .sevenZip ? "set.7z" : "set.zip")
            var args = ["a", "-v50k", "-y"]
            if kind == .zipNumeric { args.append("-tzip") }
            args.append(contentsOf: ["--", base.path])
            args.append(contentsOf: contents)
            let result = try await runner.run(
                executableURL: TestFixtures.sevenZipURL,
                arguments: args,
                currentDirectoryURL: source
            )
            guard result.exitCode == 0 else { return nil }
            let names = try FileManager.default.contentsOfDirectory(atPath: volumesDir.path).sorted()
            return names.map { volumesDir.appendingPathComponent($0) }
        case .zipClassic:
            let zipTool = URL(fileURLWithPath: "/usr/bin/zip")
            guard FileManager.default.isExecutableFile(atPath: zipTool.path) else { return nil }
            let out = volumesDir.appendingPathComponent("set.zip")
            let result = try await runner.run(
                executableURL: zipTool,
                arguments: ["-q", "-r", "-s", "64k", out.path] + contents,
                currentDirectoryURL: source
            )
            guard result.exitCode == 0 else { return nil }
            let names = try FileManager.default.contentsOfDirectory(atPath: volumesDir.path)
            // z01, z02, ..., then .zip last
            let ordered = names.sorted { lhs, rhs in
                if lhs.hasSuffix(".zip") != rhs.hasSuffix(".zip") { return rhs.hasSuffix(".zip") }
                return lhs < rhs
            }
            return ordered.map { volumesDir.appendingPathComponent($0) }
        }
    }

    private static func relativeFileMap(_ root: URL) throws -> [String: Data] {
        var map: [String: Data] = [:]
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey]
        ) else { return map }
        let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true else { continue }
            let path = url.standardizedFileURL.resolvingSymlinksInPath().path
            let rel = String(path.dropFirst(rootPath.count + 1))
            map[rel.precomposedStringWithCanonicalMapping] = try Data(contentsOf: url)
        }
        return map
    }

    private static func extractedMap(outcome: BatchExtractItemOutcome, volumesDir: URL) throws -> [String: Data] {
        var merged: [String: Data] = [:]
        let roots = outcome.extractedRootURLs
        for root in roots {
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir)
            if isDir.boolValue {
                let prefix = root.lastPathComponent.precomposedStringWithCanonicalMapping
                for (rel, data) in try relativeFileMap(root) { merged[prefix + "/" + rel] = data }
            } else {
                merged[root.lastPathComponent.precomposedStringWithCanonicalMapping] = try Data(contentsOf: root)
            }
        }
        return merged
    }

    private static func options() -> BatchExtractOptions {
        BatchExtractOptions(
            destinationMode: .currentFolder,
            rootFolderPolicy: .whenMultipleTopLevel,
            overwritePolicy: .autoRename,
            collisionNaming: .spaceIndex
        )
    }

    @Test("Open-to-extract from first, middle and last volume reproduces the source tree byte for byte")
    func extractFromEveryVolume() async throws {
        let engine = try TestFixtures.makeEngine()
        let coordinator = BatchExtractCoordinator(engine: engine)

        for kind in Kind.allCases {
            let work = try PrivateTempDirectory(prefix: "split_e2e_\(kind.rawValue)")
            defer { work.cleanup() }
            let source = work.fileURL(named: "src")
            try Self.makeSourceTree(at: source)
            let expected = try Self.relativeFileMap(source)

            guard let probeVolumes = try await Self.makeVolumes(
                kind: kind, source: source, volumesDir: work.fileURL(named: "probe")
            ), probeVolumes.count >= 3 else {
                Issue.record("Could not create >=3 volumes for \(kind.rawValue)")
                continue
            }

            for (label, index) in [("first", 0), ("middle", 1), ("last", probeVolumes.count - 1)] {
                let dir = work.fileURL(named: "vols_\(label)")
                guard let volumes = try await Self.makeVolumes(kind: kind, source: source, volumesDir: dir) else {
                    Issue.record("volume creation failed for \(kind.rawValue)")
                    continue
                }
                let requested = volumes[index]
                let resolution = VolumeSetResolver.resolve(url: requested)
                #expect(resolution.isMultiVolume, "\(kind.rawValue) \(label): not detected as multi-volume")
                #expect(resolution.volumeURLs.count == volumes.count, "\(kind.rawValue) \(label): volume count")

                // Finder may deliver several volumes at once: they must collapse into one job.
                let deduped = BatchExtractCoordinator.deduplicateArchiveURLs(volumes)
                #expect(deduped.count == 1, "\(kind.rawValue) \(label): volumes did not dedupe into one job")

                let outcome = await coordinator.extractSingle(volumeSet: resolution, options: Self.options())
                #expect(outcome.succeeded, "\(kind.rawValue) \(label): \(outcome.errorMessage ?? "no message")")
                let actual = try Self.extractedMap(outcome: outcome, volumesDir: dir)
                // Wrapper folder (named after the archive) is expected for multi-root archives.
                let stripped = Dictionary(uniqueKeysWithValues: actual.map { key, value -> (String, Data) in
                    let parts = key.split(separator: "/", maxSplits: 1).map(String.init)
                    return (parts.count == 2 ? parts[1] : key, value)
                })
                let normalizedExpected = Dictionary(uniqueKeysWithValues: expected.map {
                    ($0.key.precomposedStringWithCanonicalMapping, $0.value)
                })
                #expect(stripped == normalizedExpected, "\(kind.rawValue) \(label): extracted tree differs from source")

                // Volumes must stay untouched on success (no trash option).
                for volume in volumes {
                    #expect(FileManager.default.fileExists(atPath: volume.path))
                }
            }
        }
    }

    @Test("Browse path lists the whole set when opened from a middle volume")
    func browseFromMiddleVolume() async throws {
        let engine = try TestFixtures.makeEngine()
        for kind in Kind.allCases {
            let work = try PrivateTempDirectory(prefix: "split_browse_\(kind.rawValue)")
            defer { work.cleanup() }
            let source = work.fileURL(named: "src")
            try Self.makeSourceTree(at: source)
            guard let volumes = try await Self.makeVolumes(
                kind: kind, source: source, volumesDir: work.fileURL(named: "vols")
            ), volumes.count >= 3 else {
                Issue.record("Could not create >=3 volumes for \(kind.rawValue)")
                continue
            }
            let listing = try await engine.list(url: volumes[1])
            #expect(listing.volumeURLs.count == volumes.count, "\(kind.rawValue): volumeURLs")
            #expect(listing.entriesByPath["rand.bin"] != nil, "\(kind.rawValue): rand.bin missing in listing")
            #expect(listing.entriesByPath["sub/n.txt"] != nil, "\(kind.rawValue): sub/n.txt missing in listing")
        }
    }

    @Test("A missing volume gives a clear error and leaves no partial output, from first and middle volume")
    func missingVolumeIsReportedCleanly() async throws {
        let engine = try TestFixtures.makeEngine()
        let coordinator = BatchExtractCoordinator(engine: engine)

        for kind in Kind.allCases {
            // Remove a middle volume (and for classic zip, the .z02) so the gap is mid-set.
            for openIndex in [0, 1] {
                let work = try PrivateTempDirectory(prefix: "split_missing_\(kind.rawValue)")
                defer { work.cleanup() }
                let source = work.fileURL(named: "src")
                try Self.makeSourceTree(at: source)
                let dir = work.fileURL(named: "vols")
                guard var volumes = try await Self.makeVolumes(kind: kind, source: source, volumesDir: dir),
                      volumes.count >= 3 else {
                    Issue.record("Could not create >=3 volumes for \(kind.rawValue)")
                    continue
                }
                // Always drop volume index 1 (the second volume); open from index 0, or the next present one.
                try FileManager.default.removeItem(at: volumes[1])
                volumes.remove(at: 1)
                let requested = volumes[min(openIndex, volumes.count - 1)]
                let resolution = VolumeSetResolver.resolve(url: requested)
                let before = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))

                let outcome = await coordinator.extractSingle(volumeSet: resolution, options: Self.options())
                #expect(!outcome.succeeded, "\(kind.rawValue): extraction must fail when a volume is missing")
                let message = outcome.errorMessage ?? ""
                #expect(!message.isEmpty, "\(kind.rawValue): failure needs a user-visible message")
                #expect(message.contains("分卷") || message.contains("缺少") || message.contains("volume"),
                        "\(kind.rawValue): message should mention the missing volume, got: \(message)")
                #expect(message.components(separatedBy: "缺少").count <= 2,
                        "\(kind.rawValue): message repeats itself: \(message)")
                let after = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
                #expect(before == after, "\(kind.rawValue): failed extraction left output behind: \(after.subtracting(before))")
            }
        }
    }

    /// Optional: real RAR multipart sets cannot be generated without the proprietary RAR tool.
    /// Point `LINGLONG_RAR_FIXTURES` at a directory containing one multipart set to compare the
    /// open-to-extract result with a direct 7zz extraction of the first volume.
    @Test("External RAR multipart set extracts identically to direct 7zz output",
          .enabled(if: ProcessInfo.processInfo.environment["LINGLONG_RAR_FIXTURES"] != nil))
    func externalRarMultipart() async throws {
        let dirPath = try #require(ProcessInfo.processInfo.environment["LINGLONG_RAR_FIXTURES"])
        let engine = try TestFixtures.makeEngine()
        let coordinator = BatchExtractCoordinator(engine: engine)
        let work = try PrivateTempDirectory(prefix: "split_rar_ext")
        defer { work.cleanup() }
        let copy = work.fileURL(named: "vols")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: dirPath), to: copy)
        let names = try FileManager.default.contentsOfDirectory(atPath: copy.path).sorted()
        let first = try #require(names.first)

        let reference = work.fileURL(named: "reference")
        try FileManager.default.createDirectory(at: reference, withIntermediateDirectories: true)
        let ref = try await ProcessRunner().run(
            executableURL: TestFixtures.sevenZipURL,
            arguments: ["x", "-y", "-o" + reference.path, "--", copy.appendingPathComponent(first).path]
        )
        #expect(ref.exitCode == 0)
        let expected = try Self.relativeFileMap(reference)
        #expect(!expected.isEmpty)

        for (round, name) in [first, names[names.count / 2], names[names.count - 1]].enumerated() {
            // Fresh copy per round so auto-rename ("home 2") never muddies the comparison.
            let roundDir = work.fileURL(named: "round\(round)")
            try FileManager.default.copyItem(at: copy, to: roundDir)
            let resolution = VolumeSetResolver.resolve(url: roundDir.appendingPathComponent(name))
            #expect(resolution.scheme == .rarModern || resolution.scheme == .rarLegacy)
            let outcome = await coordinator.extractSingle(volumeSet: resolution, options: Self.options())
            #expect(outcome.succeeded, "\(name): \(outcome.errorMessage ?? "")")
            var actual = try Self.extractedMap(outcome: outcome, volumesDir: roundDir)
            if actual.keys.contains(where: { expected[$0] == nil }) {
                actual = Dictionary(uniqueKeysWithValues: actual.map { key, value in
                    (String(key.split(separator: "/", maxSplits: 1).last ?? Substring(key)), value)
                })
            }
            #expect(actual == expected, "\(name): tree differs from direct 7zz extraction")
        }

        // Missing middle volume must fail cleanly with a visible reason and no partial output.
        let gapDir = work.fileURL(named: "gap")
        try FileManager.default.copyItem(at: copy, to: gapDir)
        try FileManager.default.removeItem(at: gapDir.appendingPathComponent(names[1]))
        let before = Set(try FileManager.default.contentsOfDirectory(atPath: gapDir.path))
        let gapResolution = VolumeSetResolver.resolve(url: gapDir.appendingPathComponent(first))
        let gapOutcome = await coordinator.extractSingle(volumeSet: gapResolution, options: Self.options())
        #expect(!gapOutcome.succeeded)
        #expect(!(gapOutcome.errorMessage ?? "").isEmpty)
        let after = Set(try FileManager.default.contentsOfDirectory(atPath: gapDir.path))
        #expect(before == after, "failed RAR extraction left output behind: \(after.subtracting(before))")
    }
}
