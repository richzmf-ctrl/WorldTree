import SwiftUI
import MapKit
import CoreLocation
import WorldTreeKit

extension MissionKind {
    var title: String {
        switch self {
        case .famousAncestry: return "Famous person's ancestry"
        case .indexCollection: return "Index a famous collection"
        case .fameScan: return "Compare tree with famous index"
        case .verifyTree: return "Verify tree (EvidenceLock)"
        case .ancestorRecovery: return "Recover missing ancestors"
        case .recordSearch: return "Search public records"
        case .dnaMatchReview: return "Review all DNA matches"
        case .duplicateScan: return "Find duplicate people"
        case .identityLinking: return "Link to research records"
        }
    }
}

struct DiscoveryCenterView: View {
    @EnvironmentObject var model: AppModel
    @State private var showNew = false

    var body: some View {
        let _ = model.revision
        let all = (try? model.store.missions(limit: 300)) ?? []
        let active = all.filter { [MissionState.running, .queued, .paused].contains($0.state) }
        let done = all.filter { ![MissionState.running, .queued, .paused].contains($0.state) }
        List {
            Section {
                InfoNote(text: "Missions run while the app is open, and in short windows that iOS grants in the background (usually while charging). iOS does not allow continuous 24/7 background work; every mission saves its place and resumes where it stopped.", symbol: "clock")
                HStack {
                    if model.researchRunning {
                        ProgressView(); Text("Running…").font(.caption); Spacer(); Button("Stop") { model.stopResearch() }
                    } else {
                        Button { model.startResearch() } label: { Label("Run research now", systemImage: "play.fill") }
                        Spacer()
                    }
                }
                if !model.onlineResearch { Text("Online research is off: only local missions (verification, duplicates, DNA review, FameLines comparison) can run.").font(.caption).foregroundStyle(.orange) }
                if !model.networkAvailable { Text("No network connection.").font(.caption).foregroundStyle(.orange) }
            }
            Section("Active (\(active.count))") {
                ForEach(active) { m in NavigationLink(value: Route.mission(m.id)) { MissionRow(mission: m) } }
            }
            Section("25 research departments") {
                ForEach(Department.allCases, id: \.self) { d in
                    let n = active.filter { $0.department == d }.count
                    VStack(alignment: .leading, spacing: 2) {
                        HStack { Text(d.title).font(.subheadline); Spacer(); if n > 0 { TagBadge(text: "\(n) active", color: Theme.emerald) } }
                        Text(d.tools).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            Section("Finished (\(done.count))") {
                ForEach(done.prefix(100)) { m in NavigationLink(value: Route.mission(m.id)) { MissionRow(mission: m) } }
            }
        }
        .navigationTitle("Discovery Center")
        .toolbar { Button { showNew = true } label: { Image(systemName: "plus") }.accessibilityLabel("New mission") }
        .sheet(isPresented: $showNew) { NavigationStack { NewMissionView() } }
    }
}

struct MissionRow: View {
    let mission: Mission
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack { Text(mission.title).font(.subheadline.weight(.medium)); Spacer(); Text(mission.state.rawValue.capitalized).font(.caption2).foregroundStyle(.secondary) }
            ProgressView(value: mission.progress).tint(Theme.emerald)
            Text("\(mission.department.title) · \(mission.searches) searches · \(mission.discoveries) findings\(mission.failures > 0 ? " · \(mission.failures) failures" : "")").font(.caption2).foregroundStyle(.secondary)
        }
    }
}

struct MissionDetailView: View {
    @EnvironmentObject var model: AppModel
    let missionId: String
    var body: some View {
        let _ = model.revision
        if let m = try? model.store.mission(missionId) {
            let events = (try? model.store.missionEvents(m.id, limit: 300)) ?? []
            List {
                Section {
                    MissionRow(mission: m)
                    LabeledContent("Type", value: m.kind.title)
                    LabeledContent("Steps", value: "\(m.steps)")
                    LabeledContent("Network used", value: formatBytes(m.networkBytes))
                    LabeledContent("Processing time", value: "\(m.cpuMs) ms")
                    if let e = m.lastError { Text(e).font(.caption).foregroundStyle(.orange) }
                    Stepper("Priority \(m.priority)", value: Binding(get: { m.priority }, set: { v in model.perform { try model.store.setMissionPriority(m.id, v) } }), in: 0...5)
                }
                Section {
                    switch m.state {
                    case .queued, .running:
                        Button("Pause") { model.perform { try model.missions.pause(m.id) } }
                        Button("Cancel mission", role: .destructive) { model.perform { try model.missions.cancel(m.id) } }
                    case .paused, .failed:
                        Button("Resume") { model.perform { try model.missions.resume(m.id) }; model.startResearch() }
                        Button("Cancel mission", role: .destructive) { model.perform { try model.missions.cancel(m.id) } }
                    case .completed, .cancelled:
                        Text("Finished \(m.completedAt?.formatted() ?? "")").font(.caption)
                    }
                }
                Section("Log") {
                    ForEach(events) { e in
                        HStack(alignment: .top) {
                            Image(systemName: icon(e.kind)).foregroundStyle(e.kind == .discovery ? Theme.gold : e.kind == .failure ? .orange : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(e.message).font(.caption)
                                Text(e.at.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if e.refType == "person", let id = e.refId { NavigationLink("", value: Route.person(id)).frame(width: 20) }
                            if e.refType == "famous", let id = e.refId { NavigationLink("", value: Route.famous(id)).frame(width: 20) }
                            if e.refType == "match", let id = e.refId { NavigationLink("", value: Route.match(id)).frame(width: 20) }
                        }
                    }
                }
            }
            .navigationTitle(m.title)
            .navigationBarTitleDisplayMode(.inline)
        } else {
            ContentUnavailableView("Mission not found", systemImage: "questionmark")
        }
    }
    func icon(_ k: MissionEvent.Kind) -> String {
        switch k { case .search: return "magnifyingglass"; case .discovery: return "star.fill"; case .pending: return "hourglass"; case .failure: return "exclamationmark.triangle"; case .note: return "text.bubble" }
    }
}

struct NewMissionView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State private var kind: MissionKind = .verifyTree
    @State private var query = ""
    @State private var personId: String?
    @State private var collectionId = ""
    @State private var famousId = ""
    @State private var priority = 1

    var body: some View {
        Form {
            Picker("Mission", selection: $kind) { ForEach(MissionKind.allCases, id: \.self) { Text($0.title).tag($0) } }
            switch kind {
            case .recordSearch:
                Section("Search for") {
                    PersonPicker(title: "A person (optional)", selection: $personId)
                    TextField("…or free text (e.g. Elder family Dayton Ohio)", text: $query)
                }
            case .indexCollection:
                Picker("Collection", selection: $collectionId) {
                    Text("Choose").tag("")
                    ForEach((try? model.store.collections()) ?? []) { Text($0.name).tag($0.id) }
                }
            case .famousAncestry:
                Picker("Famous person", selection: $famousId) {
                    Text("Choose").tag("")
                    ForEach(((try? model.store.famousPeople(limit: 1000)) ?? []).filter { $0.wikidataId != nil }) { Text($0.name).tag($0.id) }
                }
            default:
                EmptyView()
            }
            Stepper("Priority \(priority)", value: $priority, in: 0...5)
            if kind.needsNetwork && !model.onlineResearch {
                Text("This mission needs online research, which is off. It will wait until you turn it on in Settings.").font(.caption).foregroundStyle(.orange)
            }
        }
        .navigationTitle("New mission")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Create") { create() } }
        }
    }

