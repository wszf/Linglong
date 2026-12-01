import Foundation
import Testing
@testable import UpdateKit

@Suite("Install Script & Staging Tests")
struct UpdateInstallScriptAndStagingTests {
    @Test("Install script enforces safety invariants in static text")
    func scriptStaticSafetyInvariants() {
        let script = UpdateInstallScriptBuilder.scriptContents
        #expect(script.contains("set -euo pipefail"))
        #expect(script.contains("trap '' HUP"))
        #expect(script.contains("xattr -dr com.apple.quarantine \"$STAGED_NEW\" 2>/dev/null || true"))
        #expect(script.contains("/bin/rm -rf -- \"$TARGET_APP\" || true"))
        #expect(script.contains("/bin/mv -- \"$BACKUP_APP\" \"$TARGET_APP\""))
        #expect(script.contains("lsregister"))
    }

    @Test("Install script waits for parent PID, replaces renamed app with special chars, cleans up, and writes log")
    func installScriptEndToEndReplacement() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("UpdateKit-InstallOK-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let stagingDir = root.appendingPathComponent("staging", isDirectory: true)
        try fm.createDirectory(at: appsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        // Include spaces, Chinese characters, parentheses, and `$1` to prove argv safety (no shell injection).
        let targetApp = appsDir.appendingPathComponent("玲珑 (测试) $1.app", isDirectory: true)
        try fm.createDirectory(at: targetApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try Data("old-version".utf8).write(to: targetApp.appendingPathComponent("Contents/marker.txt"))

        let newApp = stagingDir.appendingPathComponent("Linglong.app", isDirectory: true)
        try fm.createDirectory(at: newApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try Data("new-version".utf8).write(to: newApp.appendingPathComponent("Contents/marker.txt"))

        let scriptURL = root.appendingPathComponent("install.sh")
        try UpdateInstallScriptBuilder.writeScript(to: scriptURL)

        let logURL = root.appendingPathComponent("Logs/update.log")

        // Spawn a short-lived dummy parent process that exits after 0.3s
        let dummy = Process()
        dummy.executableURL = URL(fileURLWithPath: "/bin/sleep")
        dummy.arguments = ["0.3"]
        try dummy.run()
        let dummyPID = dummy.processIdentifier

        let args = UpdateInstallScriptBuilder.Arguments(
            parentPID: dummyPID,
            targetAppPath: targetApp.path,
            newAppPath: newApp.path,
            stagingDirectoryPath: stagingDir.path,
            logFilePath: logURL.path,
            relaunchAfterInstall: false,
            waitTimeoutSeconds: 5
        )

        let runner = Process()
        runner.executableURL = URL(fileURLWithPath: "/bin/bash")
        runner.arguments = [scriptURL.path] + args.processArguments
        runner.standardInput = FileHandle.nullDevice
        runner.standardOutput = FileHandle.nullDevice
        runner.standardError = FileHandle.nullDevice
        try runner.run()
        runner.waitUntilExit()
        dummy.waitUntilExit()

        #expect(runner.terminationStatus == 0)

        let marker = try String(contentsOf: targetApp.appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
        #expect(marker == "new-version")
        #expect(!fm.fileExists(atPath: stagingDir.path))

        // No leftover hidden backup or staged new directories
        let remaining = try fm.contentsOfDirectory(atPath: appsDir.path)
        #expect(remaining == ["玲珑 (测试) $1.app"])

        // Persistent log file exists and records success
        let logText = try String(contentsOf: logURL, encoding: .utf8)
        #expect(logText.contains("Update installed successfully."))
    }

    @Test("Install script aborts cleanly without replacing app when parent PID times out or pre-copy fails")
    func installScriptTimeoutAndFailurePreservesOldApp() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("UpdateKit-InstallFail-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let targetApp = root.appendingPathComponent("Linglong.app", isDirectory: true)
        try fm.createDirectory(at: targetApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try Data("intact-old".utf8).write(to: targetApp.appendingPathComponent("Contents/marker.txt"))

        let newApp = root.appendingPathComponent("new/Linglong.app", isDirectory: true)
        try fm.createDirectory(at: newApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try Data("new-version".utf8).write(to: newApp.appendingPathComponent("Contents/marker.txt"))

        let scriptURL = root.appendingPathComponent("install.sh")
        try UpdateInstallScriptBuilder.writeScript(to: scriptURL)
        let logURL = root.appendingPathComponent("Logs/update.log")

        // 1. Timeout when parent PID stays alive past waitTimeoutSeconds
        let longDummy = Process()
        longDummy.executableURL = URL(fileURLWithPath: "/bin/sleep")
        longDummy.arguments = ["15"]
        try longDummy.run()
        defer {
            if longDummy.isRunning {
                longDummy.terminate()
                longDummy.waitUntilExit()
            }
        }

        let timeoutArgs = UpdateInstallScriptBuilder.Arguments(
            parentPID: longDummy.processIdentifier,
            targetAppPath: targetApp.path,
            newAppPath: newApp.path,
            stagingDirectoryPath: root.appendingPathComponent("new").path,
            logFilePath: logURL.path,
            relaunchAfterInstall: false,
            waitTimeoutSeconds: 1
        )
        let runner1 = Process()
        runner1.executableURL = URL(fileURLWithPath: "/bin/bash")
        runner1.arguments = [scriptURL.path] + timeoutArgs.processArguments
        runner1.standardInput = FileHandle.nullDevice
        runner1.standardOutput = FileHandle.nullDevice
        runner1.standardError = FileHandle.nullDevice
        try runner1.run()
        runner1.waitUntilExit()

        #expect(runner1.terminationStatus != 0)
        #expect(try String(contentsOf: targetApp.appendingPathComponent("Contents/marker.txt"), encoding: .utf8) == "intact-old")

        // 2. Pre-copy failure (missing new app) leaves old app intact
        let deadDummy = Process()
        deadDummy.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try deadDummy.run()
        deadDummy.waitUntilExit()

        let missingNewArgs = UpdateInstallScriptBuilder.Arguments(
            parentPID: deadDummy.processIdentifier,
            targetAppPath: targetApp.path,
            newAppPath: root.appendingPathComponent("does-not-exist.app").path,
            stagingDirectoryPath: "",
            logFilePath: logURL.path,
            relaunchAfterInstall: false,
            waitTimeoutSeconds: 2
        )
        let runner2 = Process()
        runner2.executableURL = URL(fileURLWithPath: "/bin/bash")
        runner2.arguments = [scriptURL.path] + missingNewArgs.processArguments
        runner2.standardInput = FileHandle.nullDevice
        runner2.standardOutput = FileHandle.nullDevice
        runner2.standardError = FileHandle.nullDevice
        try runner2.run()
        runner2.waitUntilExit()

        #expect(runner2.terminationStatus != 0)
        #expect(try String(contentsOf: targetApp.appendingPathComponent("Contents/marker.txt"), encoding: .utf8) == "intact-old")
    }

    @Test("UpdateStaging enforces 0700 permissions, cleans stale directories, and detects read-only/unwritable locations")
    func stagingPermissionsAndLocationChecks() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("UpdateKit-Staging-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let updatesRoot = root.appendingPathComponent("Updates", isDirectory: true)
        let staleDir = try UpdateStaging.createStagingDirectory(under: updatesRoot)
        let activeDir = try UpdateStaging.createStagingDirectory(under: updatesRoot)

        let attrs = try fm.attributesOfItem(atPath: activeDir.path)
        let posix = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(posix == 0o700)

        UpdateStaging.cleanupStaleDirectories(under: updatesRoot, keeping: activeDir)
        #expect(!fm.fileExists(atPath: staleDir.path))
        #expect(fm.fileExists(atPath: activeDir.path))

        // AppTranslocation path detected as readOnlyLocation
        let translocated = URL(fileURLWithPath: "/private/var/folders/xx/AppTranslocation/ABC/d/Linglong.app")
        #expect(UpdateStaging.checkInstallLocation(appURL: translocated) == .readOnlyLocation)

        // Writable location check
        let writableApp = root.appendingPathComponent("Writable/Linglong.app", isDirectory: true)
        try fm.createDirectory(at: writableApp, withIntermediateDirectories: true)
        #expect(UpdateStaging.checkInstallLocation(appURL: writableApp) == .writable)

        // Non-writable parent directory check
        let lockedParent = root.appendingPathComponent("Locked", isDirectory: true)
        let lockedApp = lockedParent.appendingPathComponent("Linglong.app", isDirectory: true)
        try fm.createDirectory(at: lockedApp, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: lockedParent.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedParent.path) }

        if case .notWritable = UpdateStaging.checkInstallLocation(appURL: lockedApp) {
            // Expected
        } else {
            Issue.record("Expected .notWritable for 0555 parent directory")
        }
    }
}
