import Foundation
import Testing

@Suite("Finder Info.plist & Entitlements Verification Tests")
struct InfoPlistVerificationTests {
    static let expectedDocumentUTIs: Set<String> = [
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
    ]

    static let expectedImportedUTIs: Set<String> = [
        "com.rarlab.rar-archive",
        "org.7-zip.7-zip-archive",
        "org.tukaani.xz-archive",
        "org.tukaani.tar-xz-archive",
        "public.tar-bzip2-archive",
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

        // iOS-only key must NOT be present (PLAN.md §8)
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

        // Verify UTImportedTypeDeclarations for macOS 14 compatibility
        let importedTypes = try #require(plist["UTImportedTypeDeclarations"] as? [[String: Any]])
        var importedIDs: Set<String> = []
        for item in importedTypes {
            let id = try #require(item["UTTypeIdentifier"] as? String)
            importedIDs.insert(id)
            let conforms = Set((item["UTTypeConformsTo"] as? [String]) ?? [])
            #expect(conforms.contains("public.archive"), "\(id) must conform to public.archive")
            #expect(conforms.contains("public.data"), "\(id) must conform to public.data")
        }

        for requiredImported in Self.expectedImportedUTIs {
            #expect(importedIDs.contains(requiredImported), "Missing UTImportedTypeDeclaration: \(requiredImported)")
        }
    }

    @Test("App/Info.plist declares all §8 UTIs, LSHandlerRank=Alternate, and macOS 14 imported types")
    func verifySourceInfoPlist() throws {
        let plistURL = TestFixtures.projectRoot.appendingPathComponent("App/Info.plist")
        try verifyInfoPlist(at: plistURL)
    }

    @Test("Built MacArchiver.app Info.plist (when present) passes identical §8 assertions")
    func verifyBuiltAppInfoPlistIfPresent() throws {
        let builtPlistURL = TestFixtures.projectRoot
            .appendingPathComponent("build/DerivedData/Build/Products/Debug/MacArchiver.app/Contents/Info.plist")
        if FileManager.default.fileExists(atPath: builtPlistURL.path) {
            try verifyInfoPlist(at: builtPlistURL)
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
        #expect(source.contains("@Environment(\\.openWindow)"), "MacArchiverApp must capture openWindow at App level for cold-start external opens")
        #expect(source.contains("appDelegate.configure("), "MacArchiverApp must configure AppDelegate before any window appears")
        #expect(source.contains(".handlesExternalEvents(matching: [])"), "Main WindowGroup must keep handlesExternalEvents(matching: []) so AppDelegate owns deduplication")
        #expect(!source.contains("createEmptySessionID()"), "WindowGroup defaultValue must be pure UUID() so SwiftUI does not leak phantom windowless sessions")
    }
}