    func create() {
        model.perform {
            var params: [String: String] = [:]
            var dept = Department.planning
            switch kind {
            case .recordSearch:
                if let p = personId { params["personId"] = p } else if !query.isEmpty { params["query"] = query } else { throw StoreError.invalid("Choose a person or type a search.") }
                dept = .genealogy
            case .indexCollection:
                guard !collectionId.isEmpty else { throw StoreError.invalid("Choose a collection.") }
                params = ["collectionId": collectionId, "maxPeople": "200"]; dept = .famousRelatives
            case .famousAncestry:
                guard !famousId.isEmpty else { throw StoreError.invalid("Choose a famous person.") }
                params = ["famousId": famousId, "maxPeople": "500"]; dept = .famousRelatives
            case .fameScan, .dnaMatchReview, .ancestorRecovery:
                guard let r = model.rootId else { throw StoreError.invalid("Choose your root person first.") }
                params = ["root": r]
                dept = kind == .dnaMatchReview ? .dna : kind == .fameScan ? .famousRelatives : .genealogy
            case .verifyTree: dept = .evidenceVerification
            case .duplicateScan: dept = .duplicateDetection
            case .identityLinking:
                params = ["treeIds": ((try? model.store.trees()) ?? []).filter { $0.kind != .reference }.map(\.id).joined(separator: ",")]
                dept = .duplicateDetection
            }
            try model.store.createMission(title: kind.title, kind: kind, department: dept, params: params, priority: priority)
        }
        dismiss()
        model.startResearch()
    }
}

struct TimeMachineView: View {
    @EnvironmentObject var model: AppModel
    @State private var mode: TimelineMode = .modern
    @State private var year: Double = 1900
    @State private var snapshot: TimeMachineSnapshot?

