import SwiftUI
import UIKit

/// Which ways the screen may turn. The app delegate asks `allowed`; the
/// camera narrows it to one while it records (T16.18), and to those of the
/// chosen shape (T16.43).
@MainActor
enum ScreenOrientation {
    private(set) static var allowed: UIInterfaceOrientationMask = .allButUpsideDown

    /// While it records.
    private static var locked: UIInterfaceOrientation?
    /// Of the shape: lying down or upright.
    private static var isLandscapeKept: Bool?

    /// `nil` = free again.
    /// - Parameter isTurning: the screen is not on that side yet.
    static func lock(to orientation: UIInterfaceOrientation?, isTurning: Bool = false) {
        locked = orientation
        update()
        if isTurning { turn(to: allowed) }
    }

    /// Lying down (both ways) or upright, however the phone is held; `nil` =
    /// free again. A lock comes first.
    /// - Parameter held: how the phone is held, in degrees as for `rotation`.
    static func keep(landscape: Bool?, held: Int?) {
        let wasKept = isLandscapeKept != nil
        isLandscapeKept = landscape
        update()
        guard locked == nil else { return }
        if landscape != nil {
            // Asked again until it turns: lost while something else is opening.
            turn(to: allowed)
        } else if wasKept, let held {
            // With the turning of iOS locked it would stay as it is.
            turn(to: mask(orientation(held)).intersection(allowed))
        }
    }

    private static var scenes: [UIWindowScene] {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    }

    private static func turn(to wanted: UIInterfaceOrientationMask) {
        guard !wanted.isEmpty else { return }
        for scene in scenes where !wanted.contains(mask(scene.effectiveGeometry.interfaceOrientation)) {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: wanted))
        }
    }

    private static func update() {
        let kept: UIInterfaceOrientationMask =
            isLandscapeKept.map { $0 ? .landscape : .portrait } ?? .allButUpsideDown
        let wanted = locked.map(mask) ?? kept
        guard wanted != allowed else { return }
        allowed = wanted
        for scene in scenes {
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

    /// The way back of `rotation`.
    static func orientation(_ rotation: Int) -> UIInterfaceOrientation {
        switch rotation {
        case 0: .landscapeRight
        case 180: .landscapeLeft
        case 270: .portraitUpsideDown
        default: .portrait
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
