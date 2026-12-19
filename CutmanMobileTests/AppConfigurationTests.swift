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
            "NSPhotoLibraryUsageDescription",
        ]
    )
    func usageDescription(key: String) throws {
        let text = try #require(value(key) as? String)
        #expect(text.count > 20)
    }

    /// The Personal Team cannot sign the Hotspot Configuration capability
    /// (T16.22): until the paid account (T16.17, README § «Hotspot regia»)
    /// no entitlements file may be referenced or exist. The simulator reads
    /// the checkout on the Mac.
    @Test("no entitlements yet: project.yml references none, the repository has none")
    func noEntitlementsYet() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let project = try String(contentsOf: root.appendingPathComponent("project.yml"), encoding: .utf8)
        #expect(!project.contains("CODE_SIGN_ENTITLEMENTS"))
        #expect(!project.contains("entitlements"))
        #expect(!project.contains("HotspotConfiguration"))
        let files = FileManager.default.enumerator(at: root.appendingPathComponent("App"), includingPropertiesForKeys: nil)
        let entitlements = (files?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "entitlements" }
        #expect(entitlements.isEmpty, "\(entitlements)")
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

    @Test("portrait only, with no iPad orientations")
    func portraitOnly() {
        let orientations = value("UISupportedInterfaceOrientations") as? [String]
        #expect(orientations == ["UIInterfaceOrientationPortrait"])
        #expect(value("UISupportedInterfaceOrientations~ipad") == nil)
    }
}

@Suite("Tabs")
struct AppTabTests {
    @Test("four tabs in order, with Italian labels")
    func labels() {
        #expect(AppTab.allCases.map(\.title) == ["Video", "Trasferimenti", "Connessione", "Impostazioni"])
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
