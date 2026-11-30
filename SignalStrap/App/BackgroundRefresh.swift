import Foundation
import WatchKit

/// Schedules watchOS background app-refresh tasks. This is how the companion
/// catches up on messages without being open: the system periodically grants the
/// app a short background window, we open the Signal socket, drain the queue, and
/// reschedule. The cadence is a *request* — watchOS decides actual timing based on
/// budget (more frequent while charging / with an active complication), so this is
/// delayed catch-up, not real-time push.
enum BackgroundRefreshScheduler {
    /// How far out to ask for the next refresh. watchOS clamps aggressively; this
    /// is a lower-bound hint.
    static let interval: TimeInterval = 15 * 60  // 15 minutes

    static func scheduleNext() {
        let fireDate = Date().addingTimeInterval(interval)
        WKApplication.shared().scheduleBackgroundRefresh(
            withPreferredDate: fireDate, userInfo: nil) { error in
            if let error {
                NSLog("SignalStrap: failed to schedule background refresh: \(error)")
            }
        }
    }
}

/// watchOS application delegate. Owns background-task handling: each granted
/// `WKApplicationRefreshBackgroundTask` triggers a one-shot message drain, then
/// reschedules the next refresh and reports completion to the system.
final class AppDelegate: NSObject, WKApplicationDelegate {

    func applicationDidFinishLaunching() {
        // Prime the first refresh; subsequent ones are chained as each task fires.
        BackgroundRefreshScheduler.scheduleNext()
    }

    func handle(_ backgroundTasks: Set<WKRefreshBackgroundTask>) {
        for task in backgroundTasks {
            switch task {
            case let refresh as WKApplicationRefreshBackgroundTask:
                Task { @MainActor in
                    await AppState.shared.performBackgroundFetch()
                    // Always chain the next window before completing this one.
                    BackgroundRefreshScheduler.scheduleNext()
                    refresh.setTaskCompletedWithSnapshot(false)
                }
            default:
                task.setTaskCompletedWithSnapshot(false)
            }
        }
    }
}
