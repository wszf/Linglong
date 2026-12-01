import Foundation
import Testing
@testable import Domain

@Suite("Finder Info.plist & Entitlements Verification Tests")
struct InfoPlistVerificationTests {
    static let expectedDocumentUTIs: Set<String> = [
        // C8 base types
        "public.zip-archive",
        "com.pkware.zip-archive",
        "com.rarlab.rar-archive",
        "org.7-zip.7-zip-archive",
        "public.tar-archive",
        "org.gnu.gnu-tar-archive",
        "org.gnu.gnu-zip-archive",
        "org.gnu.gnu-zip-tar-archive",
        "public.bzip2-archive",
        "public.tar-bzip2-archive",
        "org.tukaani.xz-archive",
        "org.tukaani.tar-xz-archive",
        // D1 extended read-only formats
        "com.microsoft.cab",
        "public.iso-image",
        "com.apple.disk-image-udif",
        "com.microsoft.wim-archive",
        "com.microsoft.chm-archive",
        "public.lha-archive",
        "public.arj-archive",
        "public.cpio-archive",
        "com.apple.bom-compressed-cpio",
        "com.apple.xar-archive",
        "com.facebook.zst-archive",
        "com.facebook.tar-zst-archive",
        "public.z-archive",
        "public.tar-z-archive",
        "org.tukaani.lzma-archive",
        "org.debian.deb-archive",
        "com.redhat.rpm-archive",
        "com.winzip.zipx-archive",
        "com.sun.java-archive",
        "com.sun.web-application-archive",
        "com.sun.enterprise-application-archive",
        "com.android.package-archive",
        "com.apple.itunes.ipa",
        "public.cbz-archive",
        "public.cbr-archive",
        "org.7-zip.split-archive",
        "public.zip-archive.first-part",
        "com.rarlab.rar-split-archive",
    ]

    static let expectedImportedUTIs: Set<String> = [
        "com.rarlab.rar-archive",
        "org.7-zip.7-zip-archive",
        "org.tukaani.xz-archive",
        "org.tukaani.tar-xz-archive",
        "public.tar-bzip2-archive",
        "com.microsoft.wim-archive",
        "com.microsoft.chm-archive",
        "public.lha-archive",
        "public.arj-archive",
        "com.facebook.zst-archive",
        "com.facebook.tar-zst-archive",
        "public.tar-z-archive",
        "org.tukaani.lzma-archive",
        "org.debian.deb-archive",
        "com.redhat.rpm-archive",
        "com.winzip.zipx-archive",
        "com.sun.enterprise-application-archive",
        "com.android.package-archive",
        "public.cbz-archive",
        "public.cbr-archive",
        "org.7-zip.split-archive",
        "public.zip-archive.first-part",
        "com.rarlab.rar-split-archive",
    ]

    /// System UTIs that must NOT be re-declared in UTImportedTypeDeclarations.
    static let forbiddenReimportedSystemUTIs: Set<String> = [
        "public.iso-image",
        "com.apple.disk-image-udif",
        "com.microsoft.cab",
        "public.cpio-archive",
        "com.apple.bom-compressed-cpio",
        "com.apple.xar-archive",
        "public.z-archive",
        "com.sun.java-archive",
        "com.sun.web-application-archive",
        "com.apple.itunes.ipa",
    ]

    /// Extensions that must NOT be registered in Info.plist (best-effort or non-archive formats).
    static let forbiddenRegisteredExtensions: Set<String> = [
        "a", "epub", "pkg", "exe",
        "docx", "xlsx", "pptx", "pdf", "pages", "numbers", "swf",
        "002", "003", "r01", "r02", "z02", "z03",
    ]

    static let forbiddenDocumentUTIs: Set<String> = [
        "org.idpf.epub-container",
        "com.apple.installer-package-archive",
        "com.microsoft.windows-executable",
        "com.adobe.pdf",
        "org.openxmlformats.wordprocessingml.document",
        "org.openxmlformats.spreadsheetml.sheet",
        "org.openxmlformats.presentationml.presentation",
    ]

