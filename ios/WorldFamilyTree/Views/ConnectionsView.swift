import SwiftUI

struct ConnectionsView: View {
    @EnvironmentObject var state: AppState
    @State private var section = 0
    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                PerspectiveBanner().padding(.horizontal)
                Picker("", selection: $section) {
                    Text("Calculator").tag(0)
                    Text("PathFinder").tag(1)
                    if state.isOwner { Text("Review").tag(2) }
                }.pickerStyle(.segmented).padding(.horizontal)
                switch section {
                case 0: CalculatorView()
                case 1: PathFinderView()
                default: ReviewView()
                }
            }
            .navigationTitle("Connections")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: String.self) { PersonDetailView(personId: $0) }
        }
    }
}

private struct PickButton: View {
    let label: String
    let person: PersonDTO?
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack { Text(label).foregroundStyle(.secondary); Spacer(); Text(person?.name ?? "Choose…") }
        }
    }
}

struct CalculatorView: View {
    @EnvironmentObject var state: AppState
    @State private var a: PersonDTO?
    @State private var b: PersonDTO?
    @State private var picking: Int?
    @State private var result: RelationshipResult?
    @State private var error: String?

    var body: some View {
        List {
            Section {
                PickButton(label: "From", person: a) { picking = 0 }
                PickButton(label: "To", person: b) { picking = 1 }
                Text("Leave “From” empty to use the current perspective (\(state.perspectiveName ?? "not set")).").font(.caption2).foregroundStyle(.secondary)
                Button("Calculate exact relationship") { Task { await run() } }.disabled(b == nil)
            }
            ErrorText(error: error)
            if let r = result {
                Section("\(r.targetName) is \(r.perspectiveName)'s…") {
                    Text(r.summary).font(.headline).foregroundStyle(r.found ? Palette.accent : .secondary)
                    ForEach(Array(r.findings.enumerated()), id: \.offset) { _, f in FindingBlock(f: f) }
                }
            }
        }
        .sheet(item: Binding(get: { picking.map { PickIndex(id: $0) } }, set: { picking = $0?.id })) { idx in
            PersonPicker(title: idx.id == 0 ? "From" : "To") { p in if idx.id == 0 { a = p } else { b = p } }
        }
    }

    private func run() async {
        guard let b else { return }
        do {
            result = try await APIClient.shared.fetch("api/relationship", query: ["perspective": a?.id ?? state.perspectiveId, "target": b.id])
            error = nil
        } catch { self.error = error.message }
    }
}

struct PickIndex: Identifiable { let id: Int }

struct PathFinderView: View {
    @EnvironmentObject var state: AppState
    @State private var a: PersonDTO?
    @State private var b: PersonDTO?
    @State private var picking: Int?
    @State private var mode = "all"
    @State private var documentedOnly = false
    @State private var includeLeads = false
    @State private var result: PathFinderResult?
    @State private var error: String?
    private let modes = ["all", "biological", "family", "social", "professional", "historical"]

    var body: some View {
        List {
            Section {
                PickButton(label: "From", person: a) { picking = 0 }
                PickButton(label: "To", person: b) { picking = 1 }
                Picker("Connection types", selection: $mode) { ForEach(modes, id: \.self) { Text($0.capitalized).tag($0) } }
                Toggle("Verified connections only", isOn: $documentedOnly)
                Toggle("Include unreviewed research leads", isOn: $includeLeads)
                Button("Find shortest paths") { Task { await run() } }.disabled(b == nil)
            }
            ErrorText(error: error)
            if let r = result {
                Section { Text(r.message).font(.headline) }
                ForEach(Array(r.paths.enumerated()), id: \.offset) { i, p in
                    Section("Path \(i + 1) · \(p.steps) step(s)") {
                        Text(p.classification).font(.caption).foregroundStyle(.secondary)
                        if p.containsUnverified { Badge(text: "contains unverified links", color: .yellow) }
                        ForEach(Array(p.names.enumerated()), id: \.offset) { j, name in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(name).font(.subheadline)
                                if j < p.links.count {
                                    Text("↓ \(p.links[j].label)").font(.caption2).foregroundStyle(Palette.status(p.links[j].status))
                                }
                            }
                        }
                    }
                }
            }
        }
        .sheet(item: Binding(get: { picking.map { PickIndex(id: $0) } }, set: { picking = $0?.id })) { idx in
            PersonPicker(title: idx.id == 0 ? "From" : "To") { p in if idx.id == 0 { a = p } else { b = p } }
        }
    }

    private func run() async {
        guard let b, let from = a?.id ?? state.perspectiveId else { error = "Choose a start person or set a perspective."; return }
        do {
            result = try await APIClient.shared.fetch("api/path", query: ["from": from, "to": b.id, "mode": mode,
                                                                          "documentedOnly": documentedOnly ? "true" : "false", "includeLeads": includeLeads ? "true" : "false"])
            error = nil
        } catch { self.error = error.message }
    }
}

