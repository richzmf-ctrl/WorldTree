import SwiftUI
import WorldTreeKit

struct PersonDetailView: View {
    @EnvironmentObject var model: AppModel
    let personId: String
    @State private var relationToRoot: RelationshipResult?
    @State private var editing = false
    @State private var addRelative: AddRelativeRequest?
    @State private var confirmDelete = false
    @State private var flags: [EvidenceFlag] = []
    @Environment(\.dismiss) var dismiss

    var body: some View {
        let _ = model.revision
        if let p = try? model.store.person(personId) {
            List {
                header(p)
                if let r = relationToRoot, r.kind != .none, personId != model.rootId {
                    Section("Relationship to you") {
                        Text(r.label.capitalized).font(.headline)
                        if let via = r.marriageVia { Text(via).font(.caption).foregroundStyle(.secondary) }
                        if let path = r.primary {
                            StatusBadge(status: path.status)
                            if path.halfUndetermined { Text("Full or half relationship cannot be decided: a parent on the path is not recorded.").font(.caption).foregroundStyle(.secondary) }
                            if path.usesProvisionalIdentity { Text("Uses an identity link you have not confirmed.").font(.caption).foregroundStyle(.orange) }
                        }
                        if r.alternatives.count > 0 { Text("\(r.alternatives.count) further path(s) — pedigree collapse or multiple descents.").font(.caption) }
                        NavigationLink("Explain in the Relationship Calculator", value: Route.screen(.relationshipCalculator))
                    }
                }
                factsSection(p)
                relativesSection(p)
                if !flags.isEmpty {
                    Section("EvidenceLock findings") {
                        ForEach(flags) { f in
                            Label { Text(f.message).font(.footnote) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.color(for: f.severity)) }
                        }
                    }
                }
                sourcesSection(p)
                researchSection(p)
                Section {
                    if model.rootId != p.id { Button("Set as me (root person)") { model.setRoot(p.id) } }
                    Button("Delete person", role: .destructive) { confirmDelete = true }
                }
            }
            .navigationTitle(p.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Edit") { editing = true } }
            .sheet(isPresented: $editing) { NavigationStack { PersonEditorView(mode: .edit(p.id)) } }
            .sheet(item: $addRelative) { req in NavigationStack { PersonEditorView(mode: .relative(req)) } }
            .confirmationDialog("Delete \(p.displayName)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { model.perform { try model.store.deletePerson(p.id) }; dismiss() }
            } message: { Text("Their relationships and citations are removed too. This cannot be undone.") }
            .task(id: model.revision) { await load() }
        } else {
            ContentUnavailableView("Person not found", systemImage: "person.slash")
        }
    }

    func load() async {
        let store = model.store
        let me = model.rootId
        let pid = personId
        let result = await model.background { () -> (RelationshipResult?, [EvidenceFlag]) in
            var rel: RelationshipResult?
            if let me, let p = try store.person(pid) {
                let g = try FamilyGraph.load(from: store)
                rel = RelationshipEngine(graph: g).relationship(from: me, to: p.id)
            }
            let flags = try store.openFlags(limit: 2000).filter { $0.subjectId == pid || $0.relatedIds.contains(pid) }
            return (rel, flags)
        }
        if case .success(let (r, f)) = result { relationToRoot = r; flags = f }
    }

    func header(_ p: Person) -> some View {
        Section {
            HStack(spacing: 14) {
                PersonAvatar(name: p.displayName, sex: p.sex, size: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text(p.displayName).font(.title3.weight(.bold))
                    Text(p.lifespan).foregroundStyle(.secondary)
                    HStack {
                        if p.isDemo { DemoBadge() }
                        LayerBadge(layer: p.layer)
                        if p.living { TagBadge(text: "LIVING · PRIVATE", color: .green) }
                        if model.rootId == p.id { TagBadge(text: "YOU") }
                    }
                }
            }
            if let tree = try? model.store.tree(p.treeId) { LabeledContent("Tree", value: tree.name).font(.caption) }
        }
    }

