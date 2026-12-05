import Foundation
import Testing
@testable import Domain

// MARK: - Test Helpers

private actor FakeDefaultHandlerService: DefaultHandlerService {
    var handlers: [String: HandlerApp]
    var resultsByUTI: [String: Result<Void, any Error>] = [:]
    var restoreResultsByUTI: [String: Result<Void, any Error>] = [:]
    var otherHandlersByUTI: [String: Bool] = [:]
    var setDefaultCalls: [String] = []
    var restoreCalls: [(uti: String, app: HandlerApp)] = []
    var currentHandlersCallCount: Int = 0

    /// Optional stale-once simulation: on the first `currentHandlers` query after a UTI is set,
    /// return the old handler, and on subsequent queries return the updated handler.
    var staleQueryCountRemaining: Int = 0
    private var stagedHandlersAfterStale: [String: HandlerApp] = [:]

    /// Optional async gate keyed by UTI so tests can deterministically pause mid-operation.
    private var gatedUTIs: Set<String> = []
    private var gateEnteredWaiters: [String: CheckedContinuation<Void, Never>] = [:]
    private var gateReleaseWaiters: [String: CheckedContinuation<Void, Never>] = [:]
    private var enteredGates: Set<String> = []

    let ownApp: HandlerApp

    init(
        handlers: [String: HandlerApp] = [:],
        otherHandlersByUTI: [String: Bool] = [:],
        ownApp: HandlerApp = HandlerApp(
            bundleIdentifier: "com.wszf.Linglong",
            displayName: "玲珑",
            url: URL(fileURLWithPath: "/Applications/Linglong.app")
        )
    ) {
        self.handlers = handlers
        self.otherHandlersByUTI = otherHandlersByUTI
        self.ownApp = ownApp
    }

    func setResult(_ result: Result<Void, any Error>, forUTI uti: String) {
        resultsByUTI[uti] = result
    }

    func setRestoreResult(_ result: Result<Void, any Error>, forUTI uti: String) {
        restoreResultsByUTI[uti] = result
    }

    func setOtherHandlers(_ map: [String: Bool]) {
        otherHandlersByUTI = map
    }

    func setStaleQueryCount(_ count: Int) {
        staleQueryCountRemaining = count
    }

    func armGate(forUTI uti: String) {
        gatedUTIs.insert(uti)
    }

    func waitUntilGateEntered(forUTI uti: String) async {
        if enteredGates.contains(uti) {
            return
        }
        await withCheckedContinuation { cont in
            gateEnteredWaiters[uti] = cont
        }
    }

    func releaseGate(forUTI uti: String) {
        gatedUTIs.remove(uti)
        if let cont = gateReleaseWaiters.removeValue(forKey: uti) {
            cont.resume()
        }
    }

    func updateHandler(_ app: HandlerApp?, forUTI uti: String) {
        if let app {
            handlers[uti] = app
        } else {
            handlers.removeValue(forKey: uti)
        }
    }

    func currentHandlers(forContentTypes ids: [String]) async -> [String: HandlerApp] {
        currentHandlersCallCount += 1
        if staleQueryCountRemaining > 0 {
            staleQueryCountRemaining -= 1
            if staleQueryCountRemaining == 0, !stagedHandlersAfterStale.isEmpty {
                let currentSnapshot = handlers
                for (k, v) in stagedHandlersAfterStale {
                    handlers[k] = v
                }
                stagedHandlersAfterStale.removeAll()
                return filtered(currentSnapshot, ids: ids)
            }
            return filtered(handlers, ids: ids)
        }
        return filtered(handlers, ids: ids)
    }

    func setDefault(forContentType id: String) async throws {
        setDefaultCalls.append(id)
        if gatedUTIs.contains(id) {
            enteredGates.insert(id)
            if let waiter = gateEnteredWaiters.removeValue(forKey: id) {
                waiter.resume()
            }
            await withCheckedContinuation { cont in
                gateReleaseWaiters[id] = cont
            }
        }
        if let planned = resultsByUTI[id] {
            switch planned {
            case .success:
                applyHandler(ownApp, for: id)
            case .failure(let error):
                throw error
            }
        } else {
            applyHandler(ownApp, for: id)
        }
    }

    func restore(forContentType id: String, to app: HandlerApp) async throws {
        restoreCalls.append((uti: id, app: app))
        if gatedUTIs.contains(id) {
            enteredGates.insert(id)
            if let waiter = gateEnteredWaiters.removeValue(forKey: id) {
                waiter.resume()
            }
            await withCheckedContinuation { cont in
                gateReleaseWaiters[id] = cont
            }
        }
        if let planned = restoreResultsByUTI[id] {
            switch planned {
            case .success:
                applyHandler(app, for: id)
            case .failure(let error):
                throw error
            }
        } else {
            applyHandler(app, for: id)
        }
    }

    func hasOtherDeclaredHandlers(forContentTypes ids: [String], ownBundleIdentifier: String) async -> [String: Bool] {
        var result: [String: Bool] = [:]
        for id in ids {
            if let hasOther = otherHandlersByUTI[id] {
                result[id] = hasOther
            }
        }
        return result
    }

    private func applyHandler(_ app: HandlerApp, for uti: String) {
        if staleQueryCountRemaining > 0 {
            stagedHandlersAfterStale[uti] = app
        } else {
            handlers[uti] = app
        }
    }

    private func filtered(_ source: [String: HandlerApp], ids: [String]) -> [String: HandlerApp] {
        var result: [String: HandlerApp] = [:]
        for id in ids {
            if let app = source[id] {
                result[id] = app
            }
        }
        return result
    }
}

private func repoRootURL() -> URL {
    // Packages/MacArchiverCore/Tests/DomainTests/DefaultHandlerTests.swift -> repo root (5 levels up)
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
}

private func loadAppInfoPlist() throws -> [String: Any] {
    let url = repoRootURL().appendingPathComponent("App/Info.plist")
    let data = try Data(contentsOf: url)
    let raw = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
    return try #require(raw as? [String: Any])
}

@MainActor
private func waitUntil(
    timeout: Duration = .seconds(5),
    pollInterval: Duration = .milliseconds(10),
    condition: () -> Bool
) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while !condition() {
        if clock.now >= deadline || Task.isCancelled {
            return false
        }
        try? await Task.sleep(for: pollInterval)
    }
    return true
}

// MARK: - Tests

