import SwiftUI

// MARK: - EVOLUTION

struct EvolutionView: View {
    @EnvironmentObject var state: AppState
    @State private var skills: [SkillDTO] = []
    @State private var gaps: [String] = []
    @State private var devlog: [DevLogEntry] = []
    @State private var busy: String?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Skills run in an isolated sandbox on the PC. Nothing installs without passing its tests and your approval; every version can be rolled back.")
                        .font(.caption).foregroundStyle(.secondary)
                    ErrorText(error: error)
                }
                Section("Skills") {
                    ForEach(skills) { s in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("\(s.name) v\(s.version)").font(.subheadline.bold())
                                Spacer()
                                Badge(text: s.installStatus, color: s.installStatus == "installed" ? .green : .orange)
                            }
                            Text(s.description).font(.caption)
                            Text("Permissions: \(s.permissions.joined(separator: ", ")) · security \(s.securityStatus) · errors \(s.errorCount)").font(.caption2).foregroundStyle(.secondary)
                            if let t = s.testResults, let summary = testSummary(t) { Text(summary).font(.caption2) }
                            if state.isOwner {
                                HStack {
                                    Button("Test") { Task { await act(s, "test") } }
                                    Button("Install") { Task { await act(s, "install") } }.disabled(s.installStatus != "tested_passed")
                                    Button("Reject", role: .destructive) { Task { await act(s, "reject") } }
                                    Button("Rollback") { Task { await act(s, "rollback") } }
                                }.buttonStyle(.borderless).font(.caption)
                            }
                            if busy == s.id { ProgressView() }
                        }
                    }
                }
                Section("Capability gaps JARVIS recorded") {
                    if gaps.isEmpty { Text("None yet").font(.caption) }
                    ForEach(gaps, id: \.self) { Text($0).font(.caption) }
                }
                Section("Development log") {
                    ForEach(Array(devlog.prefix(80).enumerated()), id: \.offset) { _, d in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(d.title).font(.caption.bold())
                            Text("\(d.kind) · \(d.ts.prefix(16).replacingOccurrences(of: "T", with: " "))").font(.caption2).foregroundStyle(.secondary)
                            if let det = d.detail { Text(det).font(.caption2).lineLimit(4) }
                        }
                    }
                }
            }
            .navigationTitle("Evolution Lab")
            .task { await load() }
            .refreshable { await load() }
        }
    }

    private func testSummary(_ json: String) -> String? {
        guard let d = json.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let p = o["passed"] as? Int, let t = o["total"] as? Int else { return nil }
        return "Tests: \(p)/\(t) passed"
    }

    private func load() async {
        do {
            skills = try await APIClient.shared.fetch("api/skills")
            gaps = (try? await APIClient.shared.fetch("api/skills/gaps")) ?? []
            devlog = (try? await APIClient.shared.fetch("api/devlog")) ?? []
            error = nil
        } catch { self.error = error.message }
    }

    private func act(_ s: SkillDTO, _ action: String) async {
        busy = s.id; defer { busy = nil }
        do { try await APIClient.shared.post("api/skills/\(s.id)/\(action)"); await load() } catch { self.error = error.message }
    }
}

// MARK: - SETTINGS

struct SettingsView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var live: LiveFeed
    @AppStorage("notify.enabled") private var notify = true
    @State private var system: SystemResponse?
    @State private var health: Health?
    @State private var confirmUnpair = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Headquarters") {
                    LabeledContent("Address", value: "\(APIClient.shared.host ?? "-"):\(APIClient.shared.port)")
                    LabeledContent("Access level", value: state.accessLevel)
                    LabeledContent("Live connection", value: live.connected ? "connected" : "offline")
                    if let h = health { LabeledContent("HQ version", value: h.version); LabeledContent("Research workers", value: "\(h.workers)") }
                    if let fp = APIClient.shared.pinnedFingerprint {
                        VStack(alignment: .leading) {
                            Text("Pinned certificate (SHA-256)").font(.caption)
                            Text(fp).font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                }
                Section("Perspective") {
                    LabeledContent("Current", value: state.perspectiveName ?? "-")
                    Button("Return to My Perspective") { Task { await state.setPerspective(nil) } }.disabled(state.isOwnPerspective)
                }
                Section("Notifications") {
                    Toggle("Research completed & new FameLines", isOn: $notify)
                    Text("iOS decides when background refresh runs. Research continues on the PC either way; it pauses only if the PC sleeps or is off.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                if let s = system {
                    Section("PC hardware") {
                        LabeledContent("OS", value: s.hardware.os)
                        LabeledContent("CPU threads", value: "\(s.hardware.logicalCores)")
                        LabeledContent("RAM", value: String(format: "%.1f GB", s.hardware.totalRamGb))
                        LabeledContent("GPU", value: s.hardware.gpuName ?? "none detected")
                        LabeledContent("Preset", value: s.preset.name)
                        if let b = s.benchmark { Text(b).font(.caption2) }
                    }
                }
                Section("Sources") { NavigationLink("Source capabilities") { SourcesView() } }
                Section {
                    Button("Unpair this iPhone", role: .destructive) { confirmUnpair = true }
                } footer: {
                    Text("WorldFamilyTree v0.1.0 · ZMF Technologies · Founder Zachary Froelicher")
                }
            }
            .navigationTitle("Settings")
            .task {
                health = try? await APIClient.shared.fetch("api/health")
                system = try? await APIClient.shared.fetch("api/system")
            }
            .confirmationDialog("Unpair? You will need a new pairing code from the PC.", isPresented: $confirmUnpair, titleVisibility: .visible) {
                Button("Unpair", role: .destructive) { live.stop(); state.unpair() }
            }
        }
    }
}

struct SourceCapability: Codable, Hashable { let name: String; let category: String; let automatedAccessAllowed: Bool; let implemented: Bool; let requiresAuthorization: Bool; let terms: String; let notes: String }

struct SourcesView: View {
    @State private var sources: [SourceCapability] = []
    var body: some View {
        List(sources, id: \.name) { s in
            VStack(alignment: .leading, spacing: 2) {
                HStack { Text(s.name).font(.subheadline.bold()); Spacer(); Badge(text: s.implemented ? "automated" : "manual import", color: s.implemented ? .green : .gray) }
                Text(s.notes).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Sources")
        .task { sources = (try? await APIClient.shared.fetch("api/sources/capabilities")) ?? [] }
    }
}