    func factsSection(_ p: Person) -> some View {
        Section("Facts") {
            LabeledContent("Sex", value: p.sex.label)
            if let b = p.birthDate { LabeledContent("Born", value: [b.display, p.birthPlace].compactMap { $0 }.joined(separator: " · ")) }
            if let d = p.deathDate { LabeledContent("Died", value: [d.display, p.deathPlace].compactMap { $0 }.joined(separator: " · ")) }
            if let bs = p.birthSurname { LabeledContent("Birth surname", value: bs) }
            ForEach((try? model.store.events(of: p.id)) ?? []) { e in
                LabeledContent(e.type.capitalized, value: [e.date?.display, e.place, e.detail].compactMap { $0 }.joined(separator: " · "))
            }
            ForEach(p.externalIds.sorted(by: { $0.key < $1.key }), id: \.key) { k, v in
                if k.lowercased().contains("wikidata"), let url = URL(string: "https://www.wikidata.org/wiki/\(v)") {
                    Link(destination: url) { LabeledContent("Wikidata", value: v) }
                } else {
                    LabeledContent(k, value: v)
                }
            }
            if let n = p.notes, !n.isEmpty { Text(n).font(.footnote).foregroundStyle(.secondary) }
        }
    }

    func relativesSection(_ p: Person) -> some View {
        let parents = (try? model.store.parentEdges(of: p.id)) ?? []
        let children = (try? model.store.childEdges(of: p.id)) ?? []
        let partners = (try? model.store.partnerEdges(of: p.id)) ?? []
        return Section("Family") {
            ForEach(parents) { r in relRow(r, other: r.personA, role: r.parentType == .biological ? "Parent" : "\(r.parentType.label) parent") }
            ForEach(partners) { r in relRow(r, other: r.personA == p.id ? r.personB : r.personA, role: r.partnerType?.capitalized ?? "Partner") }
            ForEach(children) { r in relRow(r, other: r.personB, role: r.parentType == .biological ? "Child" : "\(r.parentType.label) child") }
            Menu {
                Button("Add father") { addRelative = AddRelativeRequest(personId: p.id, kind: .father) }
                Button("Add mother") { addRelative = AddRelativeRequest(personId: p.id, kind: .mother) }
                Button("Add partner") { addRelative = AddRelativeRequest(personId: p.id, kind: .partner) }
                Button("Add child") { addRelative = AddRelativeRequest(personId: p.id, kind: .child) }
            } label: { Label("Add relative", systemImage: "plus.circle") }
        }
    }

    func relRow(_ r: Relationship, other: String, role: String) -> some View {
        let o = try? model.store.person(other)
        return NavigationLink(value: Route.person(other)) {
            VStack(alignment: .leading, spacing: 3) {
                HStack { Text(o?.displayName ?? "Unknown"); Spacer(); Text(role).font(.caption).foregroundStyle(.secondary) }
                HStack(spacing: 6) {
                    StatusBadge(status: r.status, short: true)
                    if r.layer != .documented { TagBadge(text: r.layer.label, color: .indigo) }
                    if let s = o?.lifespan, !s.isEmpty { Text(s).font(.caption2).foregroundStyle(.secondary) }
                }
            }
        }
        .swipeActions {
            Button("Remove link", role: .destructive) { model.perform { try model.store.deleteRelationship(r.id) } }
            Menu("Status") {
                Button("Mark disproven") { model.perform { var x = r; x.status = .disproven; try model.store.updateRelationship(x) } }
                Button("Confirm I reviewed it") { model.perform { var x = r; x.userConfirmed = true; try model.store.updateRelationship(x); _ = try model.store.recomputeRelationshipStatus(x.id) } }
            }
        }
    }

    func sourcesSection(_ p: Person) -> some View {
        let parentRels = (try? model.store.parentEdges(of: p.id)) ?? []
        let personCites = (try? model.store.citations(subjectType: .person, subjectId: p.id)) ?? []
        return Section {
            ForEach(personCites) { c in citationRow(c) }
            ForEach(parentRels) { r in
                let ev = (try? model.store.evidence(forRelationship: r.id)) ?? []
                if !ev.isEmpty {
                    Text("Parent link: \((try? model.store.person(r.personA))??.displayName ?? "")").font(.caption.weight(.semibold))
                    ForEach(ev, id: \.0.id) { pair in citationRow(pair.0, source: pair.1) }
                }
            }
            if personCites.isEmpty && parentRels.allSatisfy({ ((try? model.store.citations(subjectType: .relationship, subjectId: $0.id)) ?? []).isEmpty }) {
                Text("No sources yet. Accept record leads in Ancestor Recovery, cite research results, or add records from the Family Vault.").font(.footnote).foregroundStyle(.secondary)
            }
        } header: { Text("Sources & evidence") } footer: {
            Text(EvidenceLock.explanation(for: parentRels.map(\.status).max() ?? .unverified)).font(.caption2)
        }
    }

    func citationRow(_ c: Citation, source: Source? = nil) -> some View {
        let s = source ?? (try? model.store.source(c.sourceId)) ?? nil
        return VStack(alignment: .leading, spacing: 2) {
            if let url = s?.url.flatMap(URL.init(string:)) { Link(s?.title ?? "Source", destination: url).font(.subheadline) }
            else { Text(s?.title ?? "Source").font(.subheadline) }
            Text(s?.reliability.label ?? "").font(.caption2).foregroundStyle(.secondary)
            if let e = c.excerpt { Text(e).font(.caption).lineLimit(3) }
        }
    }

