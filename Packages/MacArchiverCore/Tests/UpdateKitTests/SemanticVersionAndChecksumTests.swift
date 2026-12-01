import Foundation
import Testing
@testable import UpdateKit

@Suite("SemanticVersion & ChecksumManifest Tests")
struct SemanticVersionAndChecksumTests {
    @Test("Parses standard, v-prefixed, two-segment, prerelease, and build metadata versions")
    func parsesValidVersions() throws {
        let v1 = try #require(SemanticVersion("v1.2.3"))
        #expect(v1 == SemanticVersion(major: 1, minor: 2, patch: 3))
        #expect(v1.description == "1.2.3")
        #expect(!v1.isPrerelease)

        let v2 = try #require(SemanticVersion("V1.2"))
        #expect(v2 == SemanticVersion(major: 1, minor: 2, patch: 0))
        #expect(v2.description == "1.2.0")

        let twoSeg = try #require(SemanticVersion("1.2"))
        let threeSeg = try #require(SemanticVersion("1.2.0"))
        #expect(twoSeg == threeSeg)

        let buildWithHyphen = try #require(SemanticVersion("1.2.3+build-1.2026"))
        #expect(!buildWithHyphen.isPrerelease)
        #expect(buildWithHyphen == v1)

        let pre = try #require(SemanticVersion("v1.2.3-beta.1+exp.sha.5114f85"))
        #expect(pre.isPrerelease)
        #expect(pre.description == "1.2.3-beta.1")
    }

    @Test("Follows SemVer 2.0 prerelease precedence chain")
    func prereleaseOrderingChain() throws {
        let rawChain = [
            "1.0.0-alpha",
            "1.0.0-alpha.1",
            "1.0.0-alpha.beta",
            "1.0.0-beta",
            "1.0.0-beta.2",
            "1.0.0-beta.11",
            "1.0.0-rc.1",
            "1.0.0",
        ]
        let versions = try rawChain.map { try #require(SemanticVersion($0)) }
        for i in 0..<(versions.count - 1) {
            #expect(versions[i] < versions[i + 1], "Expected \(versions[i]) < \(versions[i + 1])")
            #expect(!(versions[i + 1] < versions[i]))
        }
    }

    @Test("Rejects malformed, negative, whitespace-padded, or overflowing versions")
    func rejectsInvalidVersions() {
        let invalid = [
            "",
            " ",
            "v",
            "1",
            "1.2.3.4",
            "1.2.",
            ".1.2",
            "1.2.3-",
            "1.2.3+",
            "1.2.3-alpha..1",
            "1.2.3-alpha!",
            "-1.2.3",
            " 1.2.3",
            "1.2.3 ",
            "vv1.2.3",
            "abc",
            "99999999999999999999999.0.0",
            "1.0.0-999999999999999999999999999",
        ]
        for text in invalid {
            #expect(SemanticVersion(text) == nil, "Expected nil for invalid version '\(text)'")
        }
    }

    @Test("Parses shasum manifests including binary *, CRLF, uppercase, spaces, ./ prefix, and ignores bad lines")
    func parsesChecksumManifest() {
        let h1 = String(repeating: "A", count: 64)
        let h2 = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
        let h3 = String(repeating: "f", count: 64)
        let hShort = String(repeating: "a", count: 63)
        let hLong = String(repeating: "a", count: 65)
        let hNonHex = String(repeating: "g", count: 64)

        let text = [
            "",
            "\(h1)  Linglong-0.2.0-macOS-arm64.zip",
            "\(h2) *./Linglong 0.2.0 Beta.dmg",
            "\(h3)  Linglong-0.2.0-macOS-arm64.zip", // duplicate: first wins
            "\(hShort)  short.zip",
            "\(hLong)  long.zip",
            "\(hNonHex)  nonhex.zip",
            "not a checksum line at all",
        ].joined(separator: "\r\n")

        let manifest = ChecksumManifest(text: text)
        #expect(manifest.count == 2)
        #expect(manifest.sha256(for: "Linglong-0.2.0-macOS-arm64.zip") == h1.lowercased())
        #expect(manifest.sha256(for: "./Linglong-0.2.0-macOS-arm64.zip") == h1.lowercased())
        #expect(manifest.sha256(for: "Linglong 0.2.0 Beta.dmg") == h2)
        #expect(manifest.sha256(for: "short.zip") == nil)
        #expect(manifest.sha256(for: "long.zip") == nil)
        #expect(manifest.sha256(for: "nonhex.zip") == nil)

        let emptyManifest = ChecksumManifest(text: "invalid\n\n12345  nope\n")
        #expect(emptyManifest.isEmpty)
    }

    @Test("Computes SHA-256 for known vector 'abc' and multi-chunk files > 1 MiB")
    func computesFileSHA256() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UpdateKit-SHA256-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let abcURL = tempDir.appendingPathComponent("abc.txt")
        try Data("abc".utf8).write(to: abcURL)
        let abcHash = try ChecksumManifest.sha256Hex(ofFileAt: abcURL)
        #expect(abcHash == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")

        // File larger than 1 MiB chunk boundary (1.5 MiB of 'A')
        let largeSize = 1_536 * 1024
        let largeData = Data(repeating: 0x41, count: largeSize)
        let largeURL = tempDir.appendingPathComponent("large.bin")
        try largeData.write(to: largeURL)
        let streamedHash = try ChecksumManifest.sha256Hex(ofFileAt: largeURL, chunkSize: 256 * 1024)
        let singleChunkHash = try ChecksumManifest.sha256Hex(ofFileAt: largeURL, chunkSize: 2 * 1024 * 1024)
        #expect(streamedHash == singleChunkHash)
        #expect(streamedHash.count == 64)
    }
}
