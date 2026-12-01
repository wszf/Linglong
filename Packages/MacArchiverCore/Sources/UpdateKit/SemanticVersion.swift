import Foundation

/// Semantic version parser and comparator supporting optional `v`/`V` prefix,
/// 2-segment versions (zero-padded to patch 0), SemVer 2.0 prerelease identifiers,
/// and ignored `+build` metadata.
public struct SemanticVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public enum PrereleaseIdentifier: Comparable, Hashable, Sendable, CustomStringConvertible {
        case numeric(UInt64)
        case alphanumeric(String)

        public var description: String {
            switch self {
            case .numeric(let value):
                return String(value)
            case .alphanumeric(let text):
                return text
            }
        }

        public static func < (lhs: PrereleaseIdentifier, rhs: PrereleaseIdentifier) -> Bool {
            switch (lhs, rhs) {
            case (.numeric(let a), .numeric(let b)):
                return a < b
            case (.numeric, .alphanumeric):
                // SemVer 2.0: numeric identifiers always have lower precedence than non-numeric.
                return true
            case (.alphanumeric, .numeric):
                return false
            case (.alphanumeric(let a), .alphanumeric(let b)):
                return a.utf8.lexicographicallyPrecedes(b.utf8)
            }
        }
    }

    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: [PrereleaseIdentifier]

    public var isPrerelease: Bool {
        !prerelease.isEmpty
    }

    public var description: String {
        let core = "\(major).\(minor).\(patch)"
        if prerelease.isEmpty {
            return core
        }
        return "\(core)-\(prerelease.map(\.description).joined(separator: "."))"
    }

    public init(major: Int, minor: Int, patch: Int, prerelease: [PrereleaseIdentifier] = []) {
        self.major = max(0, major)
        self.minor = max(0, minor)
        self.patch = max(0, patch)
        self.prerelease = prerelease
    }

    public init(operatingSystemVersion: OperatingSystemVersion) {
        self.init(
            major: operatingSystemVersion.majorVersion,
            minor: operatingSystemVersion.minorVersion,
            patch: operatingSystemVersion.patchVersion
        )
    }

    public init?(_ raw: String) {
        guard !raw.isEmpty else { return nil }
        // Reject leading/trailing whitespace or control characters.
        if raw.first?.isWhitespace == true || raw.last?.isWhitespace == true {
            return nil
        }

        var working = raw[...]
        if working.first == "v" || working.first == "V" {
            working = working.dropFirst()
        }
        guard !working.isEmpty else { return nil }

        // Strip +build metadata first so hyphens inside build metadata (e.g. 1.2.3+build-1)
        // are never misinterpreted as prerelease identifiers.
        let withoutBuild: Substring
        if let plusIndex = working.firstIndex(of: "+") {
            let buildPart = working[working.index(after: plusIndex)...]
            guard !buildPart.isEmpty else { return nil }
            let buildSegments = buildPart.split(separator: ".", omittingEmptySubsequences: false)
            for seg in buildSegments {
                guard !seg.isEmpty, Self.isValidIdentifierChars(seg) else { return nil }
            }
            withoutBuild = working[..<plusIndex]
        } else {
            withoutBuild = working
        }

        guard !withoutBuild.isEmpty else { return nil }

        // Split core version and optional prerelease part at first '-'.
        let corePart: Substring
        let prereleasePart: Substring?
        if let hyphenIndex = withoutBuild.firstIndex(of: "-") {
            corePart = withoutBuild[..<hyphenIndex]
            prereleasePart = withoutBuild[withoutBuild.index(after: hyphenIndex)...]
        } else {
            corePart = withoutBuild
            prereleasePart = nil
        }

        let coreSegments = corePart.split(separator: ".", omittingEmptySubsequences: false)
        guard coreSegments.count == 2 || coreSegments.count == 3 else { return nil }

        var numbers: [Int] = []
        numbers.reserveCapacity(3)
        for seg in coreSegments {
            guard !seg.isEmpty, seg.allSatisfy({ $0.isASCII && $0.isNumber }) else {
                return nil
            }
            guard let parsed = Int(seg), parsed >= 0 else {
                return nil
            }
            numbers.append(parsed)
        }

        let parsedMajor = numbers[0]
        let parsedMinor = numbers[1]
        let parsedPatch = numbers.count == 3 ? numbers[2] : 0

        var parsedPrerelease: [PrereleaseIdentifier] = []
        if let prereleasePart {
            guard !prereleasePart.isEmpty else { return nil }
            let identifiers = prereleasePart.split(separator: ".", omittingEmptySubsequences: false)
            for id in identifiers {
                guard !id.isEmpty, Self.isValidIdentifierChars(id) else {
                    return nil
                }
                if id.allSatisfy({ $0.isASCII && $0.isNumber }) {
                    // Reject integer overflow for numeric prerelease identifiers.
                    guard let num = UInt64(id) else { return nil }
                    parsedPrerelease.append(.numeric(num))
                } else {
                    parsedPrerelease.append(.alphanumeric(String(id)))
                }
            }
        }

        self.major = parsedMajor
        self.minor = parsedMinor
        self.patch = parsedPatch
        self.prerelease = parsedPrerelease
    }

    private static func isValidIdentifierChars(_ slice: Substring) -> Bool {
        slice.allSatisfy { ch in
            guard let ascii = ch.asciiValue else { return false }
            return (ascii >= 48 && ascii <= 57)   // 0-9
                || (ascii >= 65 && ascii <= 90)   // A-Z
                || (ascii >= 97 && ascii <= 122)  // a-z
                || ascii == 45                     // -
        }
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        // Prerelease versions have lower precedence than a normal version.
        if lhs.prerelease.isEmpty && rhs.prerelease.isEmpty { return false }
        if lhs.prerelease.isEmpty { return false }
        if rhs.prerelease.isEmpty { return true }

        let count = min(lhs.prerelease.count, rhs.prerelease.count)
        for index in 0..<count {
            if lhs.prerelease[index] != rhs.prerelease[index] {
                return lhs.prerelease[index] < rhs.prerelease[index]
            }
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }
}
