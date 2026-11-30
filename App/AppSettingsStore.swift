import Foundation
import Observation
import Domain

/// Persistent application settings backed by UserDefaults (introduced in D3; extended in D4/D5/D9).
@MainActor
@Observable
final class AppSettingsStore {
    private enum Keys {
        static let defaultFallbackEncoding = "MacArchiver.settings.defaultFallbackEncoding"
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

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let raw = defaults.string(forKey: Keys.defaultFallbackEncoding),
           let parsed = FilenameEncoding(rawValue: raw),
           parsed != .auto {
            self.defaultFallbackEncoding = parsed
        } else {
            self.defaultFallbackEncoding = .gb18030
        }
    }
}
