import SwiftUI

struct PeopleView: View {
    @State private var q = ""
    @State private var people: [PersonDTO] = []
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                ErrorText(error: error)
                ForEach(people) { p in NavigationLink(value: p.id) { PersonRow(p: p) } }
            }
            .searchable(text: $q, prompt: "Search people, places, occupations")
            .task(id: q) {
                try? await Task.sleep(nanoseconds: 250_000_000)
                do { people = try await APIClient.shared.fetch("api/people", query: ["q": q, "limit": "100"]); error = nil }
                catch { self.error = error.message }
            }
            .navigationTitle("People")
            .navigationDestination(for: String.self) { PersonDetailView(personId: $0) }
        }
    }
}

struct PersonDetailView: View {
    let personId: String
    @EnvironmentObject var state: AppState
    @State private var detail: PersonDetail?
    @State private var rel: RelationshipResult?
    @State private var error: String?

    var body: some View {
        List {
            if let d = detail {
                let p = d.person
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(p.name).font(.title2.bold())
                        HStack {
                            Badge(text: p.category.replacingOccurrences(of: "_", with: " "), color: Palette.category(p.category))
                            if p.layer != "documented" { Badge(text: p.layer, color: .purple) }
                            if p.isLiving { Badge(text: "living", color: .green) }
                            if p.isTestFixture { Badge(text: "test fixture", color: .gray) }
                        }
                        if let o = p.occupation { Text(o).font(.subheadline) }
                        if let b = p.birthDate ?? p.birthYear.map({ Fmt.year($0) }) { Text("Born \(b)\(p.birthPlace.map { ", \($0)" } ?? "")").font(.caption) }
                        if let dd = p.deathDate ?? p.deathYear.map({ Fmt.year($0) }) { Text("Died \(dd)\(p.deathPlace.map { ", \($0)" } ?? "")").font(.caption) }
                        if let s = p.summary { Text(s).font(.caption).foregroundStyle(.secondary) }
                        if !p.alternateNames.isEmpty { Text("Also known as: \(p.alternateNames.joined(separator: ", "))").font(.caption2) }
                    }
                    if p.id != state.perspectiveId {
                        Button("View the world from \(p.name)'s perspective") { Task { await state.setPerspective(p.id) } }
                    }
                }
                if let r = rel, r.perspectiveId != p.id {
                    Section("Relationship to \(r.perspectiveName)") {
                        Text(r.summary).font(.headline).foregroundStyle(Palette.accent)
                        ForEach(Array(r.findings.enumerated()), id: \.offset) { _, f in FindingBlock(f: f) }
                    }
                }
                let groups = Dictionary(grouping: d.relationships, by: \.category)
                ForEach(groups.keys.sorted(), id: \.self) { cat in
                    Section(cat.capitalized) {
                        ForEach(groups[cat] ?? []) { r in
                            NavigationLink(value: r.otherId) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text("\(r.label) ").font(.caption).foregroundStyle(.secondary) + Text(r.otherName ?? "unknown")
                                        Spacer()
                                        Badge(text: r.status, color: Palette.status(r.status))
                                    }
                                    if let det = r.detail { Text(det).font(.caption2).foregroundStyle(.secondary) }
                                    Text("\(r.independentSources) independent source(s)\(r.sources.first?.title.map { " · \($0)" } ?? "")").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                if !d.participations.isEmpty {
                    Section("Works & events") {
                        ForEach(d.participations) { x in Text("\(x.name) — \(x.kind)\(x.role.map { ", \($0)" } ?? "")").font(.caption) }
                    }
                }
                if !d.evidence.isEmpty {
                    Section("Evidence") {
                        ForEach(d.evidence) { e in
                            VStack(alignment: .leading) {
                                Text(e.claim).font(.caption)
                                if let q = e.quote { Text("“\(q)”").font(.caption2).italic() }
                                Text("\(e.extractedBy) · \(e.status)").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if !p.externalIds.isEmpty {
                    Section("Identifiers") { ForEach(p.externalIds.sorted(by: { $0.key < $1.key }), id: \.key) { k, v in Text("\(k): \(v)").font(.caption) } }
                }
            } else {
                ErrorText(error: error)
                if error == nil { ProgressView() }
            }
        }
        .navigationTitle(detail?.person.name ?? "Profile")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(personId)-\(state.perspectiveId ?? "")") { await load() }
    }

    private func load() async {
        do {
            detail = try await APIClient.shared.fetch("api/people/\(personId)")
            if let persp = state.perspectiveId, persp != personId {
                rel = try? await APIClient.shared.fetch("api/relationship", query: ["perspective": persp, "target": personId])
            } else { rel = nil }
            error = nil
        } catch { self.error = error.message }
    }
}

struct FindingBlock: View {
    let f: KinshipFinding
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(f.label.capitalized).font(.subheadline.bold())
                Badge(text: f.kind, color: f.kind == "blood" ? Palette.accent : .pink)
                if f.provisional { Badge(text: "provisional", color: .yellow) }
            }
            if !f.commonAncestorNames.isEmpty { Text("Common ancestor(s): \(f.commonAncestorNames.joined(separator: " & "))").font(.caption) }
            ForEach(f.notes, id: \.self) { Text($0).font(.caption2).foregroundStyle(.secondary) }
            ChainView(steps: f.chain)
        }
    }
}
