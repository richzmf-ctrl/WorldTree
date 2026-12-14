import SwiftUI
import WorldTreeKit

struct FameLinesView: View {
    @EnvironmentObject var model: AppModel
    @State private var scanning = false
    @State private var scanSummary: String?

    var body: some View {
        let _ = model.revision
        let coverage = try? model.store.fameCoverage(root: model.rootId)
        let hits = model.rootId.flatMap { try? model.store.fameResults(root: $0, verdicts: [.related, .potential], limit: 20) } ?? []
        List {
            Section {
                if let c = coverage { Text(c.statement).font(.footnote) }
                Button {
                    scan()
                } label: { Label(scanning ? "Comparing…" : "Compare my tree with everyone indexed", systemImage: "arrow.triangle.2.circlepath") }
                    .disabled(scanning || model.rootId == nil)
                if let s = scanSummary { Text(s).font(.caption).foregroundStyle(.secondary) }
                if model.rootId == nil { Text("Choose your root person first (Family Tree → profile → Set as me).").font(.caption).foregroundStyle(.orange) }
            } header: { Text("Coverage") }

            Section("Engines") {
                ForEach(FameEngine.allCases, id: \.self) { e in
                    let row = coverage?.rows.first { $0.engine == e }
                    NavigationLink(value: Route.fameEngine(e)) {
                        HStack {
                            Image(systemName: e.symbol).foregroundStyle(Theme.gold).frame(width: 28)
                            VStack(alignment: .leading) {
                                Text(e.title).font(.headline)
                                Text("\(row?.indexed ?? 0) indexed · \(row?.ancestryResearched ?? 0) researched · \(row?.connections ?? 0) connection(s)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            Section("Discovery cards") {
                if hits.isEmpty {
                    Text("No documented or potential connections yet. Index collections, research famous people's ancestry, and extend your own tree.").font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(hits, id: \.0.famousId) { r, f in
                    NavigationLink(value: Route.famous(f.id)) { DiscoveryCard(result: r, famous: f) }
                }
            }
        }
        .navigationTitle("FameLines")
    }

    func scan() {
        guard let root = model.rootId else { return }
        scanning = true
        let store = model.store
        Task {
            let r = await model.background { try FameLinesEngine(store: store).scan(root: root) }
            scanning = false
            switch r {
            case .success(let res):
                let rel = res.filter { $0.verdict == .related }.count, pot = res.filter { $0.verdict == .potential }.count
                scanSummary = "Compared \(res.count) indexed people: \(rel) documented, \(pot) potential connection(s)."
            case .failure(let e): model.errorMessage = model.describe(e)
            }
            model.deliverNotifications()
            model.refresh()
        }
    }
}

struct DiscoveryCard: View {
    let result: FameResult
    let famous: FamousPerson
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                AsyncPortrait(url: famous.portraitURL, name: famous.name)
                VStack(alignment: .leading) {
                    HStack { Text(famous.name).font(.headline); if famous.isDemo { DemoBadge() } }
                    Text(result.label.capitalized).font(.subheadline).foregroundStyle(Theme.gold)
                }
            }
            HStack { TagBadge(text: result.verdict.label, color: result.verdict == .related ? Theme.emerald : .orange); StatusBadge(status: result.status, short: true) }
            if let gr = result.generationsRoot, let gf = result.generationsFamous {
                Text("Common ancestor \(gr) generation(s) above you, \(gf) above \(famous.name).").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

struct AsyncPortrait: View {
    let url: String?
    let name: String
    var size: CGFloat = 44
    var body: some View {
        if let s = url, let u = URL(string: s) {
            AsyncImage(url: u) { img in img.resizable().scaledToFill() } placeholder: { PersonAvatar(name: name, sex: .unknown, size: size) }
                .frame(width: size, height: size).clipShape(Circle())
        } else {
            PersonAvatar(name: name, sex: .unknown, size: size)
        }
    }
}

struct FameEngineView: View {
    @EnvironmentObject var model: AppModel
    let engine: FameEngine
    @State private var query = ""
    @State private var lookupName = ""
    @State private var lookups: [WikidataClient.SearchHit] = []
    @State private var searching = false

    var body: some View {
        let _ = model.revision
        let collections = (try? model.store.collections(engine: engine)) ?? []
        let people = (try? model.store.famousPeople(engine: engine, search: query.isEmpty ? nil : query, limit: 300)) ?? []
        List {
            Section { Text(engine.subtitle).font(.footnote) }
            if engine == .biblical || engine == .ancient {
                Section { InfoNote(text: engine == .biblical
                    ? "Biblical and traditional genealogies are shown as textual or traditional records. They are never presented as proven biological ancestry."
                    : "Documented history, disputed identities and legendary or mythological figures are kept in separate layers. Only documented links count as ancestry.") }
            }
            Section {
                if collections.isEmpty {
                    Button("Add the built-in collections") { model.perform { try FameLinesEngine(store: model.store).seedBuiltinCollections() } }
                }
                ForEach(collections) { c in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(c.name).font(.subheadline.weight(.medium))
                        Text("\(c.memberCount) indexed\(c.lastIndexed.map { " · updated \($0.formatted(date: .abbreviated, time: .omitted))" } ?? " · not indexed yet")").font(.caption).foregroundStyle(.secondary)
                        Button("Index from Wikidata") {
                            model.perform {
                                try model.store.createMission(title: "Index \(c.name)", kind: .indexCollection, department: department, params: ["collectionId": c.id, "maxPeople": "200"])
                            }
                            if model.onlineResearch { model.startResearch() }
                        }
                        .font(.caption).buttonStyle(.bordered)
                    }
                }
            } header: { Text("Collections") } footer: {
                Text(model.onlineResearch ? "Collections are filled from Wikidata (CC0) a page at a time." : "Turn on online research in Settings to index collections.")
            }
            Section {
                ForEach(people) { f in
                    NavigationLink(value: Route.famous(f.id)) {
                        HStack {
                            AsyncPortrait(url: f.portraitURL, name: f.name, size: 36)
                            VStack(alignment: .leading) {
                                HStack { Text(f.name); if f.isDemo { DemoBadge() }; LayerBadge(layer: f.layer) }
                                Text([f.birth, f.profession].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                }
            } header: { Text("Indexed people (\(people.count))") }
            Section("Add someone from Wikidata") {
                HStack {
                    TextField("Name", text: $lookupName).onSubmit(lookup)
                    Button("Look up", action: lookup).disabled(lookupName.count < 2 || searching || !model.onlineResearch)
                }
                ForEach(lookups, id: \.qid) { h in
                    Button { add(h) } label: {
                        VStack(alignment: .leading) { Text(h.label); Text(h.description ?? h.qid).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
        }
        .searchable(text: $query, prompt: "Filter indexed people")
        .navigationTitle(engine.title)
    }

    var department: Department {
        switch engine {
        case .royal: return .royal
        case .hollywood: return .celebrity
        case .president: return .presidential
        case .ancient: return .ancientHistory
        case .biblical: return .biblical
        case .dynasty, .general: return .famousRelatives
        }
    }

    func lookup() {
        searching = true
        let client = WikidataClient(http: model.http)
        let q = lookupName
        Task {
            do { lookups = try await client.search(q, limit: 8) } catch { model.errorMessage = model.describe(error) }
            searching = false
        }
    }

    func add(_ h: WikidataClient.SearchHit) {
        let client = WikidataClient(http: model.http)
        let store = model.store
        let engine = engine
        Task {
            do {
                guard let wp = try await client.people([h.qid]).first else { return }
                let labels = try await client.labels(Array(wp.occupationQids.prefix(3)) + Array(wp.citizenshipQids.prefix(1)))
                let f = try FameLinesEngine(store: store).index(wp, engine: engine, labels: labels)
                try store.createMission(title: "Research ancestry of \(f.name)", kind: .famousAncestry, department: department, params: ["famousId": f.id, "maxPeople": "500"])
                lookups = []
                model.refresh()
                model.startResearch()
            } catch { model.errorMessage = model.describe(error) }
        }
    }
}

struct FamousDetailView: View {
    @EnvironmentObject var model: AppModel
    let famousId: String
    @State private var summary: (extract: String, url: String, thumbnail: String?)?
    @State private var claim = ""
    @State private var working = false

    var body: some View {
        let _ = model.revision
        if let f = try? model.store.famous(famousId) {
            let result = model.rootId.flatMap { try? model.store.fameResult(famousId: f.id, root: $0) }
            List {
                Section {
                    HStack(spacing: 14) {
                        AsyncPortrait(url: f.portraitURL, name: f.name, size: 72)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(f.name).font(.title3.weight(.bold))
                            Text([f.birth, f.death].compactMap { $0 }.joined(separator: " – ")).foregroundStyle(.secondary)
                            HStack { if f.isDemo { DemoBadge() }; LayerBadge(layer: f.layer); if let e = f.era { TagBadge(text: e, color: .teal) } }
                        }
                    }
                    if let d = f.description { Text(d).font(.footnote) }
                    if let p = f.profession { LabeledContent("Known for", value: p) }
                    if let n = f.nationality { LabeledContent("Nationality", value: n) }
                    if let l = f.portraitLicense { Text("Portrait: \(l)").font(.caption2).foregroundStyle(.secondary) }
                    if let q = f.wikidataId, let u = URL(string: "https://www.wikidata.org/wiki/\(q)") { Link("Wikidata \(q)", destination: u) }
                }
                Section("Your connection") {
                    if let r = result {
                        Text(r.label.capitalized).font(.headline)
                        TagBadge(text: r.verdict.label, color: r.verdict == .related ? Theme.emerald : r.verdict == .none ? .gray : .orange)
                        StatusBadge(status: r.status)
                        Text(EvidenceLock.explanation(for: r.status)).font(.caption).foregroundStyle(.secondary)
                        if let path = r.paths.first { PathView(path: path) }
                        if r.paths.count > 1 { Text("\(r.paths.count - 1) further path(s) found.").font(.caption) }
                        if !r.missingEvidence.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Evidence still needed").font(.subheadline.weight(.semibold))
                                ForEach(r.missingEvidence, id: \.self) { Text("• \($0)").font(.caption) }
                            }
                        }
                    } else {
                        Text("Not compared yet.").foregroundStyle(.secondary)
                    }
                    Button(working ? "Comparing…" : "Compare with my tree") { compare() }.disabled(working || model.rootId == nil)
                }
                Section {
                    LabeledContent("Ancestors found", value: "\(f.ancestorsFound)")
                    LabeledContent("Research status", value: f.researchStatus.capitalized)
                    if f.wikidataId != nil {
                        Button("Research their ancestry (Wikidata)") {
                            model.perform { try model.store.createMission(title: "Research ancestry of \(f.name)", kind: .famousAncestry, department: .famousRelatives, params: ["famousId": f.id, "maxPeople": "500"]) }
                            if model.onlineResearch { model.startResearch() }
                        }
                    }
                } header: { Text("Ancestry research") } footer: {
                    Text("Ancestry from Wikidata is crowd-sourced: links are cited and start as Unverified until stronger records support them.")
                }
                if let s = summary {
                    Section("Wikipedia") {
                        Text(s.extract).font(.footnote)
                        if let u = URL(string: s.url) { Link("Read on Wikipedia (CC BY-SA)", destination: u).font(.caption) }
                    }
                }
                Section {
                    ForEach((try? model.store.hypotheses(famousId: f.id)) ?? []) { h in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(h.claim).font(.subheadline)
                            StatusBadge(status: h.status)
                            if !h.evaluation.isEmpty { Text(h.evaluation).font(.caption).foregroundStyle(.secondary) }
                            Button("Re-evaluate") { evaluate(h.id) }.font(.caption)
                        }
                    }
                    TextField("e.g. Family story: we descend from them", text: $claim)
                    Button("Record and evaluate claim") {
                        model.perform {
                            let h = try model.store.addHypothesis(famousId: f.id, claim: claim, claimedAncestorId: nil)
                            claim = ""
                            evaluate(h.id)
                        }
                    }.disabled(claim.trimmingCharacters(in: .whitespaces).isEmpty)
                } header: { Text("Family claims") } footer: {
                    Text("A claim is checked against documented paths. It stays unverified until records connect the families.")
                }
            }
            .navigationTitle(f.name)
            .navigationBarTitleDisplayMode(.inline)
            .task {
                guard model.onlineResearch, summary == nil, !f.isDemo else { return }
                summary = try? await RecordSources(http: model.http).wikipediaSummary(title: f.name)
            }
        } else {
            ContentUnavailableView("Not found", systemImage: "star.slash")
        }
    }

    func compare() {
        guard let root = model.rootId else { return }
        working = true
        let store = model.store, id = famousId
        Task {
            let r = await model.background { try FameLinesEngine(store: store).scan(root: root, famousIds: [id]) }
            if case .failure(let e) = r { model.errorMessage = model.describe(e) }
            working = false
            model.deliverNotifications()
            model.refresh()
        }
    }

    func evaluate(_ id: String) {
        guard let root = model.rootId else { model.errorMessage = "Choose your root person first."; return }
        model.perform { _ = try FameLinesEngine(store: model.store).evaluate(hypothesisId: id, root: root) }
    }
}

/// A kinship path drawn as a vertical chain: you → … → common ancestor(s) → … → them.
struct PathView: View {
    @EnvironmentObject var model: AppModel
    let path: KinshipPath
    var body: some View {
        let people = (try? model.store.persons(ids: path.personIds)) ?? []
        let byId = Dictionary(people.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(path.personIds.enumerated()), id: \.offset) { i, id in
                let isCommon = path.commonAncestorIds.contains(id)
                HStack(spacing: 8) {
                    Circle().fill(isCommon ? Theme.gold : Theme.emerald).frame(width: 10, height: 10)
                    NavigationLink(value: Route.person(id)) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(byId[id]?.displayName ?? "Unknown").font(.caption.weight(isCommon ? .bold : .regular))
                            if let s = byId[id]?.lifespan, !s.isEmpty { Text(s).font(.caption2).foregroundStyle(.secondary) }
                        }
                    }
                    if isCommon { TagBadge(text: "Common ancestor") }
                }
                if i < path.personIds.count - 1 {
                    Rectangle().fill(Theme.gold.opacity(0.5)).frame(width: 2, height: 12).padding(.leading, 4)
                }
            }
            HStack {
                StatusBadge(status: path.status, short: true)
                if !path.layers.isEmpty { TagBadge(text: path.layers.map(\.label).joined(separator: ", "), color: .indigo) }
                if path.usesProvisionalIdentity { TagBadge(text: "Unconfirmed identity link", color: .orange) }
            }.padding(.top, 6)
        }
    }
}
