// M0 spike (T16.2), THROWAWAY: app entry, app delegate, launch-argument automation.
import Photos
import SwiftUI
import UIKit

@main
struct SpikeApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    private var observers: [NSObjectProtocol] = []
    private var refresher: Timer?
    private var lastTick = Date()

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // With the SwiftUI scene lifecycle applicationState is `.background`
        // here even for a normal launch (no scene yet): it is read again on the
        // next turn of the main loop, and every second while the app runs.
        AppStateBox.shared.set("launching")
        let keys = launchOptions?.keys.map(\.rawValue).joined(separator: " ") ?? ""
        EventLog.shared.log(
            "launch", result: "state in didFinishLaunching: \(AppStateBox.name(application.applicationState))",
            detail: "options: \(keys.isEmpty ? "none" : keys); args: \(Automation.arguments.joined(separator: " "))")
        DispatchQueue.main.async {
            let state = AppStateBox.name(UIApplication.shared.applicationState)
            AppStateBox.shared.set(state)
            EventLog.shared.log("launch_state", result: state, detail: "first main-loop turn after launch")
        }
        // Also a suspension detector: the timer cannot fire while the app is
        // suspended, so a gap well over 1 s between two fires means iOS
        // suspended the app and has just resumed it.
        lastTick = Date()
        refresher = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [self] _ in
            MainActor.assumeIsolated {
                let now = Date()
                let gap = now.timeIntervalSince(lastTick)
                lastTick = now
                let state = AppStateBox.name(UIApplication.shared.applicationState)
                AppStateBox.shared.set(state)
                if gap > 3 {
                    EventLog.shared.log(
                        "resumed_after_gap", result: String(format: "%.1f s without running", gap),
                        detail: "the app was suspended (or the main thread blocked); now \(state)")
                }
            }
        }
        observeLifecycle()
        Uploader.shared.start()  // always: re-attaches to the background session
        Automation.run()
        return true
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        AppStateBox.shared.set(AppStateBox.name(application.applicationState))
        BackgroundCompletion.add(completionHandler)
        EventLog.shared.log(
            "bg_events_launch", result: "iOS woke the app for the session",
            detail: "id=\(identifier) handlers waiting=\(BackgroundCompletion.handlers.count)")
        Uploader.shared.start()
    }

    private func observeLifecycle() {
        let center = NotificationCenter.default
        let changes: [(Notification.Name, String?, String)] = [
            (UIApplication.didBecomeActiveNotification, "active", "app_active"),
            (UIApplication.willResignActiveNotification, "inactive", "app_will_resign"),
            (UIApplication.didEnterBackgroundNotification, "background", "app_background"),
            (UIApplication.willEnterForegroundNotification, "inactive", "app_will_foreground"),
            (UIApplication.willTerminateNotification, nil, "app_will_terminate"),
            (UIApplication.protectedDataWillBecomeUnavailableNotification, nil, "screen_locked_data_protected"),
            (UIApplication.protectedDataDidBecomeAvailableNotification, nil, "screen_unlocked_data_available"),
        ]
        for (name, state, event) in changes {
            observers.append(
                center.addObserver(forName: name, object: nil, queue: .main) { _ in
                    if let state { AppStateBox.shared.set(state) }
                    EventLog.shared.log(event)
                })
        }
    }
}

/// Launch arguments, for driving the app with `xcrun simctl launch` (no UI test):
///   --set-host H --set-port N --set-pin P --set-part-mb M   persist settings
///   --part-kb K                                              this launch's automated sends only: parts of
///                                                            K KiB (gallery: a small original in >= 3 parts)
///   --auto-test-connection                                   «Prova connessione»
///   --auto-synthetic-mb N                                    send a synthetic file of N MiB
///   --auto-send-latest-video                                 send the newest video of the library
///                                                            (PhotoKit original resource)
///   --auto-resume                                            «Riprendi» after 2 s
///   --auto-change-host H [--auto-change-port N] [--auto-change-after S]
///                                                            «Cambia indirizzo» after S s (default 2)
///   --auto-set-pin P --auto-set-pin-after S                  change the pin after S s (risk 1: refusal)
///   --auto-cancel-all-after S                                cancel every task after S s
///   --auto-exit-after S                                      exit(0) after S s
enum Automation {
    static let arguments = Array(ProcessInfo.processInfo.arguments.dropFirst())

