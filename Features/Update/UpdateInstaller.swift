import Foundation
import OSLog
import UpdateKit

/// A downloaded, SHA-256 verified, and code-signature verified update ready to install.
struct PreparedUpdate: Sendable, Equatable {
    let candidate: UpdateCandidate
    let stagingDirectoryURL: URL
    let verifiedAppURL: URL
    let installLocationStatus: InstallLocationStatus
}

/// Coordinates downloading, verifying, staging, and launching the detached replacement script.
/// Intentionally uses standalone `Foundation.Process` (never `ProcessRunner` or `ProcessRegistry`)
/// so app termination hooks never terminate the post-quit installer.
final class UpdateInstaller: Sendable {
    private static let logger = Logger(subsystem: "com.wszf.Linglong", category: "update")

    let client: UpdateClient
    private let currentAppURL: URL
    private let currentBundleIdentifier: String?
    private let expectedTeamIdentifier: String?

    init(
        client: UpdateClient,
        currentAppURL: URL = Bundle.main.bundleURL,
        currentBundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) {
        self.client = client
        self.currentAppURL = currentAppURL
        self.currentBundleIdentifier = currentBundleIdentifier
        // Ad-hoc builds have teamIdentifier == nil (only strict signature integrity is verified);
        // Developer ID builds preserve teamIdentifier to enforce team continuity across updates.
        self.expectedTeamIdentifier = UpdateBundleVerifier.readCodeSignatureInfo(at: currentAppURL)?.teamIdentifier
    }

    /// Downloads `SHA256SUMS.txt` and the release zip, verifies SHA-256, extracts with `ditto`,
    /// verifies bundle structure/metadata/signature, and clears quarantine on the staged `.app`.
    func prepare(
        candidate: UpdateCandidate,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void,
        onVerifying: @escaping @Sendable () -> Void
    ) async throws -> PreparedUpdate {
        let locationStatus = UpdateStaging.checkInstallLocation(appURL: currentAppURL)
        if locationStatus == .readOnlyLocation {
            throw UpdateError.runningFromReadOnlyLocation
        }

        guard let bundleID = currentBundleIdentifier, !bundleID.isEmpty else {
            throw UpdateError.invalidBundle("无法确定当前应用的 Bundle Identifier")
        }

        let stagingRoot = UpdateStaging.stagingRootURL()
        try FileManager.default.createDirectory(
            at: stagingRoot,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let requiredSpace = max(candidate.zipAsset.size * 3, 64 * 1024 * 1024)
        try UpdateStaging.checkAvailableDiskSpace(at: stagingRoot, requiredBytes: requiredSpace)

        let stagingDir = try UpdateStaging.createStagingDirectory(under: stagingRoot)
        var keepStaging = false
        defer {
            if !keepStaging {
                try? FileManager.default.removeItem(at: stagingDir)
            }
        }

        // 1. Fetch checksum manifest first so missing entries fail fast before downloading the zip.
        let manifest = try await client.downloadChecksumManifest(asset: candidate.checksumAsset)
        guard let expectedSHA256 = manifest.sha256(for: candidate.zipAsset.name) else {
            throw UpdateError.checksumMissing
        }

        try Task.checkCancellation()

        // 2. Download the release zip with live byte progress.
        let zipURL = stagingDir.appendingPathComponent(candidate.zipAsset.name, isDirectory: false)
        try await client.download(asset: candidate.zipAsset, to: zipURL, progress: onProgress)

        try Task.checkCancellation()
        onVerifying()

        // 3. Perform CPU/IO-bound verification and extraction off the main actor.
        let expectedTeam = expectedTeamIdentifier
        let verifiedAppURL: URL = try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()

            let actualSHA256 = try ChecksumManifest.sha256Hex(ofFileAt: zipURL)
            guard actualSHA256 == expectedSHA256 else {
                throw UpdateError.checksumMismatch
            }

            try Task.checkCancellation()

            let extractDir = stagingDir.appendingPathComponent("extracted", isDirectory: true)
            try FileManager.default.createDirectory(
                at: extractDir,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )

            try Self.runDetachedTool(
                executablePath: "/usr/bin/ditto",
                arguments: ["-x", "-k", zipURL.path, extractDir.path],
                failureMessage: "解压更新包失败"
            )

            try Task.checkCancellation()

            let policy = UpdateBundleVerificationPolicy(
                expectedBundleIdentifier: bundleID,
                expectedVersion: candidate.version,
                expectedTeamIdentifier: expectedTeam
            )
            let appURL = try UpdateBundleVerifier.verifyExtractedBundle(at: extractDir, policy: policy)

            // Explicitly strip com.apple.quarantine so ad-hoc replacement is not blocked or translocated.
            Self.stripQuarantineBestEffort(at: appURL)

            // Remove the zip once verified to keep cache footprint small.
            try? FileManager.default.removeItem(at: zipURL)

            return appURL
        }.value

        keepStaging = true
        return PreparedUpdate(
            candidate: candidate,
            stagingDirectoryURL: stagingDir,
            verifiedAppURL: verifiedAppURL,
            installLocationStatus: locationStatus
        )
    }