/// VERITAS review queue (owner only): approve/reject AI findings, merge or separate duplicates, reverse merges.
struct ReviewView: View {
    @State private var findings: [Finding] = []
    @State private var dups: [IdentityCandidate] = []
    @State private var merges: [MergeRecord] = []
    @State private var contradictions: [Contradiction] = []
    @State private var error: String?

    var body: some View {
        List {
            ErrorText(error: error)
            Section("Findings awaiting review (\(findings.filter { $0.relationship.status == "proposed" }.count))") {
                ForEach(findings.filter { $0.relationship.status == "proposed" }) { f in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(f.fromName) → \(f.relationship.type.replacingOccurrences(of: "_", with: " ")) → \(f.toName)").font(.subheadline)
                        Text("\(f.independentSources) independent source(s) · confidence \(Int(f.relationship.confidence * 100))%").font(.caption2).foregroundStyle(.secondary)
                        ForEach(f.evidence.prefix(2)) { e in Text("“\(e.quote ?? e.claim)”").font(.caption2).italic() }
                        HStack {
                            Button("Approve") { Task { await act("api/findings/\(f.id)/approve") } }.buttonStyle(.borderedProminent)
                            Button("Reject", role: .destructive) { Task { await act("api/findings/\(f.id)/reject") } }.buttonStyle(.bordered)
                        }.font(.caption)
                    }
                }
            }
            Section("Possible duplicates") {
                ForEach(dups.filter { $0.status == "open" }) { c in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(c.aName)  ⟷  \(c.bName)").font(.subheadline)
                        Text("\(c.classification) · score \(String(format: "%.2f", c.score))").font(.caption2)
                        ForEach(c.reasons.prefix(4), id: \.self) { Text("• \($0)").font(.caption2).foregroundStyle(.secondary) }
                        HStack {
                            Button("Merge (reversible)") { Task { await act("api/duplicates/\(c.id)/merge", body: ["survivorId": c.aId]) } }.buttonStyle(.bordered)
                            Button("Different people") { Task { await act("api/duplicates/\(c.id)/distinct") } }.buttonStyle(.bordered)
                        }.font(.caption)
                    }
                }
            }
            Section("Merge history") {
                ForEach(merges) { m in
                    HStack {
                        Text("\(m.mergedName ?? m.mergedId.prefix(8).description) → \(m.survivorName ?? "")").font(.caption)
                        Spacer()
                        if m.reversedAt == nil { Button("Undo") { Task { await act("api/merges/\(m.id)/reverse") } }.font(.caption) }
                        else { Badge(text: "reversed") }
                    }
                }
            }
            if !contradictions.isEmpty {
                Section("Contradictions detected") {
                    ForEach(Array(contradictions.prefix(50).enumerated()), id: \.offset) { _, c in
                        VStack(alignment: .leading) { Text(c.personName).font(.caption.bold()); Text(c.detail).font(.caption2) }
                    }
                }
            }
        }
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do {
            findings = try await APIClient.shared.fetch("api/findings")
            dups = (try? await APIClient.shared.fetch("api/duplicates")) ?? []
            merges = (try? await APIClient.shared.fetch("api/merges")) ?? []
            contradictions = (try? await APIClient.shared.fetch("api/contradictions")) ?? []
            error = nil
        } catch { self.error = error.message }
    }

    private func act(_ path: String, body: [String: String]? = nil) async {
        do { try await APIClient.shared.post(path, body: body ?? [:]); await load() }
        catch { self.error = error.message }
    }
}
