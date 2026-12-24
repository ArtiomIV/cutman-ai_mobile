import CutmanAppModel
import SwiftUI
import Testing
import UIKit

@testable import CutmanMobile

/// What VoiceOver finds. The UI tests cannot say it: their tree also has what
/// is hidden from it.
@MainActor
@Suite("Screen reader", .serialized)
struct ScreenReaderTests {
    @Test("under a sheet nothing of the camera answers, and it is back when the sheet closes")
    func underASheet() async throws {
        try Self.listen(true)
        defer { try? Self.listen(false) }
        let model = Fixture.cameraReady.makeModel()
        let host = Fixture.cameraReady.makeCamera(model)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: CameraScreen(host: host, model: model))
        window.makeKeyAndVisible()
        host.scene(isActive: true, isBackground: false)
        defer { window.isHidden = true }
        let camera: Set = ["Registra", "PRO", "Invii", "Non registra"]
        try await until("the camera", window) { camera.isSubset(of: $0) }
        for sheet in AppSheet.allCases {
            model.sheet = sheet
            try await until("\(sheet)", window) { $0.contains("Chiudi") && $0.isDisjoint(with: camera.subtracting([sheet.title])) }
            model.sheet = nil
            try await until("the camera again", window) { camera.isSubset(of: $0) && !$0.contains("Chiudi") }
        }
    }

    private func until(_ what: String, _ window: UIWindow, _ condition: (Set<String>) -> Bool) async throws {
        var found: Set<String> = []
        for _ in 0..<60 {
            found = Self.labels(window)
            if condition(found) { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        Issue.record("\(what): \(found.sorted())")
    }

    /// SwiftUI makes the tree only while somebody asks for it: what the UI tests
    /// of Xcode turn on, turned on here. Only in the tests, on the simulator.
    private static func listen(_ on: Bool) throws {
        let root = ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] ?? ""
        let library = try #require(dlopen(root + "/usr/lib/libAccessibility.dylib", RTLD_GLOBAL))
        let symbol = try #require(dlsym(library, "_AXSSetAutomationEnabled"))
        unsafeBitCast(symbol, to: (@convention(c) (Int32) -> Void).self)(on ? 1 : 0)
    }

    private static func labels(_ object: NSObject) -> Set<String> {
        if object.accessibilityElementsHidden || (object as? UIView)?.isHidden == true { return [] }
        if object.isAccessibilityElement { return object.accessibilityLabel.map { [$0] } ?? [] }
        let inside = object.accessibilityElements?.compactMap { $0 as? NSObject } ?? (object as? UIView)?.subviews ?? []
        return inside.reduce(into: []) { $0.formUnion(labels($1)) }
    }
}