@Suite("Default Handler Domain Tests")
struct DefaultHandlerTests {
    private let ownBundleID = "com.wszf.Linglong"
    private let linglongApp = HandlerApp(
        bundleIdentifier: "com.wszf.Linglong",
        displayName: "玲珑",
        url: URL(fileURLWithPath: "/Applications/Linglong.app")
    )
    private let archiveUtilityApp = HandlerApp(
        bundleIdentifier: "com.apple.archiveutility",
        displayName: "归档实用工具",
        url: URL(fileURLWithPath: "/System/Library/CoreServices/Applications/Archive Utility.app")
    )
    private let betterZipApp = HandlerApp(
        bundleIdentifier: "com.macitbetter.betterzip",
        displayName: "BetterZip",
        url: URL(fileURLWithPath: "/Applications/BetterZip.app")
    )
    private let diskImageMounterApp = HandlerApp(
        bundleIdentifier: "com.apple.DiskImageMounter",
        displayName: "DiskImageMounter",
        url: URL(fileURLWithPath: "/System/Library/CoreServices/DiskImageMounter.app")
    )

    // MARK: DocumentTypeCatalog

    @Test("DocumentTypeCatalog parses real App/Info.plist into 29 ordered groups with 40 unique UTIs and safe categories")
    func catalogParsesRealInfoPlist() throws {
        let plist = try loadAppInfoPlist()
        let groups = DocumentTypeCatalog.groups(infoDictionary: plist)

        #expect(groups.count == 29)
        let allUTIs = groups.flatMap(\.contentTypeIdentifiers)
        #expect(allUTIs.count == 40)
        #expect(Set(allUTIs).count == 40)
        #expect(Set(groups.map(\.id)).count == groups.count)

        let utiSet = Set(allUTIs)
        #expect(utiSet.contains("public.zip-archive"))
        #expect(utiSet.contains("com.rarlab.rar-archive"))
        #expect(utiSet.contains("org.7-zip.7-zip-archive"))
        #expect(utiSet.contains("org.gnu.gnu-zip-archive"))
        #expect(utiSet.contains("org.gnu.gnu-zip-tar-archive"))

        // Order check: ZIP is first, RAR second, 7-Zip third
        #expect(groups[0].name == "ZIP Archive")
        #expect(groups[0].displayName == "ZIP 压缩包")
        #expect(groups[0].category == .commonArchive)
        #expect(groups[1].name == "RAR Archive")
        #expect(groups[2].name == "7-Zip Archive")

        // Disk images & packages must be isolated from batch default assignment
        let diskAndPkg = groups.filter { $0.category == .diskImageAndPackage }
        let diskAndPkgUTIs = Set(diskAndPkg.flatMap(\.contentTypeIdentifiers))
        #expect(diskAndPkg.count == 8)
        #expect(diskAndPkgUTIs.contains("com.apple.disk-image-udif"))
        #expect(diskAndPkgUTIs.contains("public.iso-image"))
        #expect(diskAndPkgUTIs.contains("com.microsoft.wim-archive"))
        #expect(diskAndPkgUTIs.contains("com.microsoft.chm-archive"))
        #expect(diskAndPkgUTIs.contains("org.debian.deb-archive"))
        #expect(diskAndPkgUTIs.contains("com.redhat.rpm-archive"))
        #expect(diskAndPkgUTIs.contains("com.sun.java-archive"))
        #expect(diskAndPkgUTIs.contains("com.android.package-archive"))
        #expect(diskAndPkgUTIs.contains("com.apple.itunes.ipa"))

        let common = groups.filter { $0.category == .commonArchive }
        #expect(common.count == 21)

        // GZIP / BZIP2 / XZ carry compound .tar.* supplement notes; TGZ does not
        let gzip = try #require(groups.first(where: { $0.contentTypeIdentifiers.contains("org.gnu.gnu-zip-archive") }))
        #expect(gzip.displayName == "GZIP")
        #expect(gzip.extensionSupplementNote == "（含 .tar.gz）")

        let tgz = try #require(groups.first(where: { $0.contentTypeIdentifiers.contains("org.gnu.gnu-zip-tar-archive") }))
        #expect(tgz.displayName == "TGZ（TAR+GZIP）")
        #expect(tgz.extensionSupplementNote == nil)

        let bz2 = try #require(groups.first(where: { $0.contentTypeIdentifiers.contains("public.bzip2-archive") }))
        #expect(bz2.extensionSupplementNote == "（含 .tar.bz2）")

        let xz = try #require(groups.first(where: { $0.contentTypeIdentifiers.contains("org.tukaani.xz-archive") }))
        #expect(xz.extensionSupplementNote == "（含 .tar.xz）")

        // Imported multi-segment dotted extensions like tar.xz / tar.bz2 are stripped from declaredExtensions
        let txz = try #require(groups.first(where: { $0.contentTypeIdentifiers.contains("org.tukaani.tar-xz-archive") }))
        #expect(txz.declaredExtensions == ["txz"])

        let tbz = try #require(groups.first(where: { $0.contentTypeIdentifiers.contains("public.tar-bzip2-archive") }))
        #expect(tbz.declaredExtensions == ["tbz", "tbz2"])

        // Split archive explicitly keeps 001, z01, r00 declared in Info.plist
        let split = try #require(groups.first(where: { $0.contentTypeIdentifiers.contains("org.7-zip.split-archive") }))
        #expect(split.declaredExtensions == ["001", "z01", "r00"])
    }

