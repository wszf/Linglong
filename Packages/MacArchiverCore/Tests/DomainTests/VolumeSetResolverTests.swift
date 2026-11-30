import Foundation
import Testing
@testable import Domain

@Suite("VolumeSetResolver & Multi-Volume Routing Tests")
struct VolumeSetResolverTests {
    @Test("Numeric split (.7z.001/.002/.003) normalizes to .001, excludes unrelated files, and detects gaps")
    func numericSplitResolution() {
        let dir = URL(fileURLWithPath: "/tmp/mv_test")
        let siblings = ["data.7z.003", "data.7z.001", "data.7z.002", "data.7z.bak", "other.7z.001"]

        let res = VolumeSetResolver.resolve(
            url: dir.appendingPathComponent("data.7z.002"),
            siblingFileNames: siblings
        )
        #expect(res.scheme == .numericSplit)
        #expect(res.isMultiVolume)
        #expect(res.entryVolumeURL.lastPathComponent == "data.7z.001")
        #expect(res.volumeURLs.map(\.lastPathComponent) == ["data.7z.001", "data.7z.002", "data.7z.003"])
        #expect(res.missingVolumeHints.isEmpty)

        // Gap detection (.002 missing)
        let gapRes = VolumeSetResolver.resolve(
            url: dir.appendingPathComponent("data.7z.001"),
            siblingFileNames: ["data.7z.001", "data.7z.003"]
        )
        #expect(gapRes.missingVolumeHints == ["data.7z.002"])
    }

    @Test("RAR modern (.part01.rar/.part02.rar) normalizes to smallest part and detects missing part01")
    func rarModernResolution() {
        let dir = URL(fileURLWithPath: "/tmp/mv_rar")
        let res = VolumeSetResolver.resolve(
            url: dir.appendingPathComponent("movie.part03.rar"),
            siblingFileNames: ["movie.part02.rar", "movie.part01.rar", "movie.part03.rar", "movie.rev"]
        )
        #expect(res.scheme == .rarModern)
        #expect(res.entryVolumeURL.lastPathComponent == "movie.part01.rar")
        #expect(res.volumeURLs.map(\.lastPathComponent) == ["movie.part01.rar", "movie.part02.rar", "movie.part03.rar"])
        #expect(res.missingVolumeHints.isEmpty)

        let missingFirst = VolumeSetResolver.resolve(
            url: dir.appendingPathComponent("movie.part02.rar"),
            siblingFileNames: ["movie.part02.rar", "movie.part03.rar"]
        )
        #expect(missingFirst.missingVolumeHints == ["movie.part01.rar"])
    }

    @Test("RAR legacy (.rar + .r00/.r01) resolves to .rar when present and flags missing .rar when absent")
    func rarLegacyResolution() {
        let dir = URL(fileURLWithPath: "/tmp/mv_rar_old")
        let res = VolumeSetResolver.resolve(
            url: dir.appendingPathComponent("pkg.r01"),
            siblingFileNames: ["pkg.rar", "pkg.r00", "pkg.r01", "pkg.txt"]
        )
        #expect(res.scheme == .rarLegacy)
        #expect(res.entryVolumeURL.lastPathComponent == "pkg.rar")
        #expect(res.volumeURLs.map(\.lastPathComponent) == ["pkg.rar", "pkg.r00", "pkg.r01"])
        #expect(res.missingVolumeHints.isEmpty)

        // Missing .rar
        let missingMain = VolumeSetResolver.resolve(
            url: dir.appendingPathComponent("pkg.r00"),
            siblingFileNames: ["pkg.r00", "pkg.r01"]
        )
        #expect(missingMain.entryVolumeURL.lastPathComponent == "pkg.r00")
        #expect(missingMain.missingVolumeHints.contains("pkg.rar"))

        // Standalone .rar without .r00 is single
        let single = VolumeSetResolver.resolve(
            url: dir.appendingPathComponent("solo.rar"),
            siblingFileNames: ["solo.rar"]
        )
        #expect(single.scheme == .single)
        #expect(!single.isMultiVolume)
    }

    @Test("ZIP split (.z01/.z02 + .zip) normalizes to .zip and rejects missing .zip primary volume")
    func zipSplitResolution() {
        let dir = URL(fileURLWithPath: "/tmp/mv_zip")
        let res = VolumeSetResolver.resolve(
            url: dir.appendingPathComponent("backup.z01"),
            siblingFileNames: ["backup.z01", "backup.z02", "backup.zip", "backup.zip.bak"]
        )
        #expect(res.scheme == .zipSplit)
        #expect(res.entryVolumeURL.lastPathComponent == "backup.zip")
        #expect(res.volumeURLs.map(\.lastPathComponent) == ["backup.z01", "backup.z02", "backup.zip"])
        #expect(res.missingPrimaryVolumeMessage == nil)
        #expect(res.missingVolumeHints.isEmpty)

        // Missing .zip primary volume when opening .z01
        let missingZip = VolumeSetResolver.resolve(
            url: dir.appendingPathComponent("backup.z01"),
            siblingFileNames: ["backup.z01", "backup.z02"]
        )
        #expect(missingZip.missingPrimaryVolumeMessage != nil)
        #expect(missingZip.missingVolumeHints.contains("backup.zip"))

        // Window router deduplication after normalizing .z01 -> .zip
        let existingID = UUID()
        let zipURL = dir.appendingPathComponent("backup.zip")
        let decision = ArchiveWindowRouter.decideOpen(
            url: res.entryVolumeURL,
            sessions: [ArchiveWindowSessionSnapshot(id: existingID, archiveURL: zipURL, isLoading: false)]
        )
        #expect(decision == .bringExistingToFront(sessionID: existingID))
    }
}
