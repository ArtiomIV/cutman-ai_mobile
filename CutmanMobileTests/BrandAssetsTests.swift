import Foundation
import Testing
import UIKit

@testable import CutmanMobile

/// The icon and the launch screen come from the asset catalog by name: a
/// wrong name builds fine and shows a blank icon or a black launch screen.
@Suite("Icon and launch screen")
struct BrandAssetsTests {
    @Test("the bundle names the app icon")
    func appIcon() throws {
        let icons = try #require(
            Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any])
        let primary = try #require(icons["CFBundlePrimaryIcon"] as? [String: Any])
        #expect(primary["CFBundleIconName"] as? String == "AppIcon")
    }

    @Test("the launch screen's mark and ground are in the catalog")
    func launchScreen() throws {
        let screen = try #require(
            Bundle.main.object(forInfoDictionaryKey: "UILaunchScreen") as? [String: Any])
        let markName = try #require(screen["UIImageName"] as? String)
        let mark = try #require(UIImage(named: markName))
        #expect(mark.size == CGSize(width: 128, height: 128))
        let groundName = try #require(screen["UIColorName"] as? String)
        #expect(UIColor(named: groundName) != nil)
    }
}
