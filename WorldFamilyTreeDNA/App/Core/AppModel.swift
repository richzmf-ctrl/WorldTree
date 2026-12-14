import Foundation
import SwiftUI
import WorldTreeKit
import Network
import UserNotifications

/// Shared app state. The engine (WorldTreeKit) owns all data; this object opens the database, runs missions in the
/// foreground and in iOS-granted background windows, and exposes a `revision` counter that views observe to reload.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    let store: WorldStore
    let http: ResearchHTTP
    let missions: MissionEngine
    let jarvis: Jarvis
    let paths: AppPaths

    @Published var revision = 0
    @Published var rootId: String?
    @Published var locked = false
    @Published var errorMessage: String?
    @Published var researchRunning = false
    @Published var lastResearchSummary: String?
    @Published var networkAvailable = true
    @Published var startupError: String?

    private var researchTask: Task<Void, Never>?
    private let monitor = NWPathMonitor()

    init() {
        paths = AppPaths()
        if ProcessInfo.processInfo.arguments.contains("-uiTestingFreshStart") {
            // UI tests start from an empty database so the onboarding flow is exercised every time.
            for ext in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: paths.database.path + ext) }
        }
        var opened: WorldStore
        var startupProblem: String?
        do {
            opened = try WorldStore(path: paths.database.path)
        } catch {
            startupProblem = "The database could not be opened (\(error)). A temporary in-memory database is being used; nothing will be saved."
            opened = try! WorldStore.inMemory()
        }
        store = opened
        paths.protectDatabaseFiles()
        http = ResearchHTTP(store: opened)
        let engine = MissionEngine(store: opened, http: http, policy: AppModel.resourcePolicy())
        engine.naraAPIKey = Keychain.string(for: Keychain.naraKey)
        missions = engine
        jarvis = Jarvis(store: opened, missions: engine, wikidata: WikidataClient(http: http))
        rootId = opened.setting("root.person")
        startupError = startupProblem
        locked = opened.boolSetting("security.faceID")
        _ = try? opened.recoverInterruptedMissions()
        let monitor = self.monitor
        monitor.pathUpdateHandler = { [weak self] path in
            let ok = path.status == .satisfied
            NetworkFlag.available = ok
            Task { @MainActor in self?.networkAvailable = ok }
        }
        monitor.start(queue: DispatchQueue(label: "wft.network"))
        warmDNAModel()
    }

    // MARK: Helpers

    func refresh() { revision &+= 1 }

    /// Runs a throwing action and shows its error to the user instead of failing silently.
    func perform(_ action: () throws -> Void) {
        do { try action(); refresh() } catch { errorMessage = describe(error) }
    }

    func describe(_ error: Error) -> String {
        if let e = error as? StoreError { return e.description }
        if let e = error as? ResearchError { return e.description }
        return error.localizedDescription
    }

    /// Runs heavy engine work off the main thread.
    func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async -> Result<T, Error> {
        await Task.detached(priority: .userInitiated) { Result { try work() } }.value
    }

    var onlineResearch: Bool {
        get { store.boolSetting("research.online") }
        set { try? store.setSetting("research.online", newValue ? "1" : "0"); refresh() }
    }

    var rootPerson: Person? { rootId.flatMap { try? store.person($0) } }

    func setRoot(_ personId: String) {
        perform {
            try store.setSetting("root.person", personId)
            if let p = try store.person(personId) { try store.setRoot(treeId: p.treeId, personId: personId) }
            rootId = personId
        }
    }

    // MARK: Research (foreground)

    nonisolated static func resourcePolicy() -> ResourcePolicy {
        ResourcePolicy(pauseReason: {
            if ProcessInfo.processInfo.isLowPowerModeEnabled { return "Low Power Mode is on" }
            switch ProcessInfo.processInfo.thermalState {
            case .serious, .critical: return "the device is too warm"
            default: return nil
            }
        }, networkAvailable: { NetworkFlag.available })
    }

    /// Works through queued missions while the app is open. Stops when the queue is empty, the app leaves the
    /// foreground or the device asks for a pause (Low Power Mode, heat).
    func startResearch() {
        guard researchTask == nil else { return }
        researchRunning = true
        let engine = missions
        researchTask = Task { [weak self] in
            var total = 0
            while !Task.isCancelled {
                let n = await engine.run(until: Date().addingTimeInterval(20))
                total += n
                await MainActor.run { self?.refresh() }
                if n == 0 { break }
            }
            await MainActor.run {
                self?.researchRunning = false
                self?.researchTask = nil
                self?.lastResearchSummary = total == 0 ? "Nothing could run right now (no queued work, online research off, or paused)." : "Ran \(total) research step(s)."
                self?.deliverNotifications()
                self?.refresh()
            }
        }
    }

    func stopResearch() {
        researchTask?.cancel()
        researchTask = nil
        researchRunning = false
    }

    // MARK: Notifications (only for real findings stored by the engine)

    func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            Task { @MainActor in
                try? AppModel.shared.store.setSetting("notifications.enabled", granted ? "1" : "0")
                AppModel.shared.refresh()
            }
        }
    }

    func deliverNotifications() {
        Self.deliverNotifications(store: store)
    }

    nonisolated static func deliverNotifications(store: WorldStore) {
        guard store.boolSetting("notifications.enabled"), let pending = try? store.undeliveredNotifications() else { return }
        for n in pending.prefix(10) {
            let content = UNMutableNotificationContent()
            content.title = n.title
            content.body = n.body
            content.sound = .default
            let req = UNNotificationRequest(identifier: n.id, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(req)
            try? store.markNotificationDelivered(n.id)
        }
    }

    // MARK: DNA model cache

    func warmDNAModel() {
        let store = self.store
        let model = SharedDNAModel.shared
        Task.detached(priority: .utility) {
            let url = AppPaths().dnaModelCache(key: model.cacheKey)
            if let data = try? Data(contentsOf: url), model.importCache(data) >= SharedDNAModel.catalog.count { return }
            model.warmUp()
            try? model.exportCache().write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            _ = store
        }
    }

    // MARK: Deletion

    func deleteAllData() {
        perform {
            stopResearch()
            try store.deleteAllData()
            try paths.deleteVaultAndDNAFiles()
            Keychain.delete(Keychain.naraKey)
            Keychain.delete(Keychain.vaultKey)
            rootId = nil
        }
    }
}

