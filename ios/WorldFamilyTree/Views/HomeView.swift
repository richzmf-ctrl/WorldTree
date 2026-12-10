import SwiftUI

struct HomeView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var live: LiveFeed
    @State private var stats: StatsResponse?
    @State private var system: SystemResponse?
    @State private var runs: [ResearchRun] = []
    @State private var cached = false
    @State private var error: String?

    private let order: [(String, String)] = [
        ("individuals", "People"), ("family_connections", "Family connections"), ("verified_relationships", "Verified relationships"),
        ("professional_connections", "Professional"), ("social_connections", "Social"), ("historical_connections", "Historical"),
        ("proposed_findings", "Findings to review"), ("duplicate_candidates", "Possible duplicates"), ("sources", "Sources"), ("pending_tasks", "Queued research tasks"), ("active_assignments", "Active assignments"), ("skills_installed", "Skills installed"),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    PerspectiveBanner()
                    Card {
                        HStack {
                            Circle().fill(live.connected ? Color.green : (cached ? .orange : .red)).frame(width: 10, height: 10)
                            Text(live.connected ? "Headquarters online" : (cached ? "Offline — showing last synced data" : "Connecting to headquarters…")).font(.headline)
                        }
                        if let s = stats {
                            Text("\(s.workers) research worker(s) · \(s.tasksCompletedThisSession) tasks this session · research \(s.researchPaused ? "PAUSED" : "running")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if let s = stats {
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                            ForEach(order.filter { s.stats[$0.0] != nil }, id: \.0) { k, label in
                                StatTile(title: label, value: (s.stats[k] ?? 0).formatted())
                            }
                        }
                    }
                    if let sys = system {
                        Card {
                            Text("Headquarters PC").font(.headline)
                            Text("CPU \(Int(sys.metrics.cpuPercent))% · RAM \(String(format: "%.1f", sys.metrics.ramUsedGb))/\(String(format: "%.1f", sys.metrics.ramTotalGb)) GB · disk free \(Int(sys.metrics.diskFreeGb)) GB")
                                .font(.caption)
                            Text("GPU: \(sys.hardware.gpuName ?? "none detected")\(sys.metrics.gpuPercent.map { " · \(Int($0))%" } ?? "") · preset \(sys.preset.name)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    let active = runs.filter { $0.status == "active" || $0.status == "paused" }
                    if !active.isEmpty {
                        Text("Active research").font(.headline)
                        ForEach(active) { r in RunCard(run: r) }
                    }
                    Text("Latest activity").font(.headline)
                    ForEach(live.events.prefix(12)) { e in ActivityRow(e: e) }
                    ErrorText(error: error)
                }
                .padding()
            }
            .navigationTitle("Home")
            .refreshable { await load() }
            .task { await load() }
        }
    }

    private func load() async {
        do {
            let (s, c): (StatsResponse, Bool) = try await APIClient.shared.get("api/stats")
            stats = s; cached = c; state.offline = c; error = nil
            system = try? await APIClient.shared.fetch("api/system")
            runs = (try? await APIClient.shared.fetch("api/research/runs")) ?? []
        } catch { self.error = error.message }
    }
}

struct ActivityRow: View {
    let e: ActivityEvent
    var body: some View {
        HStack(alignment: .top) {
            Text(e.department).font(.caption2.bold()).frame(width: 78, alignment: .leading).foregroundStyle(Palette.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(e.message).font(.caption)
                Text(e.ts.prefix(19).replacingOccurrences(of: "T", with: " ")).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

struct RunCard: View {
    let run: ResearchRun
    var onAction: ((String) -> Void)? = nil
    var body: some View {
        Card {
            HStack {
                Text(run.title).font(.subheadline.bold())
                Spacer()
                Badge(text: run.status, color: run.status == "active" ? .green : (run.status == "paused" ? .orange : .gray))
            }
            Text("\(run.mode) · \(run.rootSubject)").font(.caption).foregroundStyle(.secondary)
            Text("+\(run.peopleAdded) people · +\(run.relationshipsAdded) relationships · \(run.tasksDone) done · \(run.pending) queued · \(run.failed) failed")
                .font(.caption)
            if let why = run.stopReason { Text(why).font(.caption2).foregroundStyle(.secondary) }
            if let onAction, run.status != "completed", run.status != "stopped" {
                HStack {
                    if run.status == "paused" { Button("Resume") { onAction("resume") } } else { Button("Pause") { onAction("pause") } }
                    Button("Stop", role: .destructive) { onAction("stop") }
                }.buttonStyle(.borderless).font(.caption)
            }
        }
    }
}
