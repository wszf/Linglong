import Foundation
import Testing
@testable import Domain

@Suite("Quick Extract Domain Policy Tests")
struct QuickExtractPolicyTests {
    @Test("ArchiveOpenAction exposes display names, identifiable IDs, and Codable round-trip")
    func archiveOpenActionMetadata() throws {
        #expect(ArchiveOpenAction.allCases == [.extract, .browse])
        #expect(ArchiveOpenAction.extract.id == "extract")
        #expect(ArchiveOpenAction.browse.id == "browse")
        #expect(ArchiveOpenAction.extract.displayName == "直接解压")
        #expect(ArchiveOpenAction.browse.displayName == "打开浏览窗口")

        for action in ArchiveOpenAction.allCases {
            let encoded = try JSONEncoder().encode(action)
            let decoded = try JSONDecoder().decode(ArchiveOpenAction.self, from: encoded)
            #expect(decoded == action)
        }
    }

    @Test("OpenRoutingPolicy resolves all four combinations of action and Option key state")
    func openRoutingPolicyMatrix() {
        #expect(OpenRoutingPolicy.resolve(action: .extract, optionKeyHeld: false) == .extract)
        #expect(OpenRoutingPolicy.resolve(action: .extract, optionKeyHeld: true) == .browse)
        #expect(OpenRoutingPolicy.resolve(action: .browse, optionKeyHeld: false) == .browse)
        #expect(OpenRoutingPolicy.resolve(action: .browse, optionKeyHeld: true) == .extract)
    }

