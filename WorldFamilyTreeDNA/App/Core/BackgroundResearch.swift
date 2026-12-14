import Foundation
import BackgroundTasks
import WorldTreeKit

/// Background research within the limits iOS sets. iOS decides when (and whether) these tasks run — typically while
/// the phone is charging and idle for processing tasks, and briefly from time to time for refresh tasks. Each run
/// continues missions from their saved cursors and stops cleanly when iOS ends the window.
enum BackgroundResearch {
    static let processingId = "com.zmftechnologies.worldfamilytreedna.research"
    static let refreshId = "com.zmftechnologies.worldfamilytreedna.refresh"

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: processingId, using: nil) { task in
            handle(task, budget: 25 * 60)
        }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshId, using: nil) { task in
            handle(task, budget: 25)
        }
    }

    static func schedule() {
        let p = BGProcessingTaskRequest(identifier: processingId)
        p.requiresNetworkConnectivity = true
        p.requiresExternalPower = false
        p.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(p)
        let r = BGAppRefreshTaskRequest(identifier: refreshId)
        r.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }

    private static func handle(_ task: BGTask, budget: TimeInterval) {
        schedule()
        let work = Task.detached(priority: .background) {
            let path = AppPaths().database.path
            guard let store = try? WorldStore(path: path) else { task.setTaskCompleted(success: false); return }
            let http = ResearchHTTP(store: store)
            let engine = MissionEngine(store: store, http: http, policy: AppModel.resourcePolicy())
            engine.naraAPIKey = Keychain.string(for: Keychain.naraKey)
            _ = try? store.recoverInterruptedMissions()
            let steps = await engine.run(until: Date().addingTimeInterval(budget))
            try? store.setSetting("background.lastRun", ISO8601DateFormatter().string(from: Date()) + " · \(steps) step(s)")
            AppModel.deliverNotifications(store: store)
            task.setTaskCompleted(success: true)
        }
        task.expirationHandler = { work.cancel() }
    }
}
