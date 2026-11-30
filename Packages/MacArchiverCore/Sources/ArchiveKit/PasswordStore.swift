import Foundation
import Security
import CryptoKit
import Domain

/// Computes a fast, path-independent fingerprint for an archive file (D9):
/// `SHA256(UInt64_LE(fileSize) || head(64 KiB) || tail(64 KiB))`.
/// For files ≤ 128 KiB this hashes the entire file content; for multi-GB files it reads at most 128 KiB.
public enum ArchiveFingerprint {
    public static let sampleByteCount: Int = 64 * 1024

    public static func compute(for url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer { try? handle.close() }

        guard let fileSize = try? handle.seekToEnd() else {
            return nil
        }

        var hasher = SHA256()
        var sizeLE = fileSize.littleEndian
        withUnsafeBytes(of: &sizeLE) { hasher.update(bufferPointer: $0) }

        if fileSize == 0 {
            return digestHex(hasher.finalize())
        }

        guard (try? handle.seek(toOffset: 0)) != nil else {
            return nil
        }

        let headLimit = UInt64(sampleByteCount)
        let doubleLimit = headLimit * 2

        if fileSize <= doubleLimit {
            // File ≤ 128 KiB -> hash full content
            guard let fullData = try? handle.read(upToCount: Int(fileSize)) else {
                return nil
            }
            hasher.update(data: fullData)
        } else {
            // File > 128 KiB -> hash first 64 KiB + last 64 KiB
            guard let headData = try? handle.read(upToCount: sampleByteCount) else {
                return nil
            }
            hasher.update(data: headData)

            let tailOffset = fileSize - headLimit
            guard (try? handle.seek(toOffset: tailOffset)) != nil,
                  let tailData = try? handle.read(upToCount: sampleByteCount) else {
                return nil
            }
            hasher.update(data: tailData)
        }

        return digestHex(hasher.finalize())
    }

    private static func digestHex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

/// Injectable password persistence store (D9).
/// All methods degrade silently on storage errors so authentication can never block archive opening.
public protocol PasswordStore: Sendable {
    func retrievePassword(forFingerprint fingerprint: String) -> String?
    func savePassword(_ password: String, forFingerprint fingerprint: String, archiveLabel: String)
    func deletePassword(forFingerprint fingerprint: String)
    func clearAllPasswords()
}

/// Traditional macOS Keychain password store compatible with ad-hoc signing (`CODE_SIGN_IDENTITY="-"`).
/// Intentionally does NOT set `kSecUseDataProtectionKeychain` (which requires Team ID / keychain-access-groups).
/// Silently degrades on any Keychain error (`errSecMissingEntitlement`, user denial, CDHash mismatch, etc.)
/// and NEVER logs password values.
public final class LegacyKeychainPasswordStore: PasswordStore, @unchecked Sendable {
    public static let currentBundleIdentifier = "com.wszf.Linglong"
    public static let legacyBundleIdentifier = "com.wszf.MacArchiver"

    public let service: String
    public let legacyService: String?

    public init(
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        legacyBundleIdentifier: String? = LegacyKeychainPasswordStore.legacyBundleIdentifier
    ) {
        let baseID = (bundleIdentifier?.isEmpty == false) ? bundleIdentifier! : Self.currentBundleIdentifier
        self.service = "\(baseID).archive-password"
        if let legacy = legacyBundleIdentifier, !legacy.isEmpty, legacy != baseID {
            self.legacyService = "\(legacy).archive-password"
        } else {
            self.legacyService = nil
        }
        migrateLegacyItemsIfNeeded()
    }

    public func retrievePassword(forFingerprint fingerprint: String) -> String? {
        if let password = copyPassword(service: service, fingerprint: fingerprint) {
            return password
        }
        guard let legacyService,
              let password = copyPassword(service: legacyService, fingerprint: fingerprint) else {
            return nil
        }
        // Promote the legacy record into the current service so subsequent reads hit the new name.
        savePassword(password, forFingerprint: fingerprint, archiveLabel: fingerprint)
        return password
    }

    public func savePassword(_ password: String, forFingerprint fingerprint: String, archiveLabel: String) {
        guard !password.isEmpty, let secretData = password.data(using: .utf8) else { return }

        let baseQuery: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: fingerprint,
        ]

        var addQuery = baseQuery
        addQuery[kSecValueData] = secretData
        addQuery[kSecAttrLabel] = "玲珑: \(archiveLabel)"

        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecDuplicateItem {
            let attrsToUpdate: [CFString: Any] = [
                kSecValueData: secretData,
                kSecAttrLabel: "玲珑: \(archiveLabel)",
            ]
            _ = SecItemUpdate(baseQuery as CFDictionary, attrsToUpdate as CFDictionary)
        }
        // Any other error (errSecMissingEntitlement, errSecAuthFailed, etc.) is silently ignored (graceful fallback).
    }

    public func deletePassword(forFingerprint fingerprint: String) {
        deletePassword(service: service, fingerprint: fingerprint)
        if let legacyService {
            deletePassword(service: legacyService, fingerprint: fingerprint)
        }
    }

    public func clearAllPasswords() {
        deleteAll(in: service)
        if let legacyService {
            deleteAll(in: legacyService)
        }
    }

    /// Copies generic-password items from the pre-rename service (`com.wszf.MacArchiver.archive-password`)
    /// into the current service. Existing current-service records are left untouched. Failures are silent.
    private func migrateLegacyItemsIfNeeded() {
        guard let legacyService else { return }
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: legacyService,
            kSecReturnAttributes: true,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitAll,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let items = result as? [[CFString: Any]] else { return }
        for item in items {
            guard let account = item[kSecAttrAccount] as? String,
                  let data = item[kSecValueData] as? Data,
                  let password = String(data: data, encoding: .utf8),
                  !account.isEmpty, !password.isEmpty else { continue }
            if copyPassword(service: service, fingerprint: account) == nil {
                let label = (item[kSecAttrLabel] as? String) ?? account
                savePassword(password, forFingerprint: account, archiveLabel: label)
            }
        }
    }

    private func copyPassword(service: String, fingerprint: String) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: fingerprint,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let password = String(data: data, encoding: .utf8),
              !password.isEmpty else {
            return nil
        }
        return password
    }

    private func deletePassword(service: String, fingerprint: String) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: fingerprint,
        ]
        _ = SecItemDelete(query as CFDictionary)
    }

    private func deleteAll(in service: String) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
        ]
        _ = SecItemDelete(query as CFDictionary)
    }
}

/// Thread-safe in-memory fake password store for unit tests (never touches the user's real login Keychain).
public final class InMemoryPasswordStore: PasswordStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: (password: String, label: String)] = [:]

    public init() {}

    public func retrievePassword(forFingerprint fingerprint: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[fingerprint]?.password
    }

    public func savePassword(_ password: String, forFingerprint fingerprint: String, archiveLabel: String) {
        lock.lock()
        defer { lock.unlock() }
        storage[fingerprint] = (password, archiveLabel)
    }

    public func deletePassword(forFingerprint fingerprint: String) {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: fingerprint)
    }

    public func clearAllPasswords() {
        lock.lock()
        defer { lock.unlock() }
        storage.removeAll()
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage.count
    }
}
