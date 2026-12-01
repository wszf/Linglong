import Foundation
import Testing
@testable import UpdateKit

@Suite("UpdateBundleVerifier Integration Tests")
struct UpdateBundleVerifierTests {
    private static func projectRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static func runTool(_ executable: String, args: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw NSError(
                domain: "UpdateBundleVerifierTests",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "\(executable) failed: \(output)"]
            )
        }
    }

    /// Creates a minimal ad-hoc signed `Linglong.app` bundle containing a real arm64 Mach-O
    /// executable and helper binary (`Contents/Helpers/7zz`).
    private static func makeSignedTestApp(
        in parentDir: URL,
        bundleID: String = "com.wszf.Linglong",
        shortVersion: String = "0.2.0",
        minOS: String = "14.0",
        includeHelper: Bool = true
    ) throws -> URL {
        let fm = FileManager.default
        let appURL = parentDir.appendingPathComponent("Linglong.app", isDirectory: true)
        let macOSDir = appURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
        let helpersDir = appURL.appendingPathComponent("Contents/Helpers", isDirectory: true)
        let resourcesDir = appURL.appendingPathComponent("Contents/Resources", isDirectory: true)
        try fm.createDirectory(at: macOSDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: helpersDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: resourcesDir, withIntermediateDirectories: true)

        // Reuse a small real system Mach-O binary (universal/arm64) as both main executable and helper.
        let systemBinary = URL(fileURLWithPath: "/usr/bin/true")
        let mainExec = macOSDir.appendingPathComponent("Linglong")
        try fm.copyItem(at: systemBinary, to: mainExec)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mainExec.path)

        let helperURL = helpersDir.appendingPathComponent("7zz")
        if includeHelper {
            let repoHelper = projectRoot().appendingPathComponent("Helpers/7zz")
            let srcHelper = fm.isExecutableFile(atPath: repoHelper.path) ? repoHelper : systemBinary
            try fm.copyItem(at: srcHelper, to: helperURL)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helperURL.path)
        }

        let plist: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleExecutable": "Linglong",
            "CFBundleName": "玲珑",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": shortVersion,
            "CFBundleVersion": "2",
            "LSMinimumSystemVersion": minOS,
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: appURL.appendingPathComponent("Contents/Info.plist"))

        // Inside-out ad-hoc signing matching Scripts/build.sh
        if includeHelper {
            try runTool("/usr/bin/codesign", args: ["--force", "--sign", "-", helperURL.path])
        }
        try runTool("/usr/bin/codesign", args: ["--force", "--sign", "-", appURL.path])
        return appURL
    }

    @Test("Passes ditto --sequesterRsrc zip with __MACOSX, two-segment version, and strict signature validation")
    func verifiesDittoSequesterRsrcBundle() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("UpdateKit-VerifyOK-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let srcDir = tempRoot.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        let appURL = try Self.makeSignedTestApp(in: srcDir, shortVersion: "1.2", minOS: "14.0")

        // Attach an extended attribute so `ditto --sequesterRsrc` emits a top-level `__MACOSX` directory.
        try Self.runTool("/usr/bin/xattr", args: ["-w", "com.example.test", "1", appURL.appendingPathComponent("Contents/Info.plist").path])

        let zipURL = tempRoot.appendingPathComponent("Linglong-1.2-macOS-arm64.zip")
        try Self.runTool("/usr/bin/ditto", args: ["-c", "-k", "--sequesterRsrc", "--keepParent", appURL.path, zipURL.path])

        let extractDir = tempRoot.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
        try Self.runTool("/usr/bin/ditto", args: ["-x", "-k", zipURL.path, extractDir.path])

        // Also add a .DS_Store to confirm it is ignored alongside __MACOSX.
        try Data("x".utf8).write(to: extractDir.appendingPathComponent(".DS_Store"))

        let policy = UpdateBundleVerificationPolicy(
            expectedBundleIdentifier: "com.wszf.Linglong",
            expectedVersion: SemanticVersion(major: 1, minor: 2, patch: 0),
            currentOSVersion: SemanticVersion(major: 14, minor: 5, patch: 0),
            expectedTeamIdentifier: nil
        )
        let verifiedApp = try UpdateBundleVerifier.verifyExtractedBundle(at: extractDir, policy: policy)
        #expect(verifiedApp.lastPathComponent == "Linglong.app")

        // Reading signature info reports ad-hoc with nil team
        let sigInfo = try #require(UpdateBundleVerifier.readCodeSignatureInfo(at: verifiedApp))
        #expect(sigInfo.isAdHoc)
        #expect(sigInfo.teamIdentifier == nil)

        // When expectedTeamIdentifier is required (Developer ID mode), ad-hoc must be rejected!
        let teamPolicy = UpdateBundleVerificationPolicy(
            expectedBundleIdentifier: "com.wszf.Linglong",
            expectedVersion: SemanticVersion(major: 1, minor: 2, patch: 0),
            currentOSVersion: SemanticVersion(major: 14, minor: 5, patch: 0),
            expectedTeamIdentifier: "ABCDE12345"
        )
        #expect(throws: UpdateError.signatureInvalid) {
            _ = try UpdateBundleVerifier.verifyExtractedBundle(at: extractDir, policy: teamPolicy)
        }
    }

    @Test("Rejects tampered bundle signature, mismatched bundle ID, version, min OS, missing helper, symlinks, and extra top-level items")
    func rejectsTamperedAndInvalidBundles() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("UpdateKit-VerifyBad-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let basePolicy = UpdateBundleVerificationPolicy(
            expectedBundleIdentifier: "com.wszf.Linglong",
            expectedVersion: SemanticVersion(major: 0, minor: 2, patch: 0),
            currentOSVersion: SemanticVersion(major: 14, minor: 5, patch: 0)
        )

        // 1. Tampered file breaks code signature
        let tamperDir = tempRoot.appendingPathComponent("tamper", isDirectory: true)
        try FileManager.default.createDirectory(at: tamperDir, withIntermediateDirectories: true)
        let tamperedApp = try Self.makeSignedTestApp(in: tamperDir)
        try Data("evil".utf8).write(to: tamperedApp.appendingPathComponent("Contents/Resources/injected.txt"))
        #expect(throws: UpdateError.signatureInvalid) {
            _ = try UpdateBundleVerifier.verifyExtractedBundle(at: tamperDir, policy: basePolicy)
        }

        // 2. Wrong CFBundleIdentifier
        let wrongIDDir = tempRoot.appendingPathComponent("wrongID", isDirectory: true)
        try FileManager.default.createDirectory(at: wrongIDDir, withIntermediateDirectories: true)
        _ = try Self.makeSignedTestApp(in: wrongIDDir, bundleID: "com.evil.Fake")
        do {
            _ = try UpdateBundleVerifier.verifyExtractedBundle(at: wrongIDDir, policy: basePolicy)
            Issue.record("Expected invalidBundle for mismatched bundle ID")
        } catch let error as UpdateError {
            if case .invalidBundle = error { } else { Issue.record("Unexpected error: \(error)") }
        }

        // 3. Wrong CFBundleShortVersionString
        let wrongVerDir = tempRoot.appendingPathComponent("wrongVer", isDirectory: true)
        try FileManager.default.createDirectory(at: wrongVerDir, withIntermediateDirectories: true)
        _ = try Self.makeSignedTestApp(in: wrongVerDir, shortVersion: "0.1.9")
        do {
            _ = try UpdateBundleVerifier.verifyExtractedBundle(at: wrongVerDir, policy: basePolicy)
            Issue.record("Expected invalidBundle for version mismatch")
        } catch let error as UpdateError {
            if case .invalidBundle = error { } else { Issue.record("Unexpected error: \(error)") }
        }

        // 4. LSMinimumSystemVersion higher than currentOSVersion
        let highOSDir = tempRoot.appendingPathComponent("highOS", isDirectory: true)
        try FileManager.default.createDirectory(at: highOSDir, withIntermediateDirectories: true)
        _ = try Self.makeSignedTestApp(in: highOSDir, minOS: "15.0")
        do {
            _ = try UpdateBundleVerifier.verifyExtractedBundle(at: highOSDir, policy: basePolicy)
            Issue.record("Expected invalidBundle for unsupported LSMinimumSystemVersion")
        } catch let error as UpdateError {
            if case .invalidBundle = error { } else { Issue.record("Unexpected error: \(error)") }
        }

        // 5. Missing Contents/Helpers/7zz
        let noHelperDir = tempRoot.appendingPathComponent("noHelper", isDirectory: true)
        try FileManager.default.createDirectory(at: noHelperDir, withIntermediateDirectories: true)
        _ = try Self.makeSignedTestApp(in: noHelperDir, includeHelper: false)
        do {
            _ = try UpdateBundleVerifier.verifyExtractedBundle(at: noHelperDir, policy: basePolicy)
            Issue.record("Expected invalidBundle for missing 7zz helper")
        } catch let error as UpdateError {
            if case .invalidBundle = error { } else { Issue.record("Unexpected error: \(error)") }
        }

        // 6. Top-level Linglong.app is a symlink
        let symlinkRoot = tempRoot.appendingPathComponent("symlinkApp", isDirectory: true)
        try FileManager.default.createDirectory(at: symlinkRoot, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: symlinkRoot.appendingPathComponent("Linglong.app"),
            withDestinationURL: tamperedApp
        )
        do {
            _ = try UpdateBundleVerifier.inspectExtractedDirectory(at: symlinkRoot)
            Issue.record("Expected invalidBundle for symlinked .app")
        } catch let error as UpdateError {
            if case .invalidBundle = error { } else { Issue.record("Unexpected error: \(error)") }
        }

        // 7. Symlink inside bundle escaping bundle root
        let escapeRoot = tempRoot.appendingPathComponent("escapeSymlink", isDirectory: true)
        try FileManager.default.createDirectory(at: escapeRoot, withIntermediateDirectories: true)
        let escapeApp = try Self.makeSignedTestApp(in: escapeRoot)
        try FileManager.default.createSymbolicLink(
            atPath: escapeApp.appendingPathComponent("Contents/Resources/escape").path,
            withDestinationPath: "../../../../etc/hosts"
        )
        do {
            _ = try UpdateBundleVerifier.inspectExtractedDirectory(at: escapeRoot)
            Issue.record("Expected invalidBundle for escaping symlink")
        } catch let error as UpdateError {
            if case .invalidBundle = error { } else { Issue.record("Unexpected error: \(error)") }
        }

        // 8. Multiple top-level items
        let multiRoot = tempRoot.appendingPathComponent("multi", isDirectory: true)
        try FileManager.default.createDirectory(at: multiRoot, withIntermediateDirectories: true)
        _ = try Self.makeSignedTestApp(in: multiRoot)
        try Data("extra".utf8).write(to: multiRoot.appendingPathComponent("README.txt"))
        do {
            _ = try UpdateBundleVerifier.inspectExtractedDirectory(at: multiRoot)
            Issue.record("Expected invalidBundle for multiple top-level items")
        } catch let error as UpdateError {
            if case .invalidBundle = error { } else { Issue.record("Unexpected error: \(error)") }
        }
    }
}
