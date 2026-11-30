import Foundation
import Testing
@testable import ArchiveKit
@testable import EngineHost
@testable import Domain

private final class PromptCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0
    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return _count
    }
    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        _count += 1
        return _count
    }
}

/// Simulates a denied / unavailable Keychain (e.g. errSecMissingEntitlement or user denial after ad-hoc rebuild).
private final class FailingPasswordStore: PasswordStore, @unchecked Sendable {
    func retrievePassword(forFingerprint fingerprint: String) -> String? { nil }
    func savePassword(_ password: String, forFingerprint fingerprint: String, archiveLabel: String) {}
    func deletePassword(forFingerprint fingerprint: String) {}
    func clearAllPasswords() {}
}

@Suite("D9 Keychain Password Store & Fingerprint Tests")
struct PasswordStoreTests {
    @Test("ArchiveFingerprint hashes fileSize + head 64 KiB + tail 64 KiB, independent of path")
    func fingerprintHeadTailAndPathIndependence() throws {
        let dir = try PrivateTempDirectory(prefix: "d9_fp")
        defer { dir.cleanup() }

        // 1. Small file (<= 128 KiB): identical copies at different paths share the exact same fingerprint
        let smallA = dir.fileURL(named: "a.zip")
        let smallB = dir.fileURL(named: "renamed_copy.zip")
        let smallData = Data(repeating: 0xAB, count: 4096)
        try smallData.write(to: smallA)
        try smallData.write(to: smallB)

        let fpA = try #require(ArchiveFingerprint.compute(for: smallA))
        let fpB = try #require(ArchiveFingerprint.compute(for: smallB))
        #expect(fpA == fpB)
        #expect(fpA.count == 64) // SHA256 hex

        // 2. Large file (> 128 KiB, e.g. 200 KiB): middle-only mutation preserves head+tail fingerprint;
        // head/tail/size mutations change it.
        var largeBytes = Data(repeating: 0x11, count: 200_000)
        let large1 = dir.fileURL(named: "large1.bin")
        try largeBytes.write(to: large1)
        let fpLarge1 = try #require(ArchiveFingerprint.compute(for: large1))

        // Mutate middle byte (at 100_000, strictly outside head 64 KiB and tail 64 KiB)
        largeBytes[100_000] = 0x99
        let largeMidMut = dir.fileURL(named: "large_mid.bin")
        try largeBytes.write(to: largeMidMut)
        let fpMidMut = try #require(ArchiveFingerprint.compute(for: largeMidMut))
        #expect(fpLarge1 == fpMidMut)

        // Mutate head byte -> fingerprint MUST change
        var headMut = largeBytes
        headMut[10] = 0x77
        let largeHead = dir.fileURL(named: "large_head.bin")
        try headMut.write(to: largeHead)
        #expect(ArchiveFingerprint.compute(for: largeHead) != fpLarge1)

        // Mutate tail byte -> fingerprint MUST change
        var tailMut = largeBytes
        tailMut[tailMut.count - 10] = 0x55
        let largeTail = dir.fileURL(named: "large_tail.bin")
        try tailMut.write(to: largeTail)
        #expect(ArchiveFingerprint.compute(for: largeTail) != fpLarge1)
    }

    @Test("InMemoryPasswordStore unlocks encrypted archives in BatchExtractCoordinator without prompting, and falls back cleanly on stale password")
    func batchExtractUsesStoredPasswordAndHandlesStalePassword() async throws {
        let engine = try TestFixtures.makeEngine()
        let workDir = try PrivateTempDirectory(prefix: "d9_batch_pw")
        defer { workDir.cleanup() }

        let enc7z = TestFixtures.fixture("encrypted_headers.7z")
        let encZip = TestFixtures.fixture("encrypted_zip_aes.zip")
        let fp7z = try #require(ArchiveFingerprint.compute(for: enc7z))
        let fpZip = try #require(ArchiveFingerprint.compute(for: encZip))

        let store = InMemoryPasswordStore()
        store.savePassword(TestFixtures.samplePassword, forFingerprint: fp7z, archiveLabel: "encrypted_headers.7z")
        store.savePassword("WRONG_OLD_PASSWORD", forFingerprint: fpZip, archiveLabel: "encrypted_zip_aes.zip")

        let outDir = workDir.fileURL(named: "out")
        let prompts = PromptCounter()

        let coordinator = BatchExtractCoordinator(engine: engine, passwordStore: store)
        let summary = await coordinator.runBatch(
            urls: [enc7z, encZip],
            options: BatchExtractOptions(destinationMode: .customDirectory(outDir)),
            passwordProvider: { ctx in
                let n = prompts.increment()
                // enc7z should NEVER prompt (stored password is right); encZip prompts once after stale password fails
                if n > 2 { return nil }
                return TestFixtures.samplePassword
            },
            shouldRememberLastPassword: { true }
        )

        #expect(summary.succeededCount == 2)
        #expect(summary.failedCount == 0)
        // Only encZip should have prompted (1 prompt total, no loop!)
        #expect(prompts.count == 1)
        // Updating saved password overwrites ONLY that single fingerprint record
        #expect(store.retrievePassword(forFingerprint: fpZip) == TestFixtures.samplePassword)
        #expect(store.count == 2)

        // Clearing all passwords wipes the store
        store.clearAllPasswords()
        #expect(store.count == 0)
        #expect(store.retrievePassword(forFingerprint: fp7z) == nil)
    }

    @Test("Failing Keychain store degrades silently to manual password entry without blocking extraction")
    func failingStoreSilentDegradation() async throws {
        let engine = try TestFixtures.makeEngine()
        let workDir = try PrivateTempDirectory(prefix: "d9_degrade")
        defer { workDir.cleanup() }

        let outDir = workDir.fileURL(named: "out")
        let coordinator = BatchExtractCoordinator(engine: engine, passwordStore: FailingPasswordStore())
        let summary = await coordinator.runBatch(
            urls: [TestFixtures.fixture("encrypted_zip_aes.zip")],
            options: BatchExtractOptions(destinationMode: .customDirectory(outDir)),
            passwordProvider: { _ in TestFixtures.samplePassword },
            shouldRememberLastPassword: { true }
        )

        #expect(summary.succeededCount == 1)
        #expect(summary.failedCount == 0)
    }

    @Test("LegacyKeychainPasswordStore migrates items from the pre-rename MacArchiver service name")
    func migratesLegacyKeychainServiceName() {
        let suffix = UUID().uuidString
        let legacyID = "com.wszf.MacArchiver.test.\(suffix)"
        let currentID = "com.wszf.Linglong.test.\(suffix)"
        let fingerprint = "fp-\(suffix)"
        let secret = "migrated-password-\(suffix)"

        let legacyOnly = LegacyKeychainPasswordStore(bundleIdentifier: legacyID, legacyBundleIdentifier: nil)
        legacyOnly.savePassword(secret, forFingerprint: fingerprint, archiveLabel: "legacy.tar.gz")
        // If the login Keychain is unavailable (ad-hoc signing / denied access), skip rather than fail CI.
        guard legacyOnly.retrievePassword(forFingerprint: fingerprint) == secret else {
            return
        }

        let migrated = LegacyKeychainPasswordStore(bundleIdentifier: currentID, legacyBundleIdentifier: legacyID)
        #expect(migrated.retrievePassword(forFingerprint: fingerprint) == secret)
        #expect(migrated.service == "\(currentID).archive-password")

        migrated.clearAllPasswords()
        legacyOnly.clearAllPasswords()
        #expect(migrated.retrievePassword(forFingerprint: fingerprint) == nil)
    }
}
