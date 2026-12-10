import Foundation
import UserNotifications
import BackgroundTasks

/// Live updates from headquarters over a pinned WebSocket (/api/live). Reconnects with backoff.
@MainActor
final class LiveFeed: ObservableObject {
    @Published var events: [ActivityEvent] = []
    @Published var connected = false
    @Published var researchPaused = false
    @Published var lastHeartbeat: Date?
    @Published var stats: [String: Int] = [:]

    private var task: URLSessionWebSocketTask?
    private var loop: Task<Void, Never>?

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            var delay: UInt64 = 1
            while !Task.isCancelled {
                guard let self else { return }
                await self.loadInitial()
                await self.runSocket()
                self.connected = false
                try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                delay = min(delay * 2, 30)
            }
        }
    }

    func stop() {
        loop?.cancel(); loop = nil
        task?.cancel(with: .goingAway, reason: nil); task = nil
        connected = false
    }

    private func loadInitial() async {
        if let recent: [ActivityEvent] = try? await APIClient.shared.fetch("api/activity", query: ["limit": "150"]) {
            events = recent
            if let maxId = recent.map(\.id).max() { Notifier.lastSeenId = max(Notifier.lastSeenId, maxId) }
        }
    }

    private func runSocket() async {
        guard APIClient.shared.isPaired, let req = APIClient.shared.webSocketRequest() else { return }
        let t = APIClient.shared.session.webSocketTask(with: req)
        task = t
        t.resume()
        while !Task.isCancelled {
            do {
                let msg = try await t.receive()
                let data: Data
                switch msg {
                case .data(let d): data = d
                case .string(let s): data = Data(s.utf8)
                @unknown default: continue
                }
                guard let m = try? JSONDecoder().decode(LiveMessage.self, from: data) else { continue }
                connected = true
                switch m.type {
                case "hello": if let s = m.stats { stats = s }
                case "heartbeat": lastHeartbeat = Date(); researchPaused = m.paused ?? researchPaused
                case "activity":
                    if let e = m.event {
                        events.insert(e, at: 0)
                        if events.count > 500 { events.removeLast(events.count - 500) }
                        Notifier.handle(e)
                    }
                default: break
                }
            } catch {
                return
            }
        }
    }
}

/// Local notifications for important headquarters events (research completed, new FameLine found).
enum Notifier {
    static var lastSeenId: Int {
        get { UserDefaults.standard.integer(forKey: "live.lastSeenId") }
        set { UserDefaults.standard.set(newValue, forKey: "live.lastSeenId") }
    }

    static let notifyKinds: Set<String> = ["run.completed.notify", "famelines.line", "run.failed", "hq.error"]

    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    static func handle(_ e: ActivityEvent) {
        guard e.id > lastSeenId else { return }
        lastSeenId = e.id
        guard notifyKinds.contains(e.kind), UserDefaults.standard.object(forKey: "notify.enabled") as? Bool ?? true else { return }
        let c = UNMutableNotificationContent()
        c.title = e.kind == "famelines.line" ? "New FameLine" : "WorldFamilyTree · \(e.department)"
        c.body = e.message
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "evt-\(e.id)", content: c, trigger: nil))
    }

    // MARK: background refresh (iOS decides when it runs; HQ keeps researching regardless)
    static let refreshId = "com.zmftechnologies.worldfamilytree.refresh"

    static func registerBackgroundRefresh() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshId, using: nil) { task in
            guard let task = task as? BGAppRefreshTask else { return }
            scheduleBackgroundRefresh()
            let work = Task {
                let after = lastSeenId
                if let events: [ActivityEvent] = try? await APIClient.shared.fetch("api/activity", query: ["after": String(after), "limit": "200"]) {
                    for e in events.sorted(by: { $0.id < $1.id }) { handle(e) }
                }
                task.setTaskCompleted(success: true)
            }
            task.expirationHandler = { work.cancel() }
        }
    }

    static func scheduleBackgroundRefresh() {
        let r = BGAppRefreshTaskRequest(identifier: refreshId)
        r.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }
}
