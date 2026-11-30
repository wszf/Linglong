import Foundation
import Observation
import Domain

/// Persistent application settings backed by UserDefaults (introduced in D3; extended in D4/D5/D9).
@MainActor
@Observable
final class AppSettingsStore {
    private enum Keys {
        static let defaultFallbackEncoding = "MacArchiver.settings.defaultFallbackEncoding"
        static let defaultDestinationPreference = "MacArchiver.settings.defaultDestinationPreference"
        static let defaultRootFolderPolicy = "MacArchiver.settings.defaultRootFolderPolicy"
        static let revealInFinderWhenDone = "MacArchiver.settings.revealInFinderWhenDone"
        static let moveArchiveToTrashAfterExtract = "MacArchiver.settings.moveArchiveToTrashAfterExtract"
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

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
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
    }
}
