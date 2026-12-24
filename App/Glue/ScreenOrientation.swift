import SwiftUI
import UIKit

/// Which ways the screen may turn. The app delegate asks `allowed`; the
/// camera narrows it to one while it records (T16.18).
@MainActor
enum ScreenOrientation {
    private(set) static var allowed: UIInterfaceOrientationMask = .allButUpsideDown

    /// `nil` = free again.
    static func lock(to orientation: UIInterfaceOrientation?) {
        let wanted = orientation.map(mask) ?? .allButUpsideDown
        guard wanted != allowed else { return }
        allowed = wanted
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                var controller = window.rootViewController
                while let current = controller {
                    current.setNeedsUpdateOfSupportedInterfaceOrientations()
                    controller = current.presentedViewController
                }
            }
        }
    }

    static func mask(_ orientation: UIInterfaceOrientation) -> UIInterfaceOrientationMask {
        switch orientation {
        case .landscapeLeft: .landscapeLeft
        case .landscapeRight: .landscapeRight
        case .portraitUpsideDown: .portraitUpsideDown
        default: .portrait
        }
    }

    /// Clockwise degrees that show a frame of the back camera upright. The
    /// sensor is mounted for `landscapeRight`.
    static func rotation(_ orientation: UIInterfaceOrientation) -> Int {
        switch orientation {
        case .landscapeRight: 0
        case .landscapeLeft: 180
        case .portraitUpsideDown: 270
        default: 90
        }
    }
}

/// The screen a view is on.
struct ScreenPlace: Equatable {
    var orientation = UIInterfaceOrientation.portrait
    /// Of the window: without the tab bar, which comes and goes.
    var insets = EdgeInsets()
}

/// Tells every turn of the screen. A turn of 180 degrees keeps every size, so
/// nothing is laid out again: the scene's geometry is observed as well.
@MainActor
final class OrientationWatcher {
    private var observation: NSKeyValueObservation?
    private weak var scene: UIWindowScene?

    func watch(_ scene: UIWindowScene?, _ changed: @escaping @MainActor () -> Void) {
        guard scene !== self.scene else { return }
        self.scene = scene
        observation = scene?.observe(\.effectiveGeometry, options: [.new]) { _, _ in
            Task { @MainActor in changed() }
        }
    }

    static func orientation(of view: UIView) -> UIInterfaceOrientation {
        view.window?.windowScene?.effectiveGeometry.interfaceOrientation ?? .unknown
    }
}

/// Reads `ScreenPlace` for SwiftUI; draws nothing.
struct ScreenReader: UIViewRepresentable {
    let changed: @MainActor (ScreenPlace) -> Void

    func makeUIView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.isUserInteractionEnabled = false
        view.changed = changed
        return view
    }

    func updateUIView(_ view: ReaderView, context: Context) {
        view.changed = changed
    }

    final class ReaderView: UIView {
        var changed: (@MainActor (ScreenPlace) -> Void)?
        private let watcher = OrientationWatcher()
        private var last: ScreenPlace?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            watcher.watch(window?.windowScene) { [weak self] in self?.report() }
            report()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            report()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            report()
        }

        private func report() {
            guard let window else { return }
            let insets = window.safeAreaInsets
            let place = ScreenPlace(
                orientation: OrientationWatcher.orientation(of: self),
                insets: EdgeInsets(top: insets.top, leading: insets.left, bottom: insets.bottom, trailing: insets.right))
            guard place != last, place.orientation != .unknown else { return }
            last = place
            // Never in the middle of a layout pass.
            Task { @MainActor in changed?(place) }
        }
    }
}
