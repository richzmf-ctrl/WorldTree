import SwiftUI

@main
struct WorldFamilyTreeApp: App {
    @StateObject private var state = AppState()
    @StateObject private var live = LiveFeed()
    @Environment(\.scenePhase) private var phase

    init() {
        Notifier.registerBackgroundRefresh()
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if state.paired { RootTabs() } else { StandaloneTabs() }
            }
            .environmentObject(state)
            .environmentObject(live)
            .preferredColorScheme(.dark)
            .tint(Palette.accent)
            .onChange(of: phase) { _, p in
                switch p {
                case .active: if state.paired { live.start(); Task { await state.refreshPerspective() } }
                case .background: live.stop(); Notifier.scheduleBackgroundRefresh()
                default: break
                }
            }
            .onChange(of: state.paired) { _, paired in
                if paired { live.start(); Notifier.requestPermission() } else { live.stop() }
            }
        }
    }
}

/// App-wide state: pairing, access level and the CURRENT PERSPECTIVE (stored per device on HQ).
@MainActor
final class AppState: ObservableObject {
    @Published var paired = APIClient.shared.isPaired
    @Published var accessLevel = UserDefaults.standard.string(forKey: "hq.access") ?? "viewer"
    @Published var perspectiveId: String?
    @Published var perspectiveName: String?
    @Published var rootPersonId: String?
    @Published var selectedTab = 0
    @Published var offline = false

    var isOwner: Bool { accessLevel == "owner" }
    var isOwnPerspective: Bool { perspectiveId == nil || perspectiveId == rootPersonId }

    func didPair(_ r: PairResponse) {
        accessLevel = r.accessLevel
        rootPersonId = r.rootPersonId
        paired = true
        Task { await refreshPerspective() }
    }

    func unpair() {
        APIClient.shared.unpair()
        paired = false
    }

    func refreshPerspective() async {
        do {
            let (p, cached): (PerspectiveResponse, Bool) = try await APIClient.shared.get("api/perspective")
            perspectiveId = p.perspectiveId ?? p.rootPersonId
            perspectiveName = p.perspectiveName
            rootPersonId = p.rootPersonId
            offline = cached
        } catch APIError.http(401, _) {
            unpair()
        } catch { offline = true }
    }

    /// Switches the perspective used for relationship labels. Never alters stored data.
    func setPerspective(_ personId: String?) async {
        struct Body: Encodable { let personId: String? }
        if let r: PerspectiveResponse = try? await APIClient.shared.send("POST", "api/perspective", body: Body(personId: personId)) {
            perspectiveId = r.perspectiveId
            perspectiveName = r.perspectiveName
        }
        await refreshPerspective()
    }
}

enum Palette {
    static let accent = Color(red: 0.35, green: 0.85, blue: 0.65)
    static let card = Color(white: 0.12)

    static func category(_ c: String) -> Color {
        switch c {
        case "public_figure": return .orange
        case "historical": return Color(red: 0.85, green: 0.7, blue: 0.4)
        case "friend", "social": return .cyan
        case "family", "private": return accent
        case "legendary", "mythological", "traditional": return .purple
        case "fictional": return .pink
        default: return .gray
        }
    }

    static func status(_ s: String) -> Color {
        switch s {
        case "verified": return .green
        case "unverified": return .yellow
        case "proposed": return .orange
        case "disputed": return .red
        default: return .gray
        }
    }
}

struct RootTabs: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        TabView(selection: $state.selectedTab) {
            HomeView().tabItem { Label("HOME", systemImage: "house") }.tag(0)
            ThruLinesView().tabItem { Label("THRULINES", systemImage: "tree") }.tag(8)
            WorldTreeView().tabItem { Label("WORLD TREE", systemImage: "point.3.connected.trianglepath.dotted") }.tag(1)
            PeopleView().tabItem { Label("PEOPLE", systemImage: "person.2") }.tag(2)
            ConnectionsView().tabItem { Label("CONNECTIONS", systemImage: "link") }.tag(3)
            JarvisView().tabItem { Label("JARVIS", systemImage: "brain") }.tag(4)
            LiveView().tabItem { Label("LIVE", systemImage: "dot.radiowaves.left.and.right") }.tag(5)
            EvolutionView().tabItem { Label("EVOLUTION", systemImage: "wand.and.stars") }.tag(6)
            SettingsView().tabItem { Label("SETTINGS", systemImage: "gearshape") }.tag(7)
        }
    }
}

/// Without a headquarters PC the app still works: ThruLines runs entirely on the iPhone.
struct StandaloneTabs: View {
    var body: some View {
        TabView {
            ThruLinesView().tabItem { Label("THRULINES", systemImage: "tree") }
            PairingView().tabItem { Label("CONNECT PC", systemImage: "desktopcomputer") }
        }
    }
}

/// "CURRENT PERSPECTIVE: X" banner with a one-tap return to the user's own perspective.
struct PerspectiveBanner: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("CURRENT PERSPECTIVE").font(.caption2).foregroundStyle(.secondary)
                Text(state.perspectiveName ?? "not set").font(.subheadline.bold())
            }
            Spacer()
            if !state.isOwnPerspective {
                Button("Return to My Perspective") { Task { await state.setPerspective(nil) } }
                    .buttonStyle(.borderedProminent).font(.caption)
            }
            if state.offline { Image(systemName: "wifi.slash").foregroundStyle(.orange) }
        }
        .padding(10)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
    }
}