    func researchSection(_ p: Person) -> some View {
        let results = (try? model.store.researchResults(personId: p.id, limit: 20)) ?? []
        return Section {
            Button {
                model.perform {
                    try Privacy.assertResearchable(p, store: model.store)
                    try model.store.createMission(title: "Find records for \(p.displayName)", kind: .recordSearch, department: .genealogy, params: ["personId": p.id])
                }
            } label: { Label("Search public records for this person", systemImage: "magnifyingglass") }
            ForEach(Array(results.enumerated()), id: \.offset) { _, r in
                VStack(alignment: .leading, spacing: 2) {
                    if let url = URL(string: r.record.url) { Link(r.record.title, destination: url).font(.subheadline) } else { Text(r.record.title) }
                    Text("\(r.record.provider.name)\(r.saved ? " · cited" : " · lead")").font(.caption2).foregroundStyle(.secondary)
                }
                .swipeActions {
                    if !r.saved {
                        Button("Cite") { model.perform { _ = try model.store.citeResearchResult(r.id, subjectType: .person, subjectId: p.id) } }.tint(Theme.emerald)
                    }
                }
            }
        } header: { Text("Research") } footer: {
            Text(p.living || Privacy.isPresumedLiving(p) ? "Living people are never searched online." : "Searches send only a first name, surname and birth year. Results are leads until you cite them.")
        }
    }
}

struct PersonEditorView: View {
    enum Mode { case new(treeId: String?), edit(String), relative(AddRelativeRequest) }
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    let mode: Mode

    @State private var given = ""
    @State private var surname = ""
    @State private var birthSurname = ""
    @State private var sex: Sex = .unknown
    @State private var birth = ""
    @State private var birthPlace = ""
    @State private var death = ""
    @State private var deathPlace = ""
    @State private var living = false
    @State private var notes = ""
    @State private var layer: HistoricityLayer = .documented
    @State private var parentType: ParentType = .biological
    @State private var treeId: String = ""
    @State private var loaded = false
    @State private var existingMatch: [Person] = []

