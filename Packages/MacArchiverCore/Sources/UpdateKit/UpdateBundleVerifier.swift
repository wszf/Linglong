import Foundation
import Darwin
import Security

/// Code signing metadata extracted via Security.framework.
public struct CodeSignatureInfo: Sendable, Equatable {
    public let teamIdentifier: String?
    public let isAdHoc: Bool

    public init(teamIdentifier: String?, isAdHoc: Bool) {
        self.teamIdentifier = teamIdentifier
        self.isAdHoc = isAdHoc
    }
}

/// Verification rules applied to an extracted `.app` update bundle.
public struct UpdateBundleVerificationPolicy: Sendable, Equatable {
    public let expectedBundleIdentifier: String
    public let expectedVersion: SemanticVersion
    public let currentOSVersion: SemanticVersion
    public let expectedTeamIdentifier: String?
    public let expectedAppName: String
    public let requiredHelperRelativePath: String?
    public let requireArm64Helper: Bool

    public init(
        expectedBundleIdentifier: String,
        expectedVersion: SemanticVersion,
        currentOSVersion: SemanticVersion = SemanticVersion(operatingSystemVersion: ProcessInfo.processInfo.operatingSystemVersion),
        expectedTeamIdentifier: String? = nil,
        expectedAppName: String = "Linglong.app",
        requiredHelperRelativePath: String? = "Contents/Helpers/7zz",
        requireArm64Helper: Bool = (UpdateCandidate.currentArchitecture == "arm64")
    ) {
        self.expectedBundleIdentifier = expectedBundleIdentifier
        self.expectedVersion = expectedVersion
        self.currentOSVersion = currentOSVersion
        self.expectedTeamIdentifier = expectedTeamIdentifier
        self.expectedAppName = expectedAppName
        self.requiredHelperRelativePath = requiredHelperRelativePath
        self.requireArm64Helper = requireArm64Helper
    }
}

/// Validates extracted archive structure, symlinks, Info.plist metadata, helper binary,
/// and Security.framework code signature integrity.
public enum UpdateBundleVerifier {
    private static let ignoredTopLevelNames: Set<String> = ["__MACOSX", ".DS_Store"]

    /// Runs full verification (structure + metadata + helper + code signature) on an extracted directory.
    /// Returns the verified `.app` URL inside `extractRoot`.
    public static func verifyExtractedBundle(
        at extractRoot: URL,
        policy: UpdateBundleVerificationPolicy
    ) throws -> URL {
        let appURL = try inspectExtractedDirectory(at: extractRoot, expectedAppName: policy.expectedAppName)
        try verifyBundleMetadata(at: appURL, policy: policy)
        _ = try verifyCodeSignature(
            at: appURL,
            helperRelativePath: policy.requiredHelperRelativePath,
            expectedTeamIdentifier: policy.expectedTeamIdentifier
        )
        return appURL
    }

    /// Verifies that `extractRoot` contains (ignoring `__MACOSX` and `.DS_Store`) exactly one
    /// real `.app` directory matching `expectedAppName`, and that no symlink inside escapes the bundle.
    public static func inspectExtractedDirectory(
        at extractRoot: URL,
        expectedAppName: String = "Linglong.app"
    ) throws -> URL {
        let fm = FileManager.default
        let rawEntries: [URL]
        do {
            rawEntries = try fm.contentsOfDirectory(
                at: extractRoot,
                includingPropertiesForKeys: nil,
                options: []
            )
        } catch {
            throw UpdateError.invalidBundle("无法读取解压目录：\(error.localizedDescription)")
        }

        let significantEntries = rawEntries.filter { !ignoredTopLevelNames.contains($0.lastPathComponent) }
        guard significantEntries.count == 1 else {
            throw UpdateError.invalidBundle("解压结果应恰好包含一个应用包，实际包含 \(significantEntries.count) 项")
        }

        let appURL = significantEntries[0]
        guard appURL.lastPathComponent == expectedAppName else {
            throw UpdateError.invalidBundle("解压结果名称不匹配：期望 \(expectedAppName)，实际为 \(appURL.lastPathComponent)")
        }

        // Use lstat so symlinks pretending to be an .app directory are rejected.
        var statBuf = stat()
        guard lstat(appURL.path, &statBuf) == 0 else {
            throw UpdateError.invalidBundle("无法读取应用包文件属性")
        }
        let fileType = statBuf.st_mode & S_IFMT
        guard fileType == S_IFDIR else {
            throw UpdateError.invalidBundle("\(expectedAppName) 不是真实目录")
        }

        let resolvedRoot = extractRoot.resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedApp = appURL.resolvingSymlinksInPath().standardizedFileURL.path
        let rootPrefix = resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/"
        guard resolvedApp.hasPrefix(rootPrefix) else {
            throw UpdateError.invalidBundle("应用包路径越出解压目录")
        }

        try validateSymlinksStayInsideBundle(appURL: appURL)
        return appURL
    }

