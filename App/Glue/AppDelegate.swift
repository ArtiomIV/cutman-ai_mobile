import CutmanAppModel
import CutmanTransfer
import UIKit

/// What the app delegate needs of the SwiftUI app: the live model (nil for
/// fixtures and screenshots, which never touch the background session).
@MainActor
enum AppLaunch {
    static var model: AppModel?

    /// iOS launched or woke the app with no screen (its background session
    /// has events): the model opens the regia's session and the queue, so
    /// the parts' ends are handled, then catches up and runs the queue once
    /// (`BackgroundWork`). Its loops wait for the foreground
    /// (`setActive(false)`); the scene makes it active when it appears.
    static func startInBackground() {
        guard let model else { return }
        model.setActive(false)
        BackgroundWork.wakeWithBackgroundTime(model)
    }
}

/// The background session's side of the app life cycle (T16.13).
final class AppDelegate: NSObject, UIApplicationDelegate {
    /// A completion handler of iOS is never kept longer than this, even if
    /// an event is never handled: iOS kills an app that keeps it too long.
    nonisolated static let eventsBound: TimeInterval = 25

    func application(
        _ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        // Always, and first: iOS requires every BGTask identifier of the
        // Info.plist to be registered before launch ends.
        BackgroundWork.register()
        guard AppLaunch.model != nil else { return true }
        // Re-created at every launch: it reattaches the tasks iOS kept.
        LiveBackgroundSession.shared.activate()
        if application.applicationState == .background {
            AppLaunch.startInBackground()
        }
        return true
    }

    /// The camera keeps the screen as it is while it records.
    func application(
        _ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        ScreenOrientation.allowed
    }

    func application(
        _ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard identifier == LiveBackgroundSession.identifier, AppLaunch.model != nil else {
            completionHandler()
            return
        }
        let handler = MainThreadHandler(completionHandler)
        let session = LiveBackgroundSession.shared
        let ticket = session.tracker.add { handler.call() }
        session.activate()
        if application.applicationState == .background {
            AppLaunch.startInBackground()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.eventsBound) {
            session.tracker.fire(through: ticket)
        }
    }
}

/// iOS's completion handler, called once, on the main thread (as iOS asks).
private final class MainThreadHandler: @unchecked Sendable {
    // @unchecked: `handler` is read and cleared only on the main thread.
    private var handler: (() -> Void)?

    init(_ handler: @escaping () -> Void) {
        self.handler = handler
    }

    func call() {
        DispatchQueue.main.async {
            let handler = self.handler
            self.handler = nil
            handler?()
        }
    }
}