    var body: some View {
        Form {
            if case .relative(let req) = mode {
                Section("Relationship") {
                    Text(relativeTitle(req)).font(.headline)
                    if req.kind != .partner {
                        Picker("Type", selection: $parentType) { ForEach(ParentType.allCases, id: \.self) { Text($0.label).tag($0) } }
                    }
                }
                if !existingMatch.isEmpty {
                    Section("Already in your records?") {
                        ForEach(existingMatch) { p in
                            Button { link(existing: p, req) } label: { PersonRow(person: p, detail: "Link this existing person") }
                        }
                    }
                }
            }
            if case .new = mode {
                Section("Tree") {
                    Picker("Tree", selection: $treeId) {
                        Text("New tree").tag("")
                        ForEach((try? model.store.trees()) ?? []) { t in Text(t.name).tag(t.id) }
                    }
                }
            }
            Section("Name") {
                TextField("Given name(s)", text: $given)
                TextField("Surname", text: $surname).onChange(of: surname) { _, _ in lookForExisting() }
                TextField("Birth surname (if different)", text: $birthSurname)
                Picker("Sex", selection: $sex) { ForEach(Sex.allCases, id: \.self) { Text($0.label).tag($0) } }
            }
            Section {
                TextField("Birth date (e.g. 12 MAR 1850, ABT 1850)", text: $birth).onChange(of: birth) { _, _ in lookForExisting() }
                if let d = GenealogyDate.parse(birth.isEmpty ? nil : birth) { Text("Read as: \(d.display)").font(.caption).foregroundStyle(.secondary) }
                TextField("Birth place", text: $birthPlace)
                TextField("Death date", text: $death)
                TextField("Death place", text: $deathPlace)
                Toggle("Living", isOn: $living)
            } header: { Text("Life") } footer: { Text("GEDCOM date forms are understood: ABT, BEF, AFT, BET … AND …, CAL, EST, and BCE years.") }
            Section {
                Picker("History layer", selection: $layer) { ForEach(HistoricityLayer.allCases, id: \.self) { Text($0.label).tag($0) } }
                TextField("Notes", text: $notes, axis: .vertical).lineLimit(3...8)
            } footer: { Text("Legendary, mythological and traditional figures are kept apart and never counted as proven ancestry.") }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled(given.trimmingCharacters(in: .whitespaces).isEmpty && surname.isEmpty) }
        }
        .onAppear(perform: loadExisting)
    }

    var title: String {
        switch mode { case .new: return "New person"; case .edit: return "Edit person"; case .relative(let r): return "Add \(r.kind.rawValue)" }
    }

    func relativeTitle(_ r: AddRelativeRequest) -> String {
        let name = (try? model.store.person(r.personId))??.displayName ?? "this person"
        switch r.kind {
        case .father, .mother, .parent: return "\(r.kind.rawValue.capitalized) of \(name)"
        case .child: return "Child of \(name)"
        case .partner: return "Partner of \(name)"
        }
    }

    func loadExisting() {
        guard !loaded else { return }
        loaded = true
        switch mode {
        case .edit(let id):
            guard let p = try? model.store.person(id) else { return }
            given = p.givenName; surname = p.surname; birthSurname = p.birthSurname ?? ""; sex = p.sex
            birth = p.birthDate?.original ?? ""; birthPlace = p.birthPlace ?? ""; death = p.deathDate?.original ?? ""; deathPlace = p.deathPlace ?? ""
            living = p.living; notes = p.notes ?? ""; layer = p.layer
        case .relative(let r):
            if r.kind == .father { sex = .male }
            if r.kind == .mother { sex = .female }
            if (r.kind == .father || r.kind == .child), let p = try? model.store.person(r.personId) { surname = p.surname }
        case .new(let t):
            treeId = t ?? ((try? model.store.trees())?.first(where: { $0.kind == .personal })?.id ?? "")
        }
    }

    func lookForExisting() {
        guard case .relative(let r) = mode, surname.count >= 2, let anchor = try? model.store.person(r.personId) else { existingMatch = []; return }
        let probe = Person(treeId: anchor.treeId, givenName: given, surname: surname, sex: sex, birthDate: GenealogyDate.parse(birth.isEmpty ? nil : birth))
        existingMatch = ((try? IdentityMatcher(store: model.store).candidates(for: probe, limit: 3)) ?? []).map(\.0).filter { $0.id != r.personId }
    }

    func build(treeId: String, id: String? = nil, createdAt: Date = Date()) -> Person {
        Person(id: id ?? WTID.make(), treeId: treeId, givenName: given.trimmingCharacters(in: .whitespaces), surname: surname.trimmingCharacters(in: .whitespaces),
               birthSurname: birthSurname.isEmpty ? nil : birthSurname, sex: sex, birthDate: GenealogyDate.parse(birth.isEmpty ? nil : birth),
               birthPlace: birthPlace.isEmpty ? nil : birthPlace, deathDate: GenealogyDate.parse(death.isEmpty ? nil : death),
               deathPlace: deathPlace.isEmpty ? nil : deathPlace, living: living && death.isEmpty, notes: notes.isEmpty ? nil : notes, layer: layer,
               createdAt: createdAt, updatedAt: Date())
    }

    func link(existing p: Person, _ r: AddRelativeRequest) {
        model.perform { try connect(p.id, r) }
        dismiss()
    }

    func connect(_ newId: String, _ r: AddRelativeRequest) throws {
        switch r.kind {
        case .father, .mother, .parent: try model.store.addParent(newId, child: r.personId, type: parentType, layer: layer)
        case .child: try model.store.addParent(r.personId, child: newId, type: parentType, layer: layer)
        case .partner: try model.store.addPartner(r.personId, newId)
        }
    }

    func save() {
        var ok = true
        model.perform {
            switch mode {
            case .edit(let id):
                guard let old = try model.store.person(id) else { return }
                var p = build(treeId: old.treeId, id: id, createdAt: old.createdAt)
                p.gedcomXref = old.gedcomXref; p.uid = old.uid; p.externalIds = old.externalIds; p.isDemo = old.isDemo; p.extraGedcom = old.extraGedcom
                try model.store.update(p)
            case .new:
                var t = treeId
                if t.isEmpty { t = try model.store.createTree(name: "\(surname.isEmpty ? given : surname) family tree", kind: .personal).id }
                let p = build(treeId: t)
                try model.store.insert(p)
                if model.rootId == nil { try model.store.setSetting("root.person", p.id); model.rootId = p.id; try model.store.setRoot(treeId: t, personId: p.id) }
            case .relative(let r):
                guard let anchor = try model.store.person(r.personId) else { return }
                let p = build(treeId: anchor.treeId)
                try model.store.insert(p)
                do { try connect(p.id, r) } catch { try model.store.deletePerson(p.id); ok = false; throw error }
            }
        }
        if ok { dismiss() }
    }
}