    private func loadPlist(at url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        let raw = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        guard let dict = raw as? [String: Any] else {
            throw NSError(domain: "InfoPlistVerificationTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid plist root"])
        }
        return dict
    }

    private func verifyInfoPlist(at url: URL) throws {
        let plist = try loadPlist(at: url)

        // iOS-only key must NOT be present
        #expect(plist["LSSupportsOpeningDocumentsInPlace"] == nil)

        // Verify CFBundleDocumentTypes
        let docTypes = try #require(plist["CFBundleDocumentTypes"] as? [[String: Any]])
        var registeredUTIs: Set<String> = []

        for doc in docTypes {
            let role = doc["CFBundleTypeRole"] as? String
            let rank = doc["LSHandlerRank"] as? String
            #expect(role == "Viewer", "CFBundleTypeRole must be Viewer")
            #expect(rank == "Alternate", "LSHandlerRank must be Alternate (never Owner)")

            if let utis = doc["LSItemContentTypes"] as? [String] {
                registeredUTIs.formUnion(utis)
            }
        }

        for requiredUTI in Self.expectedDocumentUTIs {
            #expect(registeredUTIs.contains(requiredUTI), "Missing required document UTI: \(requiredUTI)")
        }

        for forbiddenUTI in Self.forbiddenDocumentUTIs {
            #expect(!registeredUTIs.contains(forbiddenUTI), "Forbidden document UTI registered: \(forbiddenUTI)")
        }

        // Verify UTImportedTypeDeclarations for macOS 14 compatibility
        let importedTypes = try #require(plist["UTImportedTypeDeclarations"] as? [[String: Any]])
        var importedIDs: Set<String> = []
        var importedExtensions: Set<String> = []
        for item in importedTypes {
            let id = try #require(item["UTTypeIdentifier"] as? String)
            importedIDs.insert(id)
            let conforms = Set((item["UTTypeConformsTo"] as? [String]) ?? [])
            #expect(conforms.contains("public.archive"), "\(id) must conform to public.archive")
            #expect(conforms.contains("public.data"), "\(id) must conform to public.data")
            if let tags = item["UTTypeTagSpecification"] as? [String: Any],
               let exts = tags["public.filename-extension"] as? [String] {
                for ext in exts {
                    importedExtensions.insert(ext.lowercased())
                }
            }
        }

        for requiredImported in Self.expectedImportedUTIs {
            #expect(importedIDs.contains(requiredImported), "Missing UTImportedTypeDeclaration: \(requiredImported)")
        }

        for systemUTI in Self.forbiddenReimportedSystemUTIs {
            #expect(!importedIDs.contains(systemUTI), "Must not re-import system UTI: \(systemUTI)")
        }

        for forbiddenExt in Self.forbiddenRegisteredExtensions {
            #expect(!importedExtensions.contains(forbiddenExt), "Forbidden extension in UTImportedTypeDeclarations: \(forbiddenExt)")
        }

        // Split volume entry extensions must include only 001, z01, r00
        #expect(importedExtensions.contains("001"))
        #expect(importedExtensions.contains("z01"))
        #expect(importedExtensions.contains("r00"))

        // Verify D6 NSServices registration
        let services = try #require(plist["NSServices"] as? [[String: Any]])
        #expect(services.count == 3)
        let expectedMessages: Set<String> = [
            "extractToCurrentFolder",
            "extractToDesktop",
            "extractToChosenFolder",
        ]
        var seenMessages: Set<String> = []
        for svc in services {
            let msg = try #require(svc["NSMessage"] as? String)
            seenMessages.insert(msg)
            let menu = try #require(svc["NSMenuItem"] as? [String: String])
            let menuTitle = try #require(menu["default"])
            #expect(menuTitle.hasPrefix("玲珑："), "Finder service menu must use display name 玲珑, got \(menuTitle)")
            let portName = try #require(svc["NSPortName"] as? String)
            #expect(portName == "Linglong")
            let sendTypes = Set((svc["NSSendTypes"] as? [String]) ?? [])
            #expect(sendTypes.contains("NSFilenamesPboardType"))
            let sendFileTypes = Set((svc["NSSendFileTypes"] as? [String]) ?? [])
            #expect(sendFileTypes == Self.expectedDocumentUTIs, "NSSendFileTypes for \(msg) must match D1 document UTIs")
            #expect(!sendFileTypes.contains("public.plain-text"))
            #expect(!sendFileTypes.contains("public.folder"))
            #expect(!sendFileTypes.contains("public.item"))
        }
        #expect(seenMessages == expectedMessages)
    }

    @Test("Finder-registered extension list is cleanly separated from best-effort Open Panel extensions")
    func verifyExtensionListSeparation() {
        let finderSet = Set(ArchiveFormat.finderRegisteredExtensions.map { $0.lowercased() })
        let openPanelSet = Set(ArchiveFormat.openPanelAndDropExtensions.map { $0.lowercased() })

        for bestEffort in ["a", "epub", "pkg", "exe"] {
            #expect(!finderSet.contains(bestEffort), "\(bestEffort) must NOT be in finderRegisteredExtensions")
            #expect(openPanelSet.contains(bestEffort), "\(bestEffort) must be allowed in openPanelAndDropExtensions")
            #expect(ArchiveFormat.canOpenInApp(url: URL(fileURLWithPath: "/tmp/file.\(bestEffort)")))
        }
        #expect(!ArchiveFormat.canOpenInApp(url: URL(fileURLWithPath: "/tmp/notes.txt")))
    }

    @Test("App/Info.plist declares all §8 UTIs, LSHandlerRank=Alternate, and macOS 14 imported types")
    func verifySourceInfoPlist() throws {
        let plistURL = TestFixtures.projectRoot.appendingPathComponent("App/Info.plist")
        try verifyInfoPlist(at: plistURL)
    }

    @Test("Built Linglong.app Info.plist (when present) passes identical §8 assertions")
    func verifyBuiltAppInfoPlistIfPresent() throws {
        let builtPlistURL = TestFixtures.projectRoot
            .appendingPathComponent("build/DerivedData/Build/Products/Debug/Linglong.app/Contents/Info.plist")
        if FileManager.default.fileExists(atPath: builtPlistURL.path) {
            try verifyInfoPlist(at: builtPlistURL)
        }
    }


    @Test("User-visible branding is 玲珑 / Linglong and the bundle identifier last segment is Linglong")
    func verifyLinglongBranding() throws {
        let plistURL = TestFixtures.projectRoot.appendingPathComponent("App/Info.plist")
        let plist = try loadPlist(at: plistURL)
        #expect(plist["CFBundleDisplayName"] as? String == "玲珑")
        #expect(plist["CFBundleName"] as? String == "玲珑")

        let builtPlistURL = TestFixtures.projectRoot
            .appendingPathComponent("build/DerivedData/Build/Products/Debug/Linglong.app/Contents/Info.plist")
        if FileManager.default.fileExists(atPath: builtPlistURL.path) {
            let built = try loadPlist(at: builtPlistURL)
            #expect(built["CFBundleDisplayName"] as? String == "玲珑")
            #expect(built["CFBundleName"] as? String == "玲珑")
            #expect(built["CFBundleIdentifier"] as? String == "com.wszf.Linglong")
            #expect(built["CFBundleExecutable"] as? String == "Linglong")
        }
    }

    @Test("App/MacArchiver.entitlements explicitly disables App Sandbox per §3.4")
    func verifyEntitlements() throws {
        let entURL = TestFixtures.projectRoot.appendingPathComponent("App/MacArchiver.entitlements")
        let plist = try loadPlist(at: entURL)
        #expect((plist["com.apple.security.app-sandbox"] as? Bool) == false)
    }

    @Test("MacArchiverApp does not expose About as a SwiftUI Window scene and wires AppDelegate at App level")
    func verifyExternalOpenSceneWiring() throws {
        let appSourceURL = TestFixtures.projectRoot.appendingPathComponent("App/MacArchiverApp.swift")
        let source = try String(contentsOf: appSourceURL, encoding: .utf8)
        #expect(!source.contains("Window(\"关于 MacArchiver\""), "About must not be a SwiftUI Window scene that can capture external URL events")
        #expect(!source.contains("Window(\"关于玲珑\""), "About must not be a SwiftUI Window scene that can capture external URL events")
        #expect(!source.contains("Window(\"软件更新\""), "Software Update must not be a SwiftUI Window scene that can capture external URL events")
        #expect(source.contains("关于玲珑"), "About menu/window title should use 玲珑")
        #expect(source.contains("@Environment(\\.openWindow)"), "MacArchiverApp must capture openWindow at App level for cold-start external opens")
        #expect(source.contains("appDelegate.configure("), "MacArchiverApp must configure AppDelegate before any window appears")
        #expect(source.contains(".handlesExternalEvents(matching: [])"), "Main WindowGroup must keep handlesExternalEvents(matching: []) so AppDelegate owns deduplication")
        #expect(!source.contains("createEmptySessionID()"), "WindowGroup defaultValue must be pure UUID() so SwiftUI does not leak phantom windowless sessions")
    }
}
