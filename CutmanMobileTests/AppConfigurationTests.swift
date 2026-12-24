import CutmanAppModel
import Foundation
import Testing

@testable import CutmanMobile

/// Checks the Info.plist the app ships with. The tests run hosted in the app,
/// so `Bundle.main` is the app bundle.
@Suite("App configuration")
struct AppConfigurationTests {
    private func value(_ key: String) -> Any? {
        Bundle.main.object(forInfoDictionaryKey: key)
    }

    @Test("bundle identity and version")
    func identity() {
        #expect(Bundle.main.bundleIdentifier == "com.artiomivanov.cutmanai")
        #expect(value("CFBundleDisplayName") as? String == "CutManAI")
        #expect(value("CFBundleShortVersionString") as? String == "0.1.0")
        #expect(value("CFBundleVersion") as? String == "1")
    }

    @Test("App Transport Security allows only the local network")
    func appTransportSecurity() throws {
        let ats = try #require(value("NSAppTransportSecurity") as? [String: Any])
        #expect(ats["NSAllowsLocalNetworking"] as? Bool == true)
        #expect(ats["NSAllowsArbitraryLoads"] == nil)
        #expect(Set(ats.keys) == ["NSAllowsLocalNetworking"])
    }

    @Test(
        "every permission has an explanation",
        arguments: [
            "NSLocalNetworkUsageDescription",
            "NSCameraUsageDescription",
            "NSMicrophoneUsageDescription",
            "NSPhotoLibraryUsageDescription",
        ]
    )
    func usageDescription(key: String) throws {
        let text = try #require(value(key) as? String)
        #expect(text.count > 20)
    }

    /// The Personal Team cannot sign the Hotspot Configuration capability
    /// (T16.22): until the paid account (T16.17, README § «Hotspot regia»)
    /// no entitlements may be referenced or exist anywhere in the checkout:
    /// no `*.entitlements` (any case), no `*.xcconfig` (it could set
    /// CODE_SIGN_ENTITLEMENTS), and no entitlements in project.yml or the
    /// files it includes, for any target. The simulator reads the checkout
    /// on the Mac.
    @Test("no entitlements yet: none referenced, none in the repository")
    func noEntitlementsYet() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let skipped: Set<String> = [".git", ".build", "DerivedData", ".swiftpm", "build"]
        let files = try #require(
            FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [],
                errorHandler: { _, _ in false }),
            "the checkout must be readable")
        var found: [String] = []
        var yamls: [URL] = []
        var seen = 0
        for case let url as URL in files {
            if skipped.contains(url.lastPathComponent) {
                files.skipDescendants()
                continue
            }
            seen += 1
            let ext = url.pathExtension.lowercased()
            if ext == "entitlements" || ext == "xcconfig" { found.append(url.path) }
            if ext == "yml" || ext == "yaml" { yamls.append(url) }
        }
        #expect(seen > 50, "the walk saw the checkout (\(seen) entries)")
        #expect(found.isEmpty, "\(found)")
        let project = root.appendingPathComponent("project.yml")
        #expect(yamls.contains { $0.standardizedFileURL == project.standardizedFileURL })
        for yaml in yamls where yaml.path.contains("/.github/") == false {
            let text = try String(contentsOf: yaml, encoding: .utf8).lowercased()
            #expect(!text.contains("code_sign_entitlements"), "\(yaml.lastPathComponent)")
            #expect(!text.contains("entitlements"), "\(yaml.lastPathComponent)")
            #expect(!text.contains("hotspotconfiguration"), "\(yaml.lastPathComponent)")
        }
    }

    /// T16.13: background refresh is Info.plist only (no capability); an
    /// identifier the app registers but the plist lacks crashes at launch.
    @Test("background refresh: the mode and the app's one task identifier, nothing more")
    func backgroundRefresh() {
        #expect(value("UIBackgroundModes") as? [String] == ["fetch"])
        #expect(value("BGTaskSchedulerPermittedIdentifiers") as? [String] == [BackgroundWork.refreshIdentifier])
    }

    @Test("iPhone only")
    func iPhoneOnly() {
        #expect(value("UIDeviceFamily") as? [Int] == [1])
    }

    @Test("portrait and both landscapes (T16.18), with no iPad orientations")
    func orientations() {
        let orientations = value("UISupportedInterfaceOrientations") as? [String]
        #expect(
            orientations == [
                "UIInterfaceOrientationPortrait", "UIInterfaceOrientationLandscapeLeft",
                "UIInterfaceOrientationLandscapeRight",
            ])
        #expect(value("UISupportedInterfaceOrientations~ipad") == nil)
    }
}

@Suite("Tabs")
struct AppTabTests {
    @Test("five tabs in order, with Italian labels")
    func labels() {
        #expect(AppTab.allCases.map(\.title) == ["Camera", "Video", "Trasferimenti", "Connessione", "Impostazioni"])
    }

    @Test("screen identifiers are unique")
    func identifiersAreUnique() {
        let ids = AppTab.allCases.map(\.screenIdentifier)
        #expect(Set(ids).count == ids.count)
    }

    @Test("every tab has an icon", arguments: AppTab.allCases)
    func icons(tab: AppTab) {
        #expect(!tab.systemImage.isEmpty)
    }
}