/// Network reachability readable from background threads.
final class NetworkFlag: @unchecked Sendable {
    static let shared = NetworkFlag()
    private let lock = NSLock()
    private var value = true
    static var available: Bool {
        get { shared.lock.lock(); defer { shared.lock.unlock() }; return shared.value }
        set { shared.lock.lock(); shared.value = newValue; shared.lock.unlock() }
    }
}

/// File locations. Everything lives in Application Support with iOS Data Protection; vault documents and raw DNA
/// genotypes are additionally encrypted with AES-GCM using a key kept in the Keychain (this device only).
struct AppPaths {
    let base: URL
    init() {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        base = support.appendingPathComponent("WorldFamilyTreeDNA", isDirectory: true)
        for dir in [base, vault, dna, exports] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                    attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = false
        var b = base
        try? b.setResourceValues(values)
    }
    var database: URL { base.appendingPathComponent("world.sqlite") }
    var vault: URL { base.appendingPathComponent("Vault", isDirectory: true) }
    var dna: URL { base.appendingPathComponent("DNA", isDirectory: true) }
    var exports: URL { FileManager.default.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true) }
    func dnaModelCache(key: String) -> URL { base.appendingPathComponent("\(key).bin") }

    /// The database must stay readable in background windows after the first unlock, so it uses
    /// "complete until first user authentication"; documents and DNA files are encrypted separately.
    func protectDatabaseFiles() {
        for ext in ["", "-wal", "-shm"] {
            let path = database.path + ext
            if FileManager.default.fileExists(atPath: path) {
                try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: path)
            }
        }
    }

    func deleteVaultAndDNAFiles() throws {
        let fm = FileManager.default
        for dir in [vault, dna] {
            for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] { try fm.removeItem(at: f) }
        }
    }
}