    @Test("QuickExtractQuitPolicy requires all safety conditions including no miniaturized windows, unhidden app, and no active background work")
    func quitPolicyAllBranches() {
        // Base positive case
        #expect(QuickExtractQuitPolicy.shouldQuit(
            enabled: true,
            launchedByOpenEvent: true,
            otherVisibleWindowCount: 0,
            pendingJobs: 0
        ) == true)

        // Base negative cases
        #expect(QuickExtractQuitPolicy.shouldQuit(
            enabled: false,
            launchedByOpenEvent: true,
            otherVisibleWindowCount: 0,
            pendingJobs: 0
        ) == false)

        #expect(QuickExtractQuitPolicy.shouldQuit(
            enabled: true,
            launchedByOpenEvent: false,
            otherVisibleWindowCount: 0,
            pendingJobs: 0
        ) == false)

        #expect(QuickExtractQuitPolicy.shouldQuit(
            enabled: true,
            launchedByOpenEvent: true,
            otherVisibleWindowCount: 1,
            pendingJobs: 0
        ) == false)

        #expect(QuickExtractQuitPolicy.shouldQuit(
            enabled: true,
            launchedByOpenEvent: true,
            otherVisibleWindowCount: 0,
            pendingJobs: 1
        ) == false)

        // Extended safety branches (miniaturized windows, hidden app, active background work)
        #expect(QuickExtractQuitPolicy.shouldQuit(
            enabled: true,
            launchedByOpenEvent: true,
            otherVisibleWindowCount: 0,
            pendingJobs: 0,
            miniaturizedWindowCount: 1,
            isApplicationHidden: false,
            hasActiveBackgroundWork: false
        ) == false)

        #expect(QuickExtractQuitPolicy.shouldQuit(
            enabled: true,
            launchedByOpenEvent: true,
            otherVisibleWindowCount: 0,
            pendingJobs: 0,
            miniaturizedWindowCount: 0,
            isApplicationHidden: true,
            hasActiveBackgroundWork: false
        ) == false)

        #expect(QuickExtractQuitPolicy.shouldQuit(
            enabled: true,
            launchedByOpenEvent: true,
            otherVisibleWindowCount: 0,
            pendingJobs: 0,
            miniaturizedWindowCount: 0,
            isApplicationHidden: false,
            hasActiveBackgroundWork: true
        ) == false)

        #expect(QuickExtractQuitPolicy.shouldQuit(
            enabled: true,
            launchedByOpenEvent: true,
            otherVisibleWindowCount: 0,
            pendingJobs: 0,
            miniaturizedWindowCount: 0,
            isApplicationHidden: false,
            hasActiveBackgroundWork: false
        ) == true)
    }

    @Test("CollisionNamer formats files with and without extensions, dotfiles, multi-segment names, and both styles")
    func collisionNamerFiles() {
        #expect(CollisionNaming.parenthesized.startingIndex == 1)
        #expect(CollisionNaming.spaceIndex.startingIndex == 2)

        // With extension
        #expect(CollisionNamer.candidateName(filename: "a.zip", index: 1, style: .parenthesized) == "a (1).zip")
        #expect(CollisionNamer.candidateName(filename: "a.zip", index: 2, style: .spaceIndex) == "a 2.zip")
        #expect(CollisionNamer.candidateName(filename: "file.txt", index: 3, style: .spaceIndex) == "file 3.txt")
        #expect(CollisionNamer.candidateName(filename: "file.txt", index: 10, style: .spaceIndex) == "file 10.txt")
        #expect(CollisionNamer.candidateName(filename: "file.txt", index: 10, style: .parenthesized) == "file (10).txt")

        // Without extension
        #expect(CollisionNamer.candidateName(filename: "README", index: 1, style: .parenthesized) == "README (1)")
        #expect(CollisionNamer.candidateName(filename: "README", index: 2, style: .spaceIndex) == "README 2")
        #expect(CollisionNamer.candidateName(filename: "a", index: 3, style: .spaceIndex) == "a 3")

        // Dot-prefixed files
        #expect(CollisionNamer.candidateName(filename: ".gitignore", index: 1, style: .parenthesized) == ".gitignore (1)")
        #expect(CollisionNamer.candidateName(filename: ".gitignore", index: 2, style: .spaceIndex) == ".gitignore 2")
        #expect(CollisionNamer.candidateName(filename: ".env.local", index: 1, style: .parenthesized) == ".env (1).local")
        #expect(CollisionNamer.candidateName(filename: ".env.local", index: 2, style: .spaceIndex) == ".env 2.local")

        // Multi-segment extension follows existing pathExtension behavior
        #expect(CollisionNamer.candidateName(filename: "archive.tar.gz", index: 1, style: .parenthesized) == "archive.tar (1).gz")
        #expect(CollisionNamer.candidateName(filename: "archive.tar.gz", index: 2, style: .spaceIndex) == "archive.tar 2.gz")

        // Trailing dot
        #expect(CollisionNamer.candidateName(filename: "foo.", index: 2, style: .spaceIndex) == "foo. 2")
    }

    @Test("CollisionNamer appends suffix to dotted directories while preserving macOS package extensions")
    func collisionNamerDirectories() {
        #expect(CollisionNamer.candidateName(filename: "MyFolder", index: 2, style: .spaceIndex, isDirectory: true) == "MyFolder 2")
        #expect(CollisionNamer.candidateName(filename: "MyFolder", index: 1, style: .parenthesized, isDirectory: true) == "MyFolder (1)")

        // Dotted versioned directories must NOT split on the dot!
        #expect(CollisionNamer.candidateName(filename: "release-1.2", index: 2, style: .spaceIndex, isDirectory: true) == "release-1.2 2")
        #expect(CollisionNamer.candidateName(filename: "release-1.2", index: 1, style: .parenthesized, isDirectory: true) == "release-1.2 (1)")
        #expect(CollisionNamer.candidateName(filename: "app-1.0", index: 2, style: .spaceIndex, isDirectory: true) == "app-1.0 2")
        #expect(CollisionNamer.candidateName(filename: "v1.0.beta", index: 3, style: .spaceIndex, isDirectory: true) == "v1.0.beta 3")
        #expect(CollisionNamer.candidateName(filename: ".hidden", index: 2, style: .spaceIndex, isDirectory: true) == ".hidden 2")

        // macOS bundle directories keep their package extension intact
        #expect(CollisionNamer.candidateName(filename: "Demo.app", index: 2, style: .spaceIndex, isDirectory: true) == "Demo 2.app")
        #expect(CollisionNamer.candidateName(filename: "Demo.app", index: 1, style: .parenthesized, isDirectory: true) == "Demo (1).app")
        #expect(CollisionNamer.candidateName(filename: "Project.xcodeproj", index: 2, style: .spaceIndex, isDirectory: true) == "Project 2.xcodeproj")
    }

    @Test("SmartExtractPlanner with whenMultipleTopLevel covers single dir, single file, __MACOSX, multi top-level, and case-insensitive match")
    func smartExtractPlannerSingleRootMatrix() {
        #expect(SmartExtractPlanner.shouldCreateRootFolder(
            topLevelItems: [StagedTopLevelItem(name: "Folder", isDirectory: true)],
            policy: .whenMultipleTopLevel,
            archiveStem: "Pack",
            isSelectedExtraction: false
        ) == false)

        #expect(SmartExtractPlanner.shouldCreateRootFolder(
            topLevelItems: [StagedTopLevelItem(name: "report.pdf", isDirectory: false)],
            policy: .whenMultipleTopLevel,
            archiveStem: "Pack",
            isSelectedExtraction: false
        ) == false)

        #expect(SmartExtractPlanner.shouldCreateRootFolder(
            topLevelItems: [
                StagedTopLevelItem(name: "Folder", isDirectory: true),
                StagedTopLevelItem(name: "__MACOSX", isDirectory: true),
                StagedTopLevelItem(name: ".DS_Store", isDirectory: false),
            ],
            policy: .whenMultipleTopLevel,
            archiveStem: "Pack",
            isSelectedExtraction: false
        ) == false)

        #expect(SmartExtractPlanner.shouldCreateRootFolder(
            topLevelItems: [
                StagedTopLevelItem(name: "FolderA", isDirectory: true),
                StagedTopLevelItem(name: "readme.txt", isDirectory: false),
            ],
            policy: .whenMultipleTopLevel,
            archiveStem: "Pack",
            isSelectedExtraction: false
        ) == true)

        // Case-insensitive same-name avoids double wrapping even under .always
        #expect(SmartExtractPlanner.shouldCreateRootFolder(
            topLevelItems: [StagedTopLevelItem(name: "release", isDirectory: true)],
            policy: .always,
            archiveStem: "Release",
            isSelectedExtraction: false
        ) == false)
    }

    @Test("ExternalURLQueue preserves per-batch optionKeyHeld metadata across cold-start buffering and warm-start dispatch")
    @MainActor
    func externalURLQueuePreservesOptionKeyMetadata() {
        let queue = ExternalURLQueue()
        let url1 = URL(fileURLWithPath: "/tmp/one.zip")
        let url2 = URL(fileURLWithPath: "/tmp/two.zip")
        let url3 = URL(fileURLWithPath: "/tmp/three.zip")

        queue.enqueue([url1], optionKeyHeld: true)
        queue.enqueue([url2], optionKeyHeld: false)
        #expect(queue.hasPendingURLs)

        var dispatched: [ExternalOpenBatch] = []
        let pending = queue.installBatchHandler { batch in
            dispatched.append(batch)
        }

        #expect(pending == [
            ExternalOpenBatch(urls: [url1], optionKeyHeld: true),
            ExternalOpenBatch(urls: [url2], optionKeyHeld: false),
        ])
        #expect(!queue.hasPendingURLs)
        #expect(dispatched.isEmpty)

        // Warm-start events dispatch immediately with their own optionKeyHeld flag
        queue.enqueue([url3], optionKeyHeld: true)
        #expect(dispatched == [ExternalOpenBatch(urls: [url3], optionKeyHeld: true)])
    }

    @Test("QuickExtractDestinationPolicy always targets archive parent directory, ignoring default preference and lastUsedDirectory")
    func quickExtractDestinationPolicyIgnoresBrowserSettings() {
        let archiveDir = URL(fileURLWithPath: "/Users/test/Projects/MyFolder", isDirectory: true)
        let archiveURL = archiveDir.appendingPathComponent("bundle.zip")
        let lastUsedDir = URL(fileURLWithPath: "/Users/test/SomeOtherPlace", isDirectory: true)
        let downloadsDir = URL(fileURLWithPath: "/Users/test/Downloads", isDirectory: true)

        // Even when userDefaultPreference is .lastUsedDirectory or .askEveryTime and lastUsedDir is writable,
        // Quick Extract MUST resolve to archiveDir.
        for pref in ExtractDestinationPreference.allCases {
            let resolved = QuickExtractDestinationPolicy.resolveDestination(
                archiveURL: archiveURL,
                userDefaultPreference: pref,
                lastUsedDirectoryURL: lastUsedDir,
                downloadsDirectoryURL: downloadsDir,
                isWritableDirectory: { _ in true }
            )
            #expect(resolved.url == archiveDir)
            #expect(!resolved.requiresUserPrompt)
            #expect(!resolved.didFallbackFromUnwritableSource)
        }

        // When archiveDir is unwritable, fall back ONLY to Downloads (NEVER to stale lastUsedDir)
        let fallback = QuickExtractDestinationPolicy.resolveDestination(
            archiveURL: archiveURL,
            userDefaultPreference: .lastUsedDirectory,
            lastUsedDirectoryURL: lastUsedDir,
            downloadsDirectoryURL: downloadsDir,
            isWritableDirectory: { $0 == lastUsedDir || $0 == downloadsDir }
        )
        #expect(fallback.url == downloadsDir)
        #expect(fallback.didFallbackFromUnwritableSource)
        #expect(!fallback.requiresUserPrompt)

        // When both archiveDir and Downloads are unwritable, require user prompt (still ignore lastUsedDir)
        let bothUnwritable = QuickExtractDestinationPolicy.resolveDestination(
            archiveURL: archiveURL,
            userDefaultPreference: .lastUsedDirectory,
            lastUsedDirectoryURL: lastUsedDir,
            downloadsDirectoryURL: downloadsDir,
            isWritableDirectory: { $0 == lastUsedDir }
        )
        #expect(bothUnwritable.didFallbackFromUnwritableSource)
        #expect(bothUnwritable.requiresUserPrompt)
    }
}
