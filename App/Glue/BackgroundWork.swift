import BackgroundTasks
import CutmanAppModel
import UIKit

/// The time iOS gives the app while it is not on screen (T16.13), used for
/// `AppModel.backgroundWake`: catch up the new recordings, prepare them,
/// hand their parts to the background session.
///
/// - the seconds after the user leaves the app (`beginBackgroundTask`);
/// - every wake of the background session (a part ended), same;
/// - a background refresh (`BGAppRefreshTask`), when iOS decides: at the
///   earliest `refreshAfter` after it was asked, often later, never after
///   the user force-quit the app.
///
/// Nothing here needs a capability: `UIBackgroundModes` `fetch` and
/// `BGTaskSchedulerPermittedIdentifiers` are Info.plist keys (project.yml),
/// which the Personal Team signs.
enum BackgroundWork {
    static let refreshIdentifier = "com.artiomivanov.cutmanai.refresh"
    static let refreshAfter: TimeInterval = 15 * 60

    /// At launch, before `didFinishLaunching` returns (iOS requires it).
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshIdentifier, using: .main) { task in
            run(RefreshTask(task)) {
                await MainActor.run { scheduleRefresh() }
                guard let model = await AppLaunch.model else { return }
                await model.backgroundWake(timeLeft: { BackgroundWork.grantTimeLeft() })
            }
        }
    }

    /// Asks iOS for a background refresh (replaces an earlier request).
    @MainActor
    static func scheduleRefresh() {
        guard let model = AppLaunch.model, model.record != nil, model.usesRegia else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: refreshIdentifier)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: refreshIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: refreshAfter)
        // Refused on the simulator and when the user turned off «Aggiorna
        // app in background»: then only the background session and the
        // foreground wake the queue.
        try? BGTaskScheduler.shared.submit(request)
    }

    /// The user left the app (or iOS woke it for its background session):
    /// one background wake, inside a background task so iOS does not
    /// suspend the app in the middle of it.
    ///
    /// `first`: what must end before the queue is looked at (the camera
    /// closing its last file).
    @MainActor
    static func wakeWithBackgroundTime(_ model: AppModel, after first: @escaping @MainActor () async -> Void = {}) {
        runInGrant(BackgroundGrant()) {
            await first()
            await model.backgroundWake(timeLeft: { grantTimeLeft() })
        }
        scheduleRefresh()
    }

    /// `work` inside `grant`: iOS saying the time is up cancels it (what it
    /// did is saved; the next wake goes on from there) and ends the grant;
    /// otherwise the grant ends with the work (internal for the tests).
    @MainActor
    static func runInGrant(_ grant: any WakeGrant, _ work: @escaping @MainActor () async -> Void) {
        // Starts after this function returns (the main actor is busy), so
        // the grant has begun by then.
        let running = Task { @MainActor in
            await work()
            grant.end()
        }
        grant.begin {
            running.cancel()
            grant.end()
        }
    }

    /// What is left of the time iOS gives in the background; in front (no
    /// limit) an hour.
    @MainActor
    static func grantTimeLeft() -> Duration {
        let seconds = UIApplication.shared.backgroundTimeRemaining
        return seconds.isFinite && seconds < 3600 ? .seconds(max(seconds, 0)) : .seconds(3600)
    }

    /// A background refresh: `work` runs; the task is completed once, when
    /// `work` ends or when iOS says the time is up (internal for the tests).
    static func run(_ task: any RefreshTaskHandle, _ work: @escaping @Sendable () async -> Void) {
        let once = CompletionOnce(task)
        let running = Task {
            await work()
            once.complete(success: true)
        }
        task.setExpirationHandler {
            running.cancel()
            once.complete(success: false)
        }
    }
}

/// What `BackgroundWork.run` needs of a `BGTask` (a fake in the tests: iOS
/// gives no way to make one).
protocol RefreshTaskHandle: Sendable {
    func setExpirationHandler(_ handler: @escaping @Sendable () -> Void)
    func setTaskCompleted(success: Bool)
}

/// A `BGTask`. @unchecked: iOS's object is used only through these two
/// calls, both thread-safe by its documentation.
private struct RefreshTask: RefreshTaskHandle, @unchecked Sendable {
    let task: BGTask

    init(_ task: BGTask) {
        self.task = task
    }

    func setExpirationHandler(_ handler: @escaping @Sendable () -> Void) {
        task.expirationHandler = handler
    }

    func setTaskCompleted(success: Bool) {
        task.setTaskCompleted(success: success)
    }
}

/// `setTaskCompleted` exactly once (calling it twice is an error for iOS).
private final class CompletionOnce: @unchecked Sendable {
    // @unchecked: `done` is touched only under `lock`.
    private let lock = NSLock()
    private var done = false
    private let task: any RefreshTaskHandle

    init(_ task: any RefreshTaskHandle) {
        self.task = task
    }

    func complete(success: Bool) {
        let first = lock.withLock { () -> Bool in
            defer { done = true }
            return !done
        }
        if first { task.setTaskCompleted(success: success) }
    }
}

/// The time iOS gives for one wake (a fake in the tests).
@MainActor
protocol WakeGrant: AnyObject {
    /// Begins it; iOS calls `onExpiry` (on the main thread) when it is up.
    func begin(onExpiry: @escaping @MainActor () -> Void)
    /// Ends it; a second call does nothing.
    func end()
}

/// One `beginBackgroundTask`, ended once.
@MainActor
private final class BackgroundGrant: WakeGrant {
    var id: UIBackgroundTaskIdentifier = .invalid

    func begin(onExpiry: @escaping @MainActor () -> Void) {
        id = UIApplication.shared.beginBackgroundTask(withName: "cutman.background-wake") {
            MainActor.assumeIsolated { onExpiry() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