    /// Walks the bundle without following symlinks and verifies every symlink target resolves
    /// strictly inside the `.app` bundle root.
    public static func validateSymlinksStayInsideBundle(appURL: URL) throws {
        let fm = FileManager.default
        let bundleRoot = appURL.resolvingSymlinksInPath().standardizedFileURL
        let rootPath = bundleRoot.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"

        guard let enumerator = fm.enumerator(
            at: bundleRoot,
            includingPropertiesForKeys: nil,
            options: [],
            errorHandler: nil
        ) else {
            throw UpdateError.invalidBundle("无法遍历应用包内容")
        }

        for case let itemURL as URL in enumerator {
            var st = stat()
            guard lstat(itemURL.path, &st) == 0 else {
                throw UpdateError.invalidBundle("无法读取包内文件属性：\(itemURL.lastPathComponent)")
            }
            if (st.st_mode & S_IFMT) == S_IFLNK {
                let target: String
                do {
                    target = try fm.destinationOfSymbolicLink(atPath: itemURL.path)
                } catch {
                    throw UpdateError.invalidBundle("无法读取符号链接目标：\(itemURL.lastPathComponent)")
                }

                if target.isEmpty || target.contains("\0") {
                    throw UpdateError.invalidBundle("应用包内存在非法符号链接")
                }

                // Reject absolute symlinks pointing outside the bundle.
                let resolvedTargetPath: String
                if target.hasPrefix("/") {
                    resolvedTargetPath = URL(fileURLWithPath: target).standardizedFileURL.path
                } else {
                    let parent = itemURL.deletingLastPathComponent()
                    resolvedTargetPath = parent.appendingPathComponent(target).standardizedFileURL.path
                }

                let staysInside = (resolvedTargetPath == rootPath) || resolvedTargetPath.hasPrefix(rootPrefix)
                guard staysInside else {
                    throw UpdateError.invalidBundle("应用包内符号链接「\(itemURL.lastPathComponent)」指向包外路径")
                }
            }
        }
    }

    /// Checks `CFBundleIdentifier`, semantic `CFBundleShortVersionString`, `LSMinimumSystemVersion`,
    /// and presence/executability/architecture of the bundled helper binary.
    public static func verifyBundleMetadata(
        at appURL: URL,
        policy: UpdateBundleVerificationPolicy
    ) throws {
        guard !policy.expectedBundleIdentifier.isEmpty else {
            throw UpdateError.invalidBundle("当前应用缺少有效的 Bundle Identifier")
        }

        let infoPlistURL = appURL.appendingPathComponent("Contents/Info.plist")
        let plistData: Data
        do {
            plistData = try Data(contentsOf: infoPlistURL)
        } catch {
            throw UpdateError.invalidBundle("缺少 Contents/Info.plist")
        }

        let rawPlist: Any
        do {
            rawPlist = try PropertyListSerialization.propertyList(from: plistData, options: [], format: nil)
        } catch {
            throw UpdateError.invalidBundle("无法解析 Contents/Info.plist")
        }

        guard let info = rawPlist as? [String: Any] else {
            throw UpdateError.invalidBundle("Info.plist 格式无效")
        }

        guard let bundleID = info["CFBundleIdentifier"] as? String,
              !bundleID.isEmpty,
              bundleID == policy.expectedBundleIdentifier else {
            throw UpdateError.invalidBundle("应用标识符（CFBundleIdentifier）不匹配")
        }

        guard let shortVersionString = info["CFBundleShortVersionString"] as? String,
              let bundleVersion = SemanticVersion(shortVersionString) else {
            throw UpdateError.invalidBundle("缺少或无法解析 CFBundleShortVersionString")
        }

        guard bundleVersion == policy.expectedVersion else {
            throw UpdateError.invalidBundle(
                "应用版本号不匹配（期望 \(policy.expectedVersion.description)，实际 \(bundleVersion.description)）"
            )
        }

        if let minOSString = info["LSMinimumSystemVersion"] as? String,
           !minOSString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let minOSVersion = SemanticVersion(minOSString) else {
                throw UpdateError.invalidBundle("无法解析最低系统版本要求（\(minOSString)）")
            }
            if minOSVersion > policy.currentOSVersion {
                throw UpdateError.invalidBundle("新版本要求 macOS \(minOSString) 或更高版本")
            }
        }