    static func value(_ key: String) -> String? {
        guard let index = arguments.firstIndex(of: key), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    static func flag(_ key: String) -> Bool { arguments.contains(key) }

    @MainActor
    static func run() {
        if let host = value("--set-host") { Settings.host = host }
        if let port = value("--set-port").flatMap(Int.init) { Settings.port = port }
        if let pin = value("--set-pin") { Settings.pin = pin }
        if let part = value("--set-part-mb").flatMap(Int.init) { Settings.partMB = part }
        let partSize = value("--part-kb").flatMap(Int.init).map { $0 * 1024 } ?? Settings.partMB * 1_048_576
        let synthetic = value("--auto-synthetic-mb").flatMap(Int64.init)
        let changeHost = value("--auto-change-host")
        let changePort = value("--auto-change-port").flatMap(Int.init)
        let changeAfter = value("--auto-change-after").flatMap(Double.init) ?? 2
        let laterPin = value("--auto-set-pin")
        let laterPinAfter = value("--auto-set-pin-after").flatMap(Double.init)
        let cancelAfter = value("--auto-cancel-all-after").flatMap(Double.init)
        let exitAfter = value("--auto-exit-after").flatMap(Double.init)
        let testConnection = flag("--auto-test-connection")
        let resume = flag("--auto-resume")
        let latestVideo = flag("--auto-send-latest-video")
        guard arguments.contains(where: { $0.hasPrefix("--") }) else { return }
        EventLog.shared.log("automation", detail: arguments.joined(separator: " "))

        if let cancelAfter {
            Task.detached {
                try? await Task.sleep(for: .seconds(cancelAfter))
                await Uploader.shared.cancelAllTasks(reason: "automation after \(cancelAfter) s")
            }
        }
        if let laterPin, let laterPinAfter {
            Task.detached {
                try? await Task.sleep(for: .seconds(laterPinAfter))
                Settings.pin = laterPin
                EventLog.shared.log("pin_changed", detail: "automation after \(laterPinAfter) s: \(laterPin.prefix(8))...")
            }
        }
        if let changeHost {
            Task.detached {
                try? await Task.sleep(for: .seconds(changeAfter))
                await Uploader.shared.changeAddress(host: changeHost, port: changePort ?? Settings.port)
            }
        }
        if let exitAfter {
            Task.detached {
                try? await Task.sleep(for: .seconds(exitAfter))
                EventLog.shared.log("exit", detail: "automation after \(exitAfter) s")
                exit(0)
            }
        }
        Task.detached {
            if testConnection { _ = await ConnectionTest.run() }
            if resume {
                try? await Task.sleep(for: .seconds(2))
                await Uploader.shared.resumeAll(reason: "automation")
            }
            if let synthetic {
                await Uploader.shared.send(
                    .synthetic(bytes: synthetic * 1_048_576), partSize: partSize)
            }
            if latestVideo {
                let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                let options = PHFetchOptions()
                options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
                options.fetchLimit = 1
                guard let asset = PHAsset.fetchAssets(with: .video, options: options).firstObject else {
                    EventLog.shared.log("pick_failed", result: "no video in the library (access \(status.rawValue))")
                    return
                }
                await Uploader.shared.send(
                    .asset(localIdentifier: asset.localIdentifier), partSize: partSize)
            }
        }
    }
}

enum ConnectionTest {
    /// «Prova connessione»: a foreground GET /health with the pin check.
    static func run() async -> String {
        let host = Settings.host
        let port = Settings.port
        let started = Date()
        do {
            let (status, data) = try await ControlClient.shared.request("GET", host: host, port: port, path: "/health")
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            let text = "HTTP \(status) in \(ms) ms"
            EventLog.shared.log(
                "connection_test", http: status, result: status == 200 ? "ok" : "unexpected",
                detail: "\(host):\(port) \(ms) ms \(String(decoding: data.prefix(120), as: UTF8.self))")
            return status == 200 ? "Collegato: \(text)" : "Risposta inattesa: \(text)"
        } catch {
            EventLog.shared.log("connection_test", result: "failed", error: describe(error), detail: "\(host):\(port)")
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled {
                return "Rifiutato: l'impronta del server non corrisponde (vedi Registro)"
            }
            return "Errore: \(ns.localizedDescription) (\(ns.domain) \(ns.code))"
        }
    }
}
