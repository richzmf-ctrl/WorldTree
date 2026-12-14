import SwiftUI
import WorldTreeKit

struct PersonPicker: View {
    @EnvironmentObject var model: AppModel
    let title: String
    @Binding var selection: String?
    @State private var query = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let id = selection, let p = try? model.store.person(id) {
                HStack { PersonRow(person: p); Spacer(); Button("Change") { selection = nil } }
            } else {
                TextField(title, text: $query).textFieldStyle(.roundedBorder)
                if query.count >= 2 {
                    ForEach((try? model.store.searchPersons(query, limit: 6)) ?? []) { p in
                        Button { selection = p.id; query = "" } label: { PersonRow(person: p) }.buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

struct RelationshipCalculatorView: View {
    @EnvironmentObject var model: AppModel
    @State private var a: String?
    @State private var b: String?
    @State private var includeProposed = false
    @State private var result: RelationshipResult?
    @State private var working = false

    var body: some View {
        List {
            Section("Person A") { PersonPicker(title: "Search person A", selection: $a) }
            Section("Person B") { PersonPicker(title: "Search person B", selection: $b) }
            Section {
                Toggle("Include unconfirmed identity links", isOn: $includeProposed)
                Button(working ? "Calculating…" : "Calculate") { calculate() }.disabled(a == nil || b == nil || working)
            } footer: { Text("Uses every tree on this device. Disproven links are ignored; legendary and traditional links are labelled.") }
            if let r = result {
                Section("Result") {
                    Text(r.kind == .none ? "No connection found in your records" : "B is A's \(r.label)").font(.headline)
                    TagBadge(text: r.kind.rawValue.capitalized, color: r.kind == .blood ? Theme.emerald : .orange)
                    if let via = r.marriageVia { Text(via).font(.caption) }
                }
                ForEach(Array(r.allPaths.enumerated()), id: \.offset) { i, p in
                    Section(i == 0 ? "Closest path" : "Path \(i + 1)") {
                        Text("\(p.label.capitalized) · \(p.meioses) meioses · generations \(p.generationsA) / \(p.generationsB)").font(.caption)
                        if p.halfUndetermined { Text("Full or half cannot be determined: a parent on this path is unrecorded.").font(.caption2).foregroundStyle(.secondary) }
                        PathView(path: p)
                    }
                }
                if r.allPaths.count > 1 {
                    Section { Text("Several independent paths connect these people (pedigree collapse, double cousins or multiple descents). Shared DNA can be higher than for a single path.").font(.caption) }
                }
            }
        }
        .navigationTitle("Relationship Calculator")
        .onAppear { if a == nil { a = model.rootId } }
    }

    func calculate() {
        guard let a, let b else { return }
        working = true
        let store = model.store, inc = includeProposed
        Task {
            let r = await model.background { () throws -> RelationshipResult in
                let g = try FamilyGraph.load(from: store, includeProposedIdentityLinks: inc)
                return RelationshipEngine(graph: g).relationship(from: a, to: b)
            }
            working = false
            switch r { case .success(let x): result = x; case .failure(let e): model.errorMessage = model.describe(e) }
        }
    }
}

/// Biological and adoptive family side by side. Sensitive by nature: nothing here is shared or sent anywhere,
/// and the app never contacts possible biological relatives.
struct BiologicalFamilyView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let _ = model.revision
        let me = model.rootPerson
        let parents = me.flatMap { try? model.store.parentEdges(of: $0.id) } ?? []
        let trees = (try? model.store.trees()) ?? []
        let matches = (try? model.store.matches(limit: 5000)) ?? []
        List {
            Section {
                InfoNote(text: "Adoption and unknown-parentage research is private. Results stay on this device, nothing is published, and J.A.R.V.I.S. never contacts possible relatives for you.", symbol: "hand.raised")
            }
            Section("Your recorded parents") {
                if parents.isEmpty { Text("No parents recorded yet.").foregroundStyle(.secondary) }
                ForEach(parents) { r in
                    NavigationLink(value: Route.person(r.personA)) {
                        HStack { Text((try? model.store.person(r.personA))??.displayName ?? ""); Spacer(); TagBadge(text: r.parentType.label, color: r.parentType == .biological ? Theme.emerald : .blue) }
                    }
                }
            }
            Section {
                ForEach(trees.filter { [TreeKind.biological, .adoptive, .combined].contains($0.kind) }) { t in
                    LabeledContent(t.name, value: t.kind.label)
                }
                Button("Create a biological family tree") { model.perform { _ = try model.store.createTree(name: "Biological family", kind: .biological) } }
                Button("Create an adoptive family tree") { model.perform { _ = try model.store.createTree(name: "Adoptive family", kind: .adoptive) } }
            } header: { Text("Separate trees") } footer: {
                Text("Keep biological and adoptive families in separate trees or mark each parent link as biological or adoptive. The Family Tree tab can show biological lines only, or both together.")
            }
            Section {
                let paternal = matches.filter { $0.side == .paternal }.count, maternal = matches.filter { $0.side == .maternal }.count
                LabeledContent("Matches", value: "\(matches.count)")
                LabeledContent("Paternal / maternal / unknown", value: "\(paternal) / \(maternal) / \(matches.count - paternal - maternal)")
                let close = matches.filter { $0.sharedCM >= 400 }
                ForEach(close) { m in NavigationLink(value: Route.match(m.id)) { MatchRow(match: m) } }
            } header: { Text("DNA evidence for biological family") } footer: {
                Text("Matches above about 400 cM are usually first cousins or closer, the strongest leads for biological family. Use clusters and ThruLines with the biological-only view.")
            }
            Section {
                NavigationLink(value: Route.screen(.dna)) { Label("DNA Intelligence", systemImage: "allergens") }
                NavigationLink(value: Route.screen(.thruLines)) { Label("ThruLines AI", systemImage: "point.3.connected.trianglepath.dotted") }
            }
        }
        .navigationTitle("Biological & Adoptive")
    }
}

/// Candidates for missing ancestors. Nothing is added to the tree until you accept it.
struct AncestorRecoveryView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let _ = model.revision
        let parentLinks = (try? model.store.candidates(kind: .parentLink)) ?? []
        let leads = (try? model.store.candidates(kind: .recordLead)) ?? []
        List {
            Section {
                InfoNote(text: "J.A.R.V.I.S. never fills gaps with invented people. It searches your other trees and public records, then lists candidates here for you to accept or reject.")
                Button {
                    guard let root = model.rootId else { model.errorMessage = "Choose your root person first."; return }
                    model.perform { try model.store.createMission(title: "Recover missing ancestors", kind: .ancestorRecovery, department: .genealogy, params: ["root": root]) }
                    model.startResearch()
                } label: { Label("Search for missing ancestors", systemImage: "magnifyingglass.circle") }
            }
            Section("Possible parents from other trees (\(parentLinks.count))") {
                ForEach(parentLinks) { c in CandidateRow(candidate: c) }
            }
            Section("Record leads (\(leads.count))") {
                ForEach(leads.prefix(200)) { c in CandidateRow(candidate: c) }
            }
        }
        .navigationTitle("Ancestor Recovery")
    }
}

struct CandidateRow: View {
    @EnvironmentObject var model: AppModel
    let candidate: ResearchCandidate
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let s = candidate.subjectId, let p = try? model.store.person(s) {
                NavigationLink(value: Route.person(p.id)) { Text(p.displayName).font(.subheadline.weight(.semibold)) }
            }
            Text(candidate.rationale).font(.caption)
            if let u = candidate.payload["url"].flatMap(URL.init(string:)) { Link("Open record", destination: u).font(.caption) }
            HStack {
                Button("Accept") { model.perform { _ = try CandidateReview(store: model.store).accept(candidate.id) } }.buttonStyle(.borderedProminent).tint(Theme.emerald)
                Button("Reject") { model.perform { try CandidateReview(store: model.store).reject(candidate.id) } }.buttonStyle(.bordered)
            }
            .font(.caption)
        }
        .padding(.vertical, 4)
    }
}