        if let helperRelative = policy.requiredHelperRelativePath, !helperRelative.isEmpty {
            let helperURL = appURL.appendingPathComponent(helperRelative)
            var st = stat()
            guard lstat(helperURL.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
                throw UpdateError.invalidBundle("缺少内置辅助程序（\(helperRelative)）")
            }
            guard FileManager.default.isExecutableFile(atPath: helperURL.path) else {
                throw UpdateError.invalidBundle("内置辅助程序不可执行（\(helperRelative)）")
            }
            if policy.requireArm64Helper {
                guard binaryContainsArm64Slice(at: helperURL) else {
                    throw UpdateError.invalidBundle("内置辅助程序不包含 arm64 架构")
                }
            }
        }
    }

    /// Verifies code signature integrity using Security.framework.
    /// - When `expectedTeamIdentifier` is non-nil (Developer ID build), requires the new bundle
    ///   to carry the exact same TeamIdentifier and forbids downgrade to ad-hoc signing.
    /// - When `expectedTeamIdentifier` is nil (ad-hoc build), only strict signature integrity is verified;
    ///   ad-hoc signatures do not anchor publisher identity across versions.
    @discardableResult
    public static func verifyCodeSignature(
        at appURL: URL,
        helperRelativePath: String? = "Contents/Helpers/7zz",
        expectedTeamIdentifier: String?
    ) throws -> CodeSignatureInfo {
        var staticCode: SecStaticCode?
        let createStatus = SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode)
        guard createStatus == errSecSuccess, let staticCode else {
            throw UpdateError.signatureInvalid
        }

        let checkFlags = SecCSFlags(
            rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode
        )
        var cfError: Unmanaged<CFError>?
        let validityStatus = SecStaticCodeCheckValidityWithErrors(staticCode, checkFlags, nil, &cfError)
        cfError?.release()
        guard validityStatus == errSecSuccess else {
            throw UpdateError.signatureInvalid
        }

        // Explicitly verify bundled helper binary because Apple's nested check may skip Contents/Helpers/.
        if let helperRelativePath, !helperRelativePath.isEmpty {
            let helperURL = appURL.appendingPathComponent(helperRelativePath)
            var helperCode: SecStaticCode?
            guard SecStaticCodeCreateWithPath(helperURL as CFURL, [], &helperCode) == errSecSuccess,
                  let helperCode else {
                throw UpdateError.signatureInvalid
            }
            var helperError: Unmanaged<CFError>?
            let helperStatus = SecStaticCodeCheckValidityWithErrors(
                helperCode,
                SecCSFlags(rawValue: kSecCSStrictValidate),
                nil,
                &helperError
            )
            helperError?.release()
            guard helperStatus == errSecSuccess else {
                throw UpdateError.signatureInvalid
            }
        }

        guard let signingInfo = extractSigningInfo(from: staticCode) else {
            throw UpdateError.signatureInvalid
        }

        if let expectedTeam = expectedTeamIdentifier, !expectedTeam.isEmpty {
            guard !signingInfo.isAdHoc, signingInfo.teamIdentifier == expectedTeam else {
                throw UpdateError.signatureInvalid
            }
        }

        return signingInfo
    }

    /// Reads the code signature metadata (TeamIdentifier / ad-hoc flag) of an existing `.app` bundle.
    public static func readCodeSignatureInfo(at appURL: URL) -> CodeSignatureInfo? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode else {
            return nil
        }
        return extractSigningInfo(from: staticCode)
    }

    private static func extractSigningInfo(from staticCode: SecStaticCode) -> CodeSignatureInfo? {
        var infoRef: CFDictionary?
        let status = SecCodeCopySigningInformation(
            staticCode,
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &infoRef
        )
        guard status == errSecSuccess, let dict = infoRef as? [String: Any] else {
            return nil
        }

        let rawTeam = (dict[kSecCodeInfoTeamIdentifier as String] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let teamIdentifier = (rawTeam?.isEmpty == false) ? rawTeam : nil

        let rawFlags = (dict[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let isAdHoc = (rawFlags & SecCodeSignatureFlags.adhoc.rawValue) != 0
        return CodeSignatureInfo(teamIdentifier: teamIdentifier, isAdHoc: isAdHoc)
    }

    /// Inspects Mach-O thin or universal (fat) headers to verify an ARM64 slice is present.
    public static func binaryContainsArm64Slice(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 4096), header.count >= 8 else { return false }

        let arm64CPUType: UInt32 = 0x0100_000C // CPU_TYPE_ARM64

        func readUInt32LE(_ offset: Int) -> UInt32 {
            header.subdata(in: offset..<(offset + 4)).withUnsafeBytes {
                UInt32(littleEndian: $0.load(as: UInt32.self))
            }
        }
        func readUInt32BE(_ offset: Int) -> UInt32 {
            header.subdata(in: offset..<(offset + 4)).withUnsafeBytes {
                UInt32(bigEndian: $0.load(as: UInt32.self))
            }
        }

        let magicLE = readUInt32LE(0)
        let magicBE = readUInt32BE(0)

        // Thin 64-bit Mach-O (little-endian MH_MAGIC_64 = 0xFEEDFACF)
        if magicLE == 0xFEED_FACF {
            return readUInt32LE(4) == arm64CPUType
        }

        // Universal Fat binary (FAT_MAGIC = 0xCAFEBABE, big-endian)
        if magicBE == 0xCAFE_BABE {
            let nfat = Int(readUInt32BE(4))
            let maxCount = min(nfat, (header.count - 8) / 20)
            for i in 0..<maxCount {
                let cpuType = readUInt32BE(8 + i * 20)
                if cpuType == arm64CPUType {
                    return true
                }
            }
        }

        // Universal Fat64 binary (FAT_MAGIC_64 = 0xCAFEBABF, big-endian)
        if magicBE == 0xCAFE_BABF {
            let nfat = Int(readUInt32BE(4))
            let maxCount = min(nfat, (header.count - 8) / 32)
            for i in 0..<maxCount {
                let cpuType = readUInt32BE(8 + i * 32)
                if cpuType == arm64CPUType {
                    return true
                }
            }
        }

        return false
    }
}