    var body: some View {
        List {
            Section {
                Picker("Era", selection: $mode) { ForEach(TimelineMode.allCases, id: \.self) { Text($0.title).tag($0) } }
                    .onChange(of: mode) { _, m in year = Double(min(max(Int(year), m.range.lowerBound), m.range.upperBound)); load() }
                HStack {
                    Text(yearLabel(Int(year))).font(.title2.monospacedDigit().weight(.bold)).foregroundStyle(Theme.gold)
                    Slider(value: $year, in: Double(mode.range.lowerBound)...Double(mode.range.upperBound), step: 1, onEditingChanged: { e in if !e { load() } })
                }
            }
            if let s = snapshot {
                Section { Text(s.note).font(.caption).foregroundStyle(.secondary) }
                Section("Alive in \(yearLabel(s.year)) (\(s.alive.count)) · \(s.generationsAlive) generation(s)") {
                    ForEach(s.alive.prefix(300)) { p in
                        NavigationLink(value: Route.person(p.personId)) {
                            HStack {
                                Text(p.name)
                                Spacer()
                                if let a = p.age { Text("age \(a)").font(.caption).foregroundStyle(.secondary) }
                                if let g = p.generation { TagBadge(text: g == 0 ? "you" : g > 0 ? "gen +\(g)" : "gen \(g)") }
                            }
                        }
                    }
                }
                if !s.happenings.isEmpty {
                    Section("That year in your family") { ForEach(s.happenings) { Text($0.detail).font(.caption) } }
                }
                if !s.places.isEmpty {
                    Section("Where they lived") {
                        ForEach(s.places.sorted { $0.value > $1.value }.prefix(10), id: \.key) { k, v in LabeledContent(k, value: "\(v)") }
                    }
                }
                if !s.reference.isEmpty {
                    Section("World events within ten years") {
                        ForEach(s.reference) { e in
                            VStack(alignment: .leading) {
                                Text("\(yearLabel(e.year)) · \(e.title)").font(.caption)
                                if let u = URL(string: e.reference) { Link("Wikipedia", destination: u).font(.caption2) }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Time Machine")
        .task { load() }
    }

    func yearLabel(_ y: Int) -> String { y < 0 ? "\(-y) BCE" : "\(y)" }

    func load() {
        let store = model.store, root = model.rootId, y = Int(year), m = mode
        Task {
            let r = await model.background { try TimeMachine.snapshot(store: store, root: root, year: y, mode: m) }
            if case .success(let s) = r { snapshot = s }
        }
    }
}

struct MigrationAtlasView: View {
    @EnvironmentObject var model: AppModel
    @State private var surname = ""
    @State private var places: [AtlasPlace] = []
    @State private var routes: [AtlasRoute] = []
    @State private var geocoding = false
    @State private var position: MapCameraPosition = .automatic
    @State private var showList = false

    var body: some View {
        let coords = Dictionary(places.compactMap { p in MigrationAtlas.cachedCoordinate(store: model.store, place: p.name).map { (p.name, CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon)) } },
                                uniquingKeysWith: { a, _ in a })
        VStack(spacing: 0) {
            Map(position: $position) {
                ForEach(places.filter { coords[$0.name] != nil }) { p in
                    Annotation(p.name, coordinate: coords[p.name]!) {
                        Circle().fill(Theme.gold).frame(width: CGFloat(8 + min(p.people, 30)), height: CGFloat(8 + min(p.people, 30)))
                            .overlay(Circle().stroke(.white, lineWidth: 1))
                    }
                }
                ForEach(routes.filter { coords[$0.from] != nil && coords[$0.to] != nil }) { r in
                    MapPolyline(coordinates: [coords[r.from]!, coords[r.to]!]).stroke(r.kind == "generation" ? Theme.emerald : Theme.gold, lineWidth: 2)
                }
            }
            .mapStyle(.standard(elevation: .realistic))
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    TextField("Filter by surname", text: $surname).textFieldStyle(.roundedBorder).onSubmit(load)
                    Button("List") { showList = true }
                }
                Text("\(places.count) places · \(coords.count) on the map · \(routes.count) movements").font(.caption)
                if coords.count < places.count {
                    Button(geocoding ? "Locating places…" : "Locate places on the map") { geocode() }.disabled(geocoding)
                    Text("Locating sends place names (never people's names) to Apple's geocoding service. Results are saved on this device.").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding()
            .background(.bar)
        }
        .navigationTitle("Migration Atlas")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: model.revision) { load() }
        .sheet(isPresented: $showList) {
            NavigationStack {
                List {
                    Section("Places") { ForEach(places) { p in LabeledContent(p.name, value: "\(p.people) · \(p.earliestYear.map(String.init) ?? "?")–\(p.latestYear.map(String.init) ?? "?")") } }
                    Section("Movements") { ForEach(routes) { r in Text("\(r.personName): \(r.from) → \(r.to)\(r.year.map { " (\($0))" } ?? "")").font(.caption) } }
                }
                .navigationTitle("Atlas data")
                .toolbar { Button("Done") { showList = false } }
            }
        }
    }

    func load() {
        let trees = ((try? model.store.trees()) ?? []).filter { $0.kind != .reference && $0.kind != .match }.map(\.id)
        let filter = MigrationAtlas.Filter(surname: surname.isEmpty ? nil : surname)
        if let r = try? MigrationAtlas.build(store: model.store, treeIds: trees, filter: filter) { places = r.places; routes = r.routes }
    }

    func geocode() {
        guard model.onlineResearch else { model.errorMessage = "Turn on online research in Settings to locate places."; return }
        geocoding = true
        let todo = places.filter { MigrationAtlas.cachedCoordinate(store: model.store, place: $0.name) == nil }.prefix(40)
        let store = model.store
        Task {
            let geocoder = CLGeocoder()
            for p in todo {
                if let mark = try? await geocoder.geocodeAddressString(p.name).first, let loc = mark.location {
                    try? MigrationAtlas.cacheCoordinate(store: store, place: p.name, lat: loc.coordinate.latitude, lon: loc.coordinate.longitude,
                                                        precision: mark.locality != nil ? "city" : "region")
                }
                try? await Task.sleep(nanoseconds: 1_200_000_000) // Apple asks clients not to send geocoding requests in bursts.
            }
            geocoding = false
            load()
        }
    }
}