    @Test("DocumentTypeCatalog handles malformed input, deduplication, duplicate names, and unknown types")
    func catalogSyntheticEdgeCases() {
        #expect(DocumentTypeCatalog.groups(infoDictionary: [:]).isEmpty)
        #expect(DocumentTypeCatalog.groups(infoDictionary: ["CFBundleDocumentTypes": "not-an-array"]).isEmpty)

        let plist: [String: Any] = [
            "CFBundleDocumentTypes": [
                [
                    "CFBundleTypeName": "Empty Group",
                    "LSItemContentTypes": [],
                ],
                [
                    "CFBundleTypeName": "Whitespace Only",
                    "LSItemContentTypes": ["   ", "\n"],
                ],
                [
                    "CFBundleTypeName": "Custom Pack",
                    "LSItemContentTypes": ["com.example.pack", " com.example.pack ", "com.example.pack2"],
                ],
                [
                    // Fully duplicated across groups -> becomes empty and must be skipped
                    "CFBundleTypeName": "Duplicate Only",
                    "LSItemContentTypes": ["com.example.pack"],
                ],
                [
                    // Same CFBundleTypeName as an earlier group, different UTI -> unique ID
                    "CFBundleTypeName": "Custom Pack",
                    "LSItemContentTypes": ["com.example.pack", "com.example.pack3"],
                ],
                [
                    "CFBundleTypeName": "Disk Image",
                    "LSItemContentTypes": ["com.apple.disk-image-udif"],
                ],
            ],
            "UTImportedTypeDeclarations": [
                [
                    "UTTypeIdentifier": "com.example.pack",
                    "UTTypeTagSpecification": [
                        "public.filename-extension": ["pk", "PK", "tar.pk"],
                    ],
                ],
            ],
        ]

        let groups = DocumentTypeCatalog.groups(infoDictionary: plist)
        #expect(groups.count == 3)
        #expect(groups[0].name == "Custom Pack")
        #expect(groups[0].displayName == "Custom Pack") // unmapped falls back to name
        #expect(groups[0].category == .commonArchive)   // unknown UTI defaults to commonArchive
        #expect(groups[0].contentTypeIdentifiers == ["com.example.pack", "com.example.pack2"])
        #expect(groups[0].declaredExtensions == ["pk"])

        #expect(groups[1].name == "Custom Pack")
        #expect(groups[1].contentTypeIdentifiers == ["com.example.pack3"])
        #expect(groups[1].id != groups[0].id)

        #expect(groups[2].name == "Disk Image")
        #expect(groups[2].displayName == "macOS 磁盘映像")
        #expect(groups[2].category == .diskImageAndPackage)
    }

    // MARK: ArchiveExtensionFormatter

    @Test("ArchiveExtensionFormatter filters split-volume noise, deduplicates, and caps at 4 extensions")
    func extensionFormatterFiltering() {
        let noisy = ["rar", "r00", "r01", "R99", "000", "001", "z01", "tar.gz", "RAR", "cbr", "zip", "zipx", "7z", "extra"]
        let cleaned = ArchiveExtensionFormatter.cleanSystemFallbackExtensions(noisy)
        #expect(cleaned == ["rar", "cbr", "zip", "zipx", "7z", "extra"])

        let summary = ArchiveExtensionFormatter.formatSummary(
            extensions: cleaned,
            supplementNote: "（含 .tar.gz）",
            maxCount: 4
        )
        #expect(summary == ".rar, .cbr, .zip, .zipx（含 .tar.gz）")
    }

    // MARK: AppDisplayName

    @Test("AppDisplayName follows priority order and strips trailing .app")
    func appDisplayNameResolution() {
        let url = URL(fileURLWithPath: "/Applications/Linglong.app")

        // 1. localized CFBundleDisplayName wins
        #expect(
            AppDisplayName.resolve(
                localizedInfoDictionary: ["CFBundleDisplayName": "玲珑", "CFBundleName": "Ignored"],
                infoDictionary: ["CFBundleDisplayName": "Linglong"],
                fileManagerDisplayName: "Linglong.app",
                bundleURL: url
            ) == "玲珑"
        )

