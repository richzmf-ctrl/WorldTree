import SwiftUI
import WorldTreeKit

@main
struct WorldFamilyTreeDNAApp: App {
    @StateObject private var model = AppModel.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        BackgroundResearch.register()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .tint(Theme.gold)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                if model.store.boolSetting("security.faceID") { model.locked = true }
                model.stopResearch()
                BackgroundResearch.schedule()
            case .active:
                model.refresh()
            default:
                break
            }
        }
    }
}

/// Navigation targets shared by every tab.
enum Route: Hashable {
    case person(String)
    case famous(String)
    case match(String)
    case mission(String)
    case thruLines(String)
    case fameEngine(FameEngine)
    case screen(Screen)
}

enum Screen: String, Hashable, CaseIterable, Identifiable {
    case fameLines, thruLines, dna, chromosomes, relationshipCalculator, biologicalFamily, ancestorRecovery
    case discoveryCenter, timeMachine, atlas, vault, evidence, researchHistory, importExport, modelManager, settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .fameLines: return "FameLines"
        case .thruLines: return "ThruLines AI"
        case .dna: return "DNA Intelligence"
        case .chromosomes: return "Chromosome Browser"
        case .relationshipCalculator: return "Relationship Calculator"
        case .biologicalFamily: return "Biological & Adoptive Family"
        case .ancestorRecovery: return "Ancestor Recovery"
        case .discoveryCenter: return "Discovery Center"
        case .timeMachine: return "Time Machine"
        case .atlas: return "Migration Atlas"
        case .vault: return "Family Vault"
        case .evidence: return "Evidence Center"
        case .researchHistory: return "Research History"
        case .importExport: return "GEDCOM Import & Export"
        case .modelManager: return "On-Device Models"
        case .settings: return "Settings & Privacy"
        }
    }
    var symbol: String {
        switch self {
        case .fameLines: return "star.circle"
        case .thruLines: return "point.3.connected.trianglepath.dotted"
        case .dna: return "allergens"
        case .chromosomes: return "chart.bar.xaxis"
        case .relationshipCalculator: return "function"
        case .biologicalFamily: return "figure.2.and.child.holdinghands"
        case .ancestorRecovery: return "magnifyingglass.circle"
        case .discoveryCenter: return "binoculars"
        case .timeMachine: return "clock.arrow.circlepath"
        case .atlas: return "map"
        case .vault: return "lock.doc"
        case .evidence: return "checkmark.seal"
        case .researchHistory: return "clock.badge.checkmark"
        case .importExport: return "arrow.up.arrow.down.square"
        case .modelManager: return "cpu"
        case .settings: return "gearshape"
        }
    }
}

extension View {
    /// Registers destinations for every `Route` inside a NavigationStack.
    func withRoutes() -> some View {
        navigationDestination(for: Route.self) { route in
            switch route {
            case .person(let id): PersonDetailView(personId: id)
            case .famous(let id): FamousDetailView(famousId: id)
            case .match(let id): MatchDetailView(matchId: id)
            case .mission(let id): MissionDetailView(missionId: id)
            case .thruLines(let id): ThruLinesAnalysisView(matchId: id)
            case .fameEngine(let e): FameEngineView(engine: e)
            case .screen(let s): ScreenView(screen: s)
            }
        }
    }
}

struct ScreenView: View {
    let screen: Screen
    var body: some View {
        switch screen {
        case .fameLines: FameLinesView()
        case .thruLines: ThruLinesView()
        case .dna: DNACenterView()
        case .chromosomes: ChromosomeBrowserView(matchFilter: nil)
        case .relationshipCalculator: RelationshipCalculatorView()
        case .biologicalFamily: BiologicalFamilyView()
        case .ancestorRecovery: AncestorRecoveryView()
        case .discoveryCenter: DiscoveryCenterView()
        case .timeMachine: TimeMachineView()
        case .atlas: MigrationAtlasView()
        case .vault: FamilyVaultView()
        case .evidence: EvidenceCenterView()
        case .researchHistory: ResearchHistoryView()
        case .importExport: ImportExportView()
        case .modelManager: ModelManagerView()
        case .settings: SettingsView()
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @State private var tab = 0

    var body: some View {
        ZStack {
            if model.store.setting("onboarding.done") == nil {
                OnboardingView()
            } else {
                TabView(selection: $tab) {
                    NavigationStack { HomeView(tab: $tab).withRoutes() }
                        .tabItem { Label("Home", systemImage: "house") }.tag(0)
                    NavigationStack { FamilyTreeView().withRoutes() }
                        .tabItem { Label("Family Tree", systemImage: "tree") }.tag(1)
                    NavigationStack { JarvisView().withRoutes() }
                        .tabItem { Label("J.A.R.V.I.S.", systemImage: "sparkles") }.tag(2)
                    NavigationStack { DiscoverView().withRoutes() }
                        .tabItem { Label("Discover", systemImage: "globe.americas") }.tag(3)
                    NavigationStack { LibraryView().withRoutes() }
                        .tabItem { Label("Library", systemImage: "books.vertical") }.tag(4)
                }
            }
            if model.locked { LockView() }
        }
        .alert("Something went wrong", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.errorMessage ?? "") }
        .preferredColorScheme(colorScheme)
    }

    var colorScheme: ColorScheme? {
        switch model.store.setting("appearance") { case "dark": return .dark; case "light": return .light; default: return nil }
    }
}

struct LockView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        ZStack {
            Theme.heroGradient.ignoresSafeArea()
            VStack(spacing: 18) {
                Image(systemName: "lock.shield").font(.system(size: 56)).foregroundStyle(Theme.gold)
                Text("WorldFamilyTree DNA is locked").font(.title3.weight(.semibold)).foregroundStyle(.white)
                Button("Unlock with \(Biometrics.kindLabel)") { unlock() }
                    .buttonStyle(PrimaryButtonStyle()).frame(maxWidth: 280)
            }
        }
        .task { unlock() }
    }
    func unlock() {
        Task {
            if await Biometrics.authenticate(reason: "Unlock your family records") { model.locked = false }
        }
    }
}
