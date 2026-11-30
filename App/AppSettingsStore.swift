import Foundation
import Observation
import Domain

/// Persistent application settings backed by UserDefaults (introduced in D3; extended in D4/D5/D9).
@MainActor
@Observable
final class AppSettingsStore {
    private enum Keys {
        static let defaultFallbackEncoding = "Linglong.settings.defaultFallbackEncoding"
        static let defaultDestinationPreference = "Linglong.settings.defaultDestinationPreference"
        static let defaultRootFolderPolicy = "Linglong.settings.defaultRootFolderPolicy"
        static let revealInFinderWhenDone = "Linglong.settings.revealInFinderWhenDone"
        static let moveArchiveToTrashAfterExtract = "Linglong.settings.moveArchiveToTrashAfterExtract"
        static let preferReducedMotion = "Linglong.settings.preferReducedMotion"

        static let legacyDefaultFallbackEncoding = "MacArchiver.settings.defaultFallbackEncoding"
        static let legacyDefaultDestinationPreference = "MacArchiver.settings.defaultDestinationPreference"
        static let legacyDefaultRootFolderPolicy = "MacArchiver.settings.defaultRootFolderPolicy"
        static let legacyRevealInFinderWhenDone = "MacArchiver.settings.revealInFinderWhenDone"
        static let legacyMoveArchiveToTrashAfterExtract = "MacArchiver.settings.moveArchiveToTrashAfterExtract"
        static let didMigrateFromMacArchiver = "Linglong.didMigratePreferencesFromMacArchiver"
    }

    private let defaults: UserDefaults

    /// Fallback encoding used when automatic ZIP filename encoding detection confidence is below threshold.
    /// Defaults to GB18030 for Simplified Chinese UI.
    var defaultFallbackEncoding: FilenameEncoding {
        didSet {
            let safe = (defaultFallbackEncoding == .auto) ? .gb18030 : defaultFallbackEncoding
            if safe != defaultFallbackEncoding {
                defaultFallbackEncoding = safe
                return
            }
            defaults.set(safe.rawValue, forKey: Keys.defaultFallbackEncoding)
        }
    }

    var defaultDestinationPreference: ExtractDestinationPreference {
        didSet {
            defaults.set(defaultDestinationPreference.rawValue, forKey: Keys.defaultDestinationPreference)
        }
    }

    var defaultRootFolderPolicy: RootFolderPolicy {
        didSet {
            defaults.set(defaultRootFolderPolicy.rawValue, forKey: Keys.defaultRootFolderPolicy)
        }
    }

    var revealInFinderWhenDone: Bool {
        didSet {
            defaults.set(revealInFinderWhenDone, forKey: Keys.revealInFinderWhenDone)
        }
    }

    var moveArchiveToTrashAfterExtract: Bool {
        didSet {
            defaults.set(moveArchiveToTrashAfterExtract, forKey: Keys.moveArchiveToTrashAfterExtract)
        }
    }

    /// Pure visual preference: when false (default), automatically follows system Accessibility Reduce Motion.
    var preferReducedMotion: Bool {
        didSet {
            defaults.set(preferReducedMotion, forKey: Keys.preferReducedMotion)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        Self.migrateLegacyKeysIfNeeded(in: defaults)
        if let raw = defaults.string(forKey: Keys.defaultFallbackEncoding),
           let parsed = FilenameEncoding(rawValue: raw),
           parsed != .auto {
            self.defaultFallbackEncoding = parsed
        } else {
            self.defaultFallbackEncoding = .gb18030
        }

        if let raw = defaults.string(forKey: Keys.defaultDestinationPreference),
           let parsed = ExtractDestinationPreference(rawValue: raw) {
            self.defaultDestinationPreference = parsed
        } else {
            self.defaultDestinationPreference = .archiveDirectory
        }

        if let raw = defaults.string(forKey: Keys.defaultRootFolderPolicy),
           let parsed = RootFolderPolicy(rawValue: raw) {
            self.defaultRootFolderPolicy = parsed
        } else {
            self.defaultRootFolderPolicy = .whenMultipleTopLevel
        }

        if defaults.object(forKey: Keys.revealInFinderWhenDone) != nil {
            self.revealInFinderWhenDone = defaults.bool(forKey: Keys.revealInFinderWhenDone)
        } else {
            self.revealInFinderWhenDone = true
        }

        self.moveArchiveToTrashAfterExtract = defaults.bool(forKey: Keys.moveArchiveToTrashAfterExtract)
        self.preferReducedMotion = defaults.bool(forKey: Keys.preferReducedMotion)
    }


    /// Copies `MacArchiver.settings.*` values into `Linglong.settings.*` once, then prefers the new keys.
    /// Also imports values from the previous bundle-id defaults domain (`com.wszf.MacArchiver`).
    static func migrateLegacyKeysIfNeeded(in defaults: UserDefaults) {
        guard defaults.bool(forKey: Keys.didMigrateFromMacArchiver) == false else { return }

        let pairs: [(legacy: String, current: String)] = [
            (Keys.legacyDefaultFallbackEncoding, Keys.defaultFallbackEncoding),
            (Keys.legacyDefaultDestinationPreference, Keys.defaultDestinationPreference),
            (Keys.legacyDefaultRootFolderPolicy, Keys.defaultRootFolderPolicy),
            (Keys.legacyRevealInFinderWhenDone, Keys.revealInFinderWhenDone),
            (Keys.legacyMoveArchiveToTrashAfterExtract, Keys.moveArchiveToTrashAfterExtract),
            ("MacArchiver.lastExtractDestinationPath", "Linglong.lastExtractDestinationPath"),
        ]

        let legacyDomain = UserDefaults(suiteName: "com.wszf.MacArchiver")
        for pair in pairs {
            if defaults.object(forKey: pair.current) != nil { continue }
            if let value = defaults.object(forKey: pair.legacy) {
                defaults.set(value, forKey: pair.current)
            } else if let value = legacyDomain?.object(forKey: pair.legacy) {
                defaults.set(value, forKey: pair.current)
            } else if let value = legacyDomain?.object(forKey: pair.current) {
                defaults.set(value, forKey: pair.current)
            }
        }
        defaults.set(true, forKey: Keys.didMigrateFromMacArchiver)
    }
}