        // 2. localized CFBundleName
        #expect(
            AppDisplayName.resolve(
                localizedInfoDictionary: ["CFBundleDisplayName": "   ", "CFBundleName": "本地名"],
                infoDictionary: ["CFBundleDisplayName": "InfoDisplay"],
                fileManagerDisplayName: "Linglong.app",
                bundleURL: url
            ) == "本地名"
        )

        // 3. infoDictionary CFBundleDisplayName
        #expect(
            AppDisplayName.resolve(
                localizedInfoDictionary: nil,
                infoDictionary: ["CFBundleDisplayName": "玲珑", "CFBundleName": "Linglong"],
                fileManagerDisplayName: "Linglong.app",
                bundleURL: url
            ) == "玲珑"
        )

        // 4. infoDictionary CFBundleName (e.g. DiskImageMounter / The Unarchiver)
        #expect(
            AppDisplayName.resolve(
                localizedInfoDictionary: nil,
                infoDictionary: ["CFBundleName": "DiskImageMounter"],
                fileManagerDisplayName: "DiskImageMounter.app",
                bundleURL: URL(fileURLWithPath: "/System/Library/CoreServices/DiskImageMounter.app")
            ) == "DiskImageMounter"
        )

        // 5. FileManager displayName strips .app
        #expect(
            AppDisplayName.resolve(
                localizedInfoDictionary: nil,
                infoDictionary: nil,
                fileManagerDisplayName: "BetterZip.app",
                bundleURL: URL(fileURLWithPath: "/Applications/BetterZip.app")
            ) == "BetterZip"
        )

        // 6. URL fallback strips extension
        #expect(
            AppDisplayName.resolve(
                localizedInfoDictionary: nil,
                infoDictionary: nil,
                fileManagerDisplayName: nil,
                bundleURL: URL(fileURLWithPath: "/Applications/Archive Utility.app")
            ) == "Archive Utility"
        )
    }

    // MARK: DefaultHandlerEvaluator

    @Test("DefaultHandlerEvaluator handles empty array, empty bundleID, mixed nil, same bundleID multi-path, and all branches")
    func evaluatorAllBranches() {
        // Empty array must be .none (not .linglong!)
        #expect(DefaultHandlerEvaluator.status(for: [], ownBundleIdentifier: ownBundleID) == .none)

        // All nil -> .none
        #expect(DefaultHandlerEvaluator.status(for: [nil, nil], ownBundleIdentifier: ownBundleID) == .none)

        // Nil mixed with non-nil -> .mixed
        #expect(DefaultHandlerEvaluator.status(for: [linglongApp, nil], ownBundleIdentifier: ownBundleID) == .mixed)
        #expect(DefaultHandlerEvaluator.status(for: [betterZipApp, nil], ownBundleIdentifier: ownBundleID) == .mixed)

        // Empty ownBundleIdentifier must NEVER evaluate to .linglong
        let emptyIDAppA = HandlerApp(bundleIdentifier: "", displayName: "AppA", url: URL(fileURLWithPath: "/Applications/AppA.app"))
        let emptyIDAppB = HandlerApp(bundleIdentifier: "", displayName: "AppB", url: URL(fileURLWithPath: "/Applications/AppB.app"))
        #expect(DefaultHandlerEvaluator.status(for: [emptyIDAppA], ownBundleIdentifier: "") == .other(emptyIDAppA))
        #expect(DefaultHandlerEvaluator.status(for: [emptyIDAppA, emptyIDAppB], ownBundleIdentifier: "") == .mixed)

        // All Linglong (even across two bundle copies) -> .linglong
        let linglongCopy = HandlerApp(
            bundleIdentifier: ownBundleID,
            displayName: "玲珑",
            url: URL(fileURLWithPath: "/Users/test/DerivedData/Linglong.app")
        )
        #expect(DefaultHandlerEvaluator.status(for: [linglongApp, linglongCopy], ownBundleIdentifier: ownBundleID) == .linglong)

        // Same non-own bundleIdentifier at two paths -> .other(first)
        let betterZipCopy = HandlerApp(
            bundleIdentifier: betterZipApp.bundleIdentifier,
            displayName: "BetterZip",
            url: URL(fileURLWithPath: "/Users/test/Applications/BetterZip.app")
        )
        #expect(DefaultHandlerEvaluator.status(for: [betterZipApp, betterZipCopy], ownBundleIdentifier: ownBundleID) == .other(betterZipApp))

        // Different apps -> .mixed
        #expect(DefaultHandlerEvaluator.status(for: [linglongApp, betterZipApp], ownBundleIdentifier: ownBundleID) == .mixed)
        #expect(DefaultHandlerEvaluator.status(for: [archiveUtilityApp, betterZipApp], ownBundleIdentifier: ownBundleID) == .mixed)
    }

    // MARK: DefaultHandlerSetFailure.classify

    @Test("DefaultHandlerSetFailure classifies Cocoa 3072, OSStatus -128, underlying chains, Chinese cancel, and OSStatus codes")
    func failureClassification() {
        // Direct Cocoa user cancelled
        #expect(
            DefaultHandlerSetFailure.classify(domain: NSCocoaErrorDomain, code: NSUserCancelledError, description: "Error")
                == .userCancelled
        )
        // Direct OSStatus userCanceledErr (-128)
        #expect(
            DefaultHandlerSetFailure.classify(domain: NSOSStatusErrorDomain, code: -128, description: "OSStatus -128")
                == .userCancelled
        )
        // Underlying error chain: outer Cocoa 256 + inner OSStatus -128
        let underlying = NSError(domain: NSOSStatusErrorDomain, code: -128, userInfo: nil)
        let outer = NSError(
            domain: NSCocoaErrorDomain,
            code: 256,
            userInfo: [
                NSLocalizedDescriptionKey: "The file couldn’t be opened.",
                NSUnderlyingErrorKey: underlying,
            ]
        )
        #expect(DefaultHandlerSetFailure.classify(error: outer) == .userCancelled)

        // Text fallback in English and Chinese
        #expect(
            DefaultHandlerSetFailure.classify(domain: "Custom", code: 1, description: "User CANCELLED request")
                == .userCancelled
        )
        #expect(
            DefaultHandlerSetFailure.classify(domain: "Custom", code: 2, description: "操作已取消")
                == .userCancelled
        )

        // Mapped OSStatus messages
        #expect(
            DefaultHandlerSetFailure.classify(domain: NSOSStatusErrorDomain, code: -10814, description: "")
                == .failed("系统尚未注册玲珑，请将应用移至「应用程序」后重试")
        )
        #expect(
            DefaultHandlerSetFailure.classify(domain: NSOSStatusErrorDomain, code: -54, description: "")
                == .failed("权限不足，无法修改系统默认程序")
        )
        #expect(
            DefaultHandlerSetFailure.classify(domain: NSOSStatusErrorDomain, code: -10815, description: "")
                == .failed("系统无法识别该文件类型")
        )

        // Underlying OSStatus -54 wrapped inside Cocoa error
        let chainResult = DefaultHandlerSetFailure.classify(errorChain: [
            ErrorChainLink(domain: NSCocoaErrorDomain, code: 513, description: "The operation couldn’t be completed."),
            ErrorChainLink(domain: NSOSStatusErrorDomain, code: -54, description: "OSStatus error -54"),
        ])
        #expect(chainResult == .failed("权限不足，无法修改系统默认程序"))

        // Unmapped OSStatus produces readable Chinese message instead of raw English OSStatus text
        #expect(
            DefaultHandlerSetFailure.classify(
                domain: NSOSStatusErrorDomain,
                code: -10810,
                description: "The operation couldn’t be completed. (OSStatus error -10810.)"
            ) == .failed("无法修改系统默认程序（错误码 -10810）")
        )

        // Empty chain fallback
        #expect(
            DefaultHandlerSetFailure.classify(errorChain: [])
                == .failed("无法修改系统默认程序，请稍后重试")
        )
    }

    // MARK: DefaultHandlerModel

    private func sampleGroups() -> [ArchiveTypeGroup] {
        [
            ArchiveTypeGroup(
                id: "public.zip-archive",
                name: "ZIP Archive",
                displayName: "ZIP 压缩包",
                category: .commonArchive,
                contentTypeIdentifiers: ["public.zip-archive", "com.pkware.zip-archive"]
            ),
            ArchiveTypeGroup(
                id: "com.rarlab.rar-archive",
                name: "RAR Archive",
                displayName: "RAR 压缩包",
                category: .commonArchive,
                contentTypeIdentifiers: ["com.rarlab.rar-archive"]
            ),
            ArchiveTypeGroup(
                id: "org.7-zip.7-zip-archive",
                name: "7-Zip Archive",
                displayName: "7-Zip 压缩包",
                category: .commonArchive,
                contentTypeIdentifiers: ["org.7-zip.7-zip-archive"]
            ),
            ArchiveTypeGroup(
                id: "com.apple.disk-image-udif",
                name: "Disk Image",
                displayName: "macOS 磁盘映像",
                category: .diskImageAndPackage,
                contentTypeIdentifiers: ["com.apple.disk-image-udif"]
            ),
        ]
    }

    @Test("DefaultHandlerModel single row success, failure + retry, and user cancellation")
    @MainActor
    func modelSingleRowLifecycle() async {
        let service = FakeDefaultHandlerService(handlers: [
            "public.zip-archive": archiveUtilityApp,
            "com.pkware.zip-archive": archiveUtilityApp,
            "com.rarlab.rar-archive": betterZipApp,
            "org.7-zip.7-zip-archive": betterZipApp,
            "com.apple.disk-image-udif": diskImageMounterApp,
        ])
        let model = DefaultHandlerModel(
            groups: sampleGroups(),
            service: service,
            ownBundleIdentifier: ownBundleID,
            compensationDelayNanoseconds: 0
        )

        await model.refresh()
        #expect(model.totalCount == 4)
        #expect(model.linglongCount == 0)
        #expect(model.commonTotalCount == 3)
        #expect(model.commonLinglongCount == 0)
        #expect(model.rows[0].status == .other(archiveUtilityApp))

        // 1. Success on multi-UTI group
        await model.setDefault(groupID: "public.zip-archive")
        #expect(model.rows[0].status == .linglong)
        #expect(model.rows[0].phase == .idle)
        #expect(model.linglongCount == 1)

        // 2. Failure then retry -> success
        await service.setResult(
            .failure(NSError(domain: NSOSStatusErrorDomain, code: -54, userInfo: nil)),
            forUTI: "com.rarlab.rar-archive"
        )
        await model.setDefault(groupID: "com.rarlab.rar-archive")
        #expect(model.rows[1].status == .other(betterZipApp))
        #expect(model.rows[1].phase == .failed("权限不足，无法修改系统默认程序"))

        // Refresh must NOT wipe unretried failure phase
        await model.refresh()
        #expect(model.rows[1].phase == .failed("权限不足，无法修改系统默认程序"))

        // Retry succeeds and clears failure phase
        await service.setResult(.success(()), forUTI: "com.rarlab.rar-archive")
        await model.setDefault(groupID: "com.rarlab.rar-archive")
        #expect(model.rows[1].status == .linglong)
        #expect(model.rows[1].phase == .idle)

        // 3. Cancellation
        await service.setResult(
            .failure(NSError(domain: NSOSStatusErrorDomain, code: -128, userInfo: nil)),
            forUTI: "org.7-zip.7-zip-archive"
        )
        await model.setDefault(groupID: "org.7-zip.7-zip-archive")
        #expect(model.rows[2].phase == .cancelled)
        #expect(model.rows[2].status == .other(betterZipApp))
    }

    @Test("DefaultHandlerModel multi-UTI partial failure still refreshes status to .mixed while keeping error phase")
    @MainActor
    func modelMultiUTIPartialFailureRefreshesStatus() async {
        let service = FakeDefaultHandlerService(handlers: [
            "public.zip-archive": archiveUtilityApp,
            "com.pkware.zip-archive": archiveUtilityApp,
        ])
        await service.setResult(
            .failure(NSError(domain: NSOSStatusErrorDomain, code: -54, userInfo: nil)),
            forUTI: "com.pkware.zip-archive"
        )
        let model = DefaultHandlerModel(
            groups: [sampleGroups()[0]],
            service: service,
            ownBundleIdentifier: ownBundleID,
            compensationDelayNanoseconds: 0
        )
        await model.refresh()
        #expect(model.rows[0].status == .other(archiveUtilityApp))

        await model.setDefault(groupID: "public.zip-archive")
        // First UTI became Linglong, second failed -> status must reflect .mixed and phase must stay .failed
        #expect(model.rows[0].status == .mixed)
        #expect(model.rows[0].phase == .failed("权限不足，无法修改系统默认程序"))
        #expect(model.rows[0].handlersByUTI["public.zip-archive"] == linglongApp)
        #expect(model.rows[0].handlersByUTI["com.pkware.zip-archive"] == archiveUtilityApp)
    }

    @Test("DefaultHandlerModel setAll skips Linglong and diskImageAndPackage, continues on error, and stops on cancel")
    @MainActor
    func modelSetAllBehavior() async {
        // Case A: skips already-linglong & diskImageAndPackage; continues past failure
        let serviceA = FakeDefaultHandlerService(handlers: [
            "public.zip-archive": linglongApp,
            "com.pkware.zip-archive": linglongApp,
            "com.rarlab.rar-archive": betterZipApp,
            "org.7-zip.7-zip-archive": betterZipApp,
            "com.apple.disk-image-udif": diskImageMounterApp,
        ])
        await serviceA.setResult(
            .failure(NSError(domain: NSOSStatusErrorDomain, code: -54, userInfo: nil)),
            forUTI: "com.rarlab.rar-archive"
        )
        let modelA = DefaultHandlerModel(
            groups: sampleGroups(),
            service: serviceA,
            ownBundleIdentifier: ownBundleID,
            compensationDelayNanoseconds: 0
        )
        await modelA.refresh()
        await modelA.setAll()

        let callsA = await serviceA.setDefaultCalls
        #expect(callsA == ["com.rarlab.rar-archive", "org.7-zip.7-zip-archive"])
        #expect(!callsA.contains("public.zip-archive"))
        #expect(!callsA.contains("com.apple.disk-image-udif"))
        #expect(modelA.rows[1].phase == .failed("权限不足，无法修改系统默认程序"))
        #expect(modelA.rows[2].status == .linglong)
        #expect(modelA.rows[2].phase == .idle)
        #expect(modelA.rows[3].status == .other(diskImageMounterApp))

        // Case B: stops immediately on userCancelled; remaining rows remain idle
        let serviceB = FakeDefaultHandlerService(handlers: [
            "public.zip-archive": archiveUtilityApp,
            "com.pkware.zip-archive": archiveUtilityApp,
            "com.rarlab.rar-archive": betterZipApp,
            "org.7-zip.7-zip-archive": betterZipApp,
            "com.apple.disk-image-udif": diskImageMounterApp,
        ])
        await serviceB.setResult(
            .failure(NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError, userInfo: nil)),
            forUTI: "com.rarlab.rar-archive"
        )
        let modelB = DefaultHandlerModel(
            groups: sampleGroups(),
            service: serviceB,
            ownBundleIdentifier: ownBundleID,
            compensationDelayNanoseconds: 0
        )
        await modelB.refresh()
        await modelB.setAll()

        let callsB = await serviceB.setDefaultCalls
        #expect(callsB == ["public.zip-archive", "com.pkware.zip-archive", "com.rarlab.rar-archive"])
        #expect(modelB.rows[0].status == .linglong)
        #expect(modelB.rows[1].phase == .cancelled)
        #expect(modelB.rows[2].phase == .idle)
        #expect(modelB.rows[2].status == .other(betterZipApp))

        // Case C: when all common archives are already Linglong, setAll makes 0 calls
        let serviceC = FakeDefaultHandlerService(handlers: [
            "public.zip-archive": linglongApp,
            "com.pkware.zip-archive": linglongApp,
            "com.rarlab.rar-archive": linglongApp,
            "org.7-zip.7-zip-archive": linglongApp,
            "com.apple.disk-image-udif": diskImageMounterApp,
        ])
        let modelC = DefaultHandlerModel(
            groups: sampleGroups(),
            service: serviceC,
            ownBundleIdentifier: ownBundleID,
            compensationDelayNanoseconds: 0
        )
        await modelC.refresh()
        await modelC.setAll()
        #expect(await serviceC.setDefaultCalls.isEmpty)
    }

    @Test("DefaultHandlerModel guards against re-entrancy, defers busy refresh, and supports stopBatch")
    @MainActor
    func modelReentrancyBusyRefreshAndStopBatch() async {
        let service = FakeDefaultHandlerService(handlers: [
            "public.zip-archive": archiveUtilityApp,
            "com.pkware.zip-archive": archiveUtilityApp,
            "com.rarlab.rar-archive": betterZipApp,
            "org.7-zip.7-zip-archive": betterZipApp,
        ])
        await service.armGate(forUTI: "public.zip-archive")

        let model = DefaultHandlerModel(
            groups: Array(sampleGroups().prefix(3)),
            service: service,
            ownBundleIdentifier: ownBundleID,
            compensationDelayNanoseconds: 0
        )
        await model.refresh()
        let queriesBeforeBatch = await service.currentHandlersCallCount

        let batchTask = Task { @MainActor in
            await model.setAll()
        }

        await service.waitUntilGateEntered(forUTI: "public.zip-archive")
        #expect(model.isBusy)
        #expect(model.isBatchRunning)
        #expect(model.rows[0].phase == .working)

        // Re-entrant calls while busy must be ignored
        await model.setDefault(groupID: "com.rarlab.rar-archive")
        await model.setAll()
        #expect(await service.setDefaultCalls == ["public.zip-archive"])

        // refresh() during busy must be deferred without disturbing .working phase or querying immediately
        await model.refresh()
        #expect(model.rows[0].phase == .working)
        #expect(await service.currentHandlersCallCount == queriesBeforeBatch)

        // External change on row 2 will be picked up by the deferred refresh once batch stops
        await service.updateHandler(linglongApp, forUTI: "org.7-zip.7-zip-archive")

        // Request graceful stop while paused on first UTI
        model.stopBatch()
        #expect(model.isStoppingBatch)
        await service.releaseGate(forUTI: "public.zip-archive")
        await batchTask.value

        #expect(!model.isBusy)
        #expect(!model.isBatchRunning)
        #expect(!model.isStoppingBatch)
        // Stopped after first UTI: did NOT continue to second UTI or subsequent rows
        #expect(await service.setDefaultCalls == ["public.zip-archive"])
        // Deferred refresh ran at end of batch and picked up external change on 7-Zip
        #expect(model.rows[2].status == .linglong)
        #expect(model.rows[0].status == .mixed)
        #expect(model.rows[1].phase == .idle)
    }

    @Test("DefaultHandlerModel runs delayed compensation refresh when LaunchServices initially returns stale handler")
    @MainActor
    func modelDelayedCompensationRefresh() async {
        let service = FakeDefaultHandlerService(handlers: [
            "com.rarlab.rar-archive": betterZipApp,
        ])
        await service.setStaleQueryCount(1)

        let model = DefaultHandlerModel(
            groups: [sampleGroups()[1]],
            service: service,
            ownBundleIdentifier: ownBundleID,
            compensationDelayNanoseconds: 25_000_000
        )
        await model.setDefault(groupID: "com.rarlab.rar-archive")
        // Immediately after setDefault, stale LaunchServices read still reported BetterZip
        #expect(model.rows[0].status == .other(betterZipApp))

        // Wait for compensation refresh to settle
        _ = await waitUntil(timeout: .seconds(5), pollInterval: .milliseconds(10)) {
            model.rows[0].status == .linglong
        }
        #expect(model.rows[0].status == .linglong)
    }

    @Test("DefaultHandlerModel blocks modifications when installLocationWarning is set")
    @MainActor
    func modelBlocksWhenInstallLocationWarningPresent() async {
        let service = FakeDefaultHandlerService(handlers: [
            "com.rarlab.rar-archive": betterZipApp,
        ])
        let model = DefaultHandlerModel(
            groups: [sampleGroups()[1]],
            service: service,
            ownBundleIdentifier: ownBundleID,
            compensationDelayNanoseconds: 0,
            installLocationWarning: "请先将玲珑移到「应用程序」文件夹"
        )
        await model.refresh()
        #expect(!model.canModifyDefaults)
        await model.setDefault(groupID: "com.rarlab.rar-archive")
        await model.setAll()
        #expect(await service.setDefaultCalls.isEmpty)
    }

    // MARK: PreviousHandlerStore, Restore & Built-in Fallbacks

    @Test("DefaultHandlerModel records first non-Linglong previous handler only, ignores nil/Linglong/failures")
    @MainActor
    func modelRecordsPreviousHandlerOnceAndSkipsLinglongOrNil() async {
        let store = InMemoryPreviousHandlerStore()
        let service = FakeDefaultHandlerService(handlers: [
            "public.zip-archive": archiveUtilityApp,
            "com.pkware.zip-archive": betterZipApp,
            "com.rarlab.rar-archive": linglongApp,
            // org.7-zip.7-zip-archive intentionally nil
        ])
        await service.setResult(
            .failure(NSError(domain: NSOSStatusErrorDomain, code: -54, userInfo: nil)),
            forUTI: "com.apple.disk-image-udif"
        )
        await service.updateHandler(diskImageMounterApp, forUTI: "com.apple.disk-image-udif")

        let model = DefaultHandlerModel(
            groups: sampleGroups(),
            service: service,
            previousStore: store,
            ownBundleIdentifier: ownBundleID,
            compensationDelayNanoseconds: 0
        )
        await model.refresh()

        // 1. Multi-UTI group with two different previous apps records both
        await model.setDefault(groupID: "public.zip-archive")
        #expect(store.previous(forContentType: "public.zip-archive") == archiveUtilityApp)
        #expect(store.previous(forContentType: "com.pkware.zip-archive") == betterZipApp)
        #expect(model.rows[0].status == .linglong)
        #expect(model.rows[0].restoreTargets == [
            "public.zip-archive": archiveUtilityApp,
            "com.pkware.zip-archive": betterZipApp,
        ])
        #expect(model.rows[0].distinctRestoreApps == [archiveUtilityApp, betterZipApp])

        // 2. If another app later takes over externally and we set Linglong again, first record is preserved
        await service.updateHandler(betterZipApp, forUTI: "public.zip-archive")
        await model.refresh()
        // While not Linglong, restoreTargets must be empty
        #expect(model.rows[0].status == .mixed)
        #expect(model.rows[0].restoreTargets.isEmpty)

        await model.setDefault(groupID: "public.zip-archive")
        #expect(store.previous(forContentType: "public.zip-archive") == archiveUtilityApp)

        // 3. Already-Linglong row is never recorded as its own previous handler
        await model.setDefault(groupID: "com.rarlab.rar-archive")
        #expect(store.previous(forContentType: "com.rarlab.rar-archive") == nil)

        // 4. Nil previous handler does not record anything
        await model.setDefault(groupID: "org.7-zip.7-zip-archive")
        #expect(store.previous(forContentType: "org.7-zip.7-zip-archive") == nil)
        #expect(model.rows[2].restoreTargets.isEmpty)

        // 5. Failed setDefault does not pollute previousStore
        await model.setDefault(groupID: "com.apple.disk-image-udif")
        #expect(store.previous(forContentType: "com.apple.disk-image-udif") == nil)
    }

    @Test("DefaultHandlerModel built-in DMG/ISO fallbacks only appear when current handler is Linglong and yield to store")
    @MainActor
    func modelBuiltInDiskImageFallbacks() async {
        let isoGroup = ArchiveTypeGroup(
            id: "public.iso-image",
            name: "ISO Disk Image",
            displayName: "ISO 光盘映像",
            category: .diskImageAndPackage,
            contentTypeIdentifiers: ["public.iso-image"]
        )
        let dmgGroup = sampleGroups()[3]
        let store = InMemoryPreviousHandlerStore()
        let service = FakeDefaultHandlerService(handlers: [
            "com.apple.disk-image-udif": diskImageMounterApp,
            "public.iso-image": linglongApp,
        ])
        let model = DefaultHandlerModel(
            groups: [dmgGroup, isoGroup],
            service: service,
            previousStore: store,
            ownBundleIdentifier: ownBundleID,
            compensationDelayNanoseconds: 0
        )
        await model.refresh()

        // DMG is currently DiskImageMounter (not Linglong) -> restoreTargets must be empty
        #expect(model.rows[0].status == .other(diskImageMounterApp))
        #expect(model.rows[0].restoreTargets.isEmpty)

        // ISO is currently Linglong with no store record -> built-in DiskImageMounter fallback applies
        #expect(model.rows[1].status == .linglong)
        #expect(model.rows[1].restoreTargets["public.iso-image"] == diskImageMounterApp)

        // When store has a custom previous handler for DMG, store takes priority over built-in fallback
        store.record(betterZipApp, forContentType: "com.apple.disk-image-udif")
        await service.updateHandler(linglongApp, forUTI: "com.apple.disk-image-udif")
        await model.refresh()
        #expect(model.rows[0].status == .linglong)
        #expect(model.rows[0].restoreTargets["com.apple.disk-image-udif"] == betterZipApp)

        // When DMG changes away from Linglong, restoreTargets disappears even if store still holds a record
        await service.updateHandler(diskImageMounterApp, forUTI: "com.apple.disk-image-udif")
        await model.refresh()
        #expect(model.rows[0].restoreTargets.isEmpty)
    }

    @Test("DefaultHandlerModel restoreDefault handles success, cancellation, failure, and preserves phase on refresh")
    @MainActor
    func modelRestoreDefaultLifecycle() async {
        let store = InMemoryPreviousHandlerStore(initial: [
            "public.zip-archive": archiveUtilityApp,
            "com.pkware.zip-archive": archiveUtilityApp,
            "com.rarlab.rar-archive": betterZipApp,
            "org.7-zip.7-zip-archive": betterZipApp,
        ])
        let service = FakeDefaultHandlerService(handlers: [
            "public.zip-archive": linglongApp,
            "com.pkware.zip-archive": linglongApp,
            "com.rarlab.rar-archive": linglongApp,
            "org.7-zip.7-zip-archive": linglongApp,
            "com.apple.disk-image-udif": linglongApp,
        ])
        let model = DefaultHandlerModel(
            groups: sampleGroups(),
            service: service,
            previousStore: store,
            ownBundleIdentifier: ownBundleID,
            compensationDelayNanoseconds: 0
        )
        await model.refresh()

        // 1. Success on multi-UTI group clears store and updates status
        await model.restoreDefault(groupID: "public.zip-archive")
        #expect(model.rows[0].status == .other(archiveUtilityApp))
        #expect(model.rows[0].phase == .idle)
        #expect(model.rows[0].restoreTargets.isEmpty)
        #expect(store.previous(forContentType: "public.zip-archive") == nil)
        #expect(store.previous(forContentType: "com.pkware.zip-archive") == nil)

        // 2. User cancellation stops immediately and preserves .cancelled phase despite end-of-restore refresh
        await service.setRestoreResult(
            .failure(NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError, userInfo: nil)),
            forUTI: "com.rarlab.rar-archive"
        )
        await model.restoreDefault(groupID: "com.rarlab.rar-archive")
        #expect(model.rows[1].status == .linglong)
        #expect(model.rows[1].phase == .cancelled)
        #expect(store.previous(forContentType: "com.rarlab.rar-archive") == betterZipApp)

        // 3. Failure (e.g. missing original app) sets .failed phase and preserves it across refresh
        await service.setRestoreResult(
            .failure(DefaultHandlerSetFailure.failed("找不到原来的程序")),
            forUTI: "org.7-zip.7-zip-archive"
        )
        await model.restoreDefault(groupID: "org.7-zip.7-zip-archive")
        #expect(model.rows[2].status == .linglong)
        #expect(model.rows[2].phase == .failed("找不到原来的程序"))
        await model.refresh()
        #expect(model.rows[2].phase == .failed("找不到原来的程序"))

        // 4. Built-in DMG fallback restores to DiskImageMounter without needing store entry
        await model.restoreDefault(groupID: "com.apple.disk-image-udif")
        #expect(model.rows[3].status == .other(diskImageMounterApp))
        #expect(model.rows[3].phase == .idle)
        #expect(model.rows[3].restoreTargets.isEmpty)
        let restoreCalls = await service.restoreCalls
        #expect(restoreCalls.contains(where: { $0.uti == "com.apple.disk-image-udif" && $0.app == diskImageMounterApp }))
    }

    @Test("DefaultHandlerModel restoreDefault shares isBusy guard with setDefault and setAll")
    @MainActor
    func modelRestoreReentrancyGuard() async {
        let store = InMemoryPreviousHandlerStore(initial: [
            "com.rarlab.rar-archive": betterZipApp,
        ])
        let service = FakeDefaultHandlerService(handlers: [
            "com.rarlab.rar-archive": linglongApp,
            "org.7-zip.7-zip-archive": betterZipApp,
        ])
        await service.armGate(forUTI: "com.rarlab.rar-archive")

        let model = DefaultHandlerModel(
            groups: [sampleGroups()[1], sampleGroups()[2]],
            service: service,
            previousStore: store,
            ownBundleIdentifier: ownBundleID,
            compensationDelayNanoseconds: 0
        )
        await model.refresh()

        let restoreTask = Task { @MainActor in
            await model.restoreDefault(groupID: "com.rarlab.rar-archive")
        }
        await service.waitUntilGateEntered(forUTI: "com.rarlab.rar-archive")
        #expect(model.isBusy)
        #expect(model.rows[0].phase == .working)

        // Re-entrant setDefault, setAll, and restoreDefault must all be ignored while busy
        await model.setDefault(groupID: "org.7-zip.7-zip-archive")
        await model.setAll()
        await model.restoreDefault(groupID: "com.rarlab.rar-archive")
        #expect(await service.setDefaultCalls.isEmpty)
        #expect(await service.restoreCalls.count == 1)

        await service.releaseGate(forUTI: "com.rarlab.rar-archive")
        await restoreTask.value

        #expect(!model.isBusy)
        #expect(model.rows[0].status == .other(betterZipApp))
    }

    @Test("DefaultHandlerModel identifies sole system handler rows when Linglong is the only registered app")
    @MainActor
    func modelSoleSystemHandlerDetection() async {
        let wimGroup = ArchiveTypeGroup(
            id: "com.microsoft.wim-archive",
            name: "Windows Imaging Archive",
            displayName: "WIM 磁盘映像",
            category: .diskImageAndPackage,
            contentTypeIdentifiers: ["com.microsoft.wim-archive"]
        )
        let rarGroup = sampleGroups()[1]
        let store = InMemoryPreviousHandlerStore(initial: [
            "com.rarlab.rar-archive": betterZipApp,
        ])
        let service = FakeDefaultHandlerService(
            handlers: [
                "com.microsoft.wim-archive": linglongApp,
                "com.rarlab.rar-archive": linglongApp,
            ],
            otherHandlersByUTI: [
                "com.microsoft.wim-archive": false,
                "com.rarlab.rar-archive": true,
            ]
        )
        let model = DefaultHandlerModel(
            groups: [wimGroup, rarGroup],
            service: service,
            previousStore: store,
            ownBundleIdentifier: ownBundleID,
            compensationDelayNanoseconds: 0
        )
        await model.refresh()

        #expect(model.rows[0].isSoleSystemHandler)
        #expect(!model.rows[1].isSoleSystemHandler)
    }

    @Test("DefaultHandlerModel records accurate BatchSetSummary for full success, >4 failures, and cancellation")
    @MainActor
    func modelBatchSetSummary() async {
        let sixGroups: [ArchiveTypeGroup] = [
            ArchiveTypeGroup(id: "uti.a", name: "A", displayName: "格式A", category: .commonArchive, contentTypeIdentifiers: ["uti.a"]),
            ArchiveTypeGroup(id: "uti.b", name: "B", displayName: "格式B", category: .commonArchive, contentTypeIdentifiers: ["uti.b"]),
            ArchiveTypeGroup(id: "uti.c", name: "C", displayName: "格式C", category: .commonArchive, contentTypeIdentifiers: ["uti.c"]),
            ArchiveTypeGroup(id: "uti.d", name: "D", displayName: "格式D", category: .commonArchive, contentTypeIdentifiers: ["uti.d"]),
            ArchiveTypeGroup(id: "uti.e", name: "E", displayName: "格式E", category: .commonArchive, contentTypeIdentifiers: ["uti.e"]),
            ArchiveTypeGroup(id: "uti.f", name: "F", displayName: "格式F", category: .commonArchive, contentTypeIdentifiers: ["uti.f"]),
        ]

        // 1. 1 succeeds, 5 fail -> caps incomplete list at 4 with ellipsis
        let serviceFail = FakeDefaultHandlerService(handlers: [
            "uti.a": betterZipApp, "uti.b": betterZipApp, "uti.c": betterZipApp,
            "uti.d": betterZipApp, "uti.e": betterZipApp, "uti.f": betterZipApp,
        ])
        for uti in ["uti.b", "uti.c", "uti.d", "uti.e", "uti.f"] {
            await serviceFail.setResult(.failure(NSError(domain: NSOSStatusErrorDomain, code: -54, userInfo: nil)), forUTI: uti)
        }
        let modelFail = DefaultHandlerModel(
            groups: sixGroups,
            service: serviceFail,
            ownBundleIdentifier: ownBundleID,
            compensationDelayNanoseconds: 0
        )
        await modelFail.refresh()
        await modelFail.setAll()
        #expect(modelFail.lastBatchSummary == BatchSetSummary(
            succeededCount: 1,
            incompleteNames: ["格式B", "格式C", "格式D", "格式E", "格式F"],
            stoppedAtName: nil
        ))
        #expect(modelFail.lastBatchSummary?.formattedDescription == "本次已设置 1 项，5 项未完成（格式B、格式C、格式D、格式E…）")

        // 2. Cancelled on second item -> stops and reports stoppedAtName
        let serviceCancel = FakeDefaultHandlerService(handlers: [
            "uti.a": betterZipApp, "uti.b": betterZipApp, "uti.c": betterZipApp,
        ])
        await serviceCancel.setResult(
            .failure(NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError, userInfo: nil)),
            forUTI: "uti.b"
        )
        let modelCancel = DefaultHandlerModel(
            groups: Array(sixGroups.prefix(3)),
            service: serviceCancel,
            ownBundleIdentifier: ownBundleID,
            compensationDelayNanoseconds: 0
        )
        await modelCancel.refresh()
        await modelCancel.setAll()
        #expect(modelCancel.lastBatchSummary == BatchSetSummary(
            succeededCount: 1,
            incompleteNames: ["格式B", "格式C"],
            stoppedAtName: "格式B"
        ))
        #expect(modelCancel.lastBatchSummary?.formattedDescription == "本次已设置 1 项，2 项未完成（格式B、格式C），已在 “格式B” 处停止")

        // 3. All succeed -> 0 incomplete
        let serviceOK = FakeDefaultHandlerService(handlers: [
            "uti.a": betterZipApp, "uti.b": betterZipApp,
        ])
        let modelOK = DefaultHandlerModel(
            groups: Array(sixGroups.prefix(2)),
            service: serviceOK,
            ownBundleIdentifier: ownBundleID,
            compensationDelayNanoseconds: 0
        )
        await modelOK.refresh()
        await modelOK.setAll()
        #expect(modelOK.lastBatchSummary == BatchSetSummary(
            succeededCount: 2,
            incompleteNames: [],
            stoppedAtName: nil
        ))
        #expect(modelOK.lastBatchSummary?.formattedDescription == "本次已设置 2 项，0 项未完成")
    }
}