    /// Re-verifies staged bundle integrity right before launching the detached install script,
    /// then spawns `/bin/bash` outside `ProcessRegistry` so it survives `NSApp.terminate(nil)`.
    func launchInstallerScript(for prepared: PreparedUpdate) throws {
        let locationStatus = UpdateStaging.checkInstallLocation(appURL: currentAppURL)
        switch locationStatus {
        case .writable:
            break
        case .readOnlyLocation:
            throw UpdateError.runningFromReadOnlyLocation
        case .notWritable(let path):
            throw UpdateError.installLocationNotWritable(path)
        }

        guard FileManager.default.fileExists(atPath: prepared.verifiedAppURL.path) else {
            throw UpdateError.invalidBundle("已下载的更新包已失效或被清理，请重新下载")
        }

        // Re-check code signature immediately before replacement to close TOCTOU window.
        _ = try UpdateBundleVerifier.verifyCodeSignature(
            at: prepared.verifiedAppURL,
            helperRelativePath: "Contents/Helpers/7zz",
            expectedTeamIdentifier: expectedTeamIdentifier
        )

        let logFileURL = try UpdateStaging.prepareInstallLogFile()
        let scriptURL = prepared.stagingDirectoryURL.appendingPathComponent("install-update.sh", isDirectory: false)
        try UpdateInstallScriptBuilder.writeScript(to: scriptURL)

        let resolvedTargetApp = currentAppURL.resolvingSymlinksInPath().standardizedFileURL
        let args = UpdateInstallScriptBuilder.Arguments(
            parentPID: ProcessInfo.processInfo.processIdentifier,
            targetAppPath: resolvedTargetApp.path,
            newAppPath: prepared.verifiedAppURL.path,
            stagingDirectoryPath: prepared.stagingDirectoryURL.path,
            logFilePath: logFileURL.path,
            relaunchAfterInstall: true,
            waitTimeoutSeconds: 60
        )

        // Direct Foundation.Process launch without ProcessRegistry registration so
        // AppDelegate.applicationWillTerminate cannot kill the installer.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [scriptURL.path] + args.processArguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        Self.logger.info("Launching detached update installer for version \(prepared.candidate.version.description, privacy: .public)")
        try process.run()
    }

    private static func runDetachedTool(
        executablePath: String,
        arguments: [String],
        failureMessage: String
    ) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let stderrPipe = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            throw UpdateError.invalidBundle("\(failureMessage)：\(error.localizedDescription)")
        }
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: errData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let detail = errText.isEmpty ? "退出码 \(process.terminationStatus)" : errText
            throw UpdateError.invalidBundle("\(failureMessage)（\(detail)）")
        }
    }

    private static func stripQuarantineBestEffort(at url: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        process.arguments = ["-dr", "com.apple.quarantine", url.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }
}
