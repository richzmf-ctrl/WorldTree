import SwiftUI
import WorldTreeKit
import UniformTypeIdentifiers

struct OnboardingView: View {
    @EnvironmentObject var model: AppModel
    @State private var given = ""
    @State private var surname = ""
    @State private var birth = ""
    @State private var importing = false
    @State private var busy = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: "globe.americas.fill").font(.system(size: 44)).foregroundStyle(Theme.gold)
                    Text("WorldFamilyTree DNA").font(.largeTitle.weight(.bold)).foregroundStyle(.white)
                    Text("The Discovery of Humanity").font(.headline).foregroundStyle(Theme.goldLight)
                    Text("Your family history, DNA and documents stay on this iPhone. Nothing is uploaded unless you turn on online research, and then only names and years of people who are not living are sent to public sources such as Wikidata.")
                        .font(.callout).foregroundStyle(.white.opacity(0.85))
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.heroGradient, in: RoundedRectangle(cornerRadius: 22))

                Card {
                    Text("Start with yourself").font(.headline)
                    TextField("Given name(s)", text: $given).textContentType(.givenName)
                    TextField("Surname", text: $surname).textContentType(.familyName)
                    TextField("Birth year (optional)", text: $birth).keyboardType(.numbersAndPunctuation)
                    Button("Create my family tree") { createTree() }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(given.trimmingCharacters(in: .whitespaces).isEmpty || busy)
                        .accessibilityIdentifier("onboarding.create")
                }
                Card {
                    Text("Already have a tree?").font(.headline)
                    Text("Import a GEDCOM 5.5, 5.5.1 or 7.0 file, or a GEDZIP package, exported from any genealogy program.").font(.footnote).foregroundStyle(.secondary)
                    Button("Import GEDCOM…") { importing = true }.buttonStyle(.bordered)
                }
                Card {
                    Text("Just looking?").font(.headline)
                    Text("Explore with a small synthetic family. Every person, DNA match and famous figure in it is fictional and labelled DEMO.").font(.footnote).foregroundStyle(.secondary)
                    Button("Explore demonstration data") { loadDemo() }.buttonStyle(.bordered).accessibilityIdentifier("onboarding.demo")
                }
            }
            .padding()
        }
        .screenBackground()
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .plainText, .zip], allowsMultipleSelection: false) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            busy = true
            Task {
                let report = await GedcomImport.run(model: model, url: url, name: url.deletingPathExtension().lastPathComponent, kind: .personal)
                busy = false
                if report != nil { finish() }
            }
        }
        .overlay { if busy { ProgressView().controlSize(.large) } }
    }

    func createTree() {
        model.perform {
            let t = try model.store.createTree(name: "\(surname.isEmpty ? given : surname) family tree", kind: .personal)
            let p = Person(treeId: t.id, givenName: given.trimmingCharacters(in: .whitespaces), surname: surname.trimmingCharacters(in: .whitespaces),
                           birthDate: GenealogyDate.parse(birth.isEmpty ? nil : birth), living: true)
            try model.store.insert(p)
            try model.store.setRoot(treeId: t.id, personId: p.id)
            try model.store.setSetting("root.person", p.id)
            model.rootId = p.id
        }
        finish()
    }

    func loadDemo() {
        model.perform {
            let ids = try DemoDataset.load(into: model.store)
            if model.rootId == nil { try model.store.setSetting("root.person", ids.root); model.rootId = ids.root }
        }
        finish()
    }

    func finish() {
        try? model.store.setSetting("onboarding.done", "1")
        model.refresh()
    }
}

struct HomeView: View {
    @EnvironmentObject var model: AppModel
    @Binding var tab: Int

    var body: some View {
        let _ = model.revision
        let stats = (try? model.store.statistics()) ?? WorldStore.Statistics()
        let active = (try? model.store.missions(states: [.running, .queued, .paused], limit: 5)) ?? []
        let notes = (try? model.store.notifications(limit: 6)) ?? []
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                hero(stats: stats)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    StatTile(value: "\(stats.persons)", label: "People", symbol: "person.2")
                    StatTile(value: "\(stats.relationships)", label: "Relationships", symbol: "link")
                    StatTile(value: "\(stats.sources)", label: "Sources", symbol: "doc.text")
                    StatTile(value: "\(stats.dnaMatches)", label: "DNA matches", symbol: "allergens")
                    StatTile(value: "\(stats.famousIndexed)", label: "Famous indexed", symbol: "star")
                    StatTile(value: "\(stats.openFlags)", label: "Open issues", symbol: "exclamationmark.triangle")
                }

                SectionTitle(title: "Research", subtitle: model.onlineResearch ? "Online research is on" : "Online research is off — only local analysis runs")
                Card {
                    if active.isEmpty {
                        Text("No research missions are queued. Ask J.A.R.V.I.S. or open the Discovery Center to start one.").font(.callout).foregroundStyle(.secondary)
                    } else {
                        ForEach(active) { m in
                            NavigationLink(value: Route.mission(m.id)) {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack { Text(m.title).font(.subheadline.weight(.medium)); Spacer(); Text(m.state.rawValue.capitalized).font(.caption).foregroundStyle(.secondary) }
                                    ProgressView(value: m.progress).tint(Theme.emerald)
                                }
                            }.buttonStyle(.plain)
                        }
                    }
                    HStack {
                        if model.researchRunning {
                            ProgressView().padding(.trailing, 4)
                            Text("Researching while the app is open…").font(.caption)
                            Spacer()
                            Button("Stop") { model.stopResearch() }
                        } else {
                            Button { model.startResearch() } label: { Label("Run research now", systemImage: "play.fill") }
                                .disabled(active.isEmpty)
                            Spacer()
                        }
                    }
                    if let s = model.lastResearchSummary { Text(s).font(.caption).foregroundStyle(.secondary) }
                    if let bg = model.store.setting("background.lastRun") { Text("Last background run: \(bg)").font(.caption2).foregroundStyle(.secondary) }
                }

                SectionTitle(title: "Recent discoveries", subtitle: "Only real findings from your records and research appear here")
                if notes.isEmpty {
                    Card { Text("Nothing yet. Discoveries appear after you import a tree, run FameLines or analyse DNA matches.").font(.callout).foregroundStyle(.secondary) }
                } else {
                    ForEach(Array(notes.enumerated()), id: \.offset) { _, n in
                        Card {
                            Text(n.title).font(.subheadline.weight(.semibold))
                            Text(n.body).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }

                SectionTitle(title: "Quick actions")
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    quick("Talk to J.A.R.V.I.S.", "sparkles") { tab = 2 }
                    quick("Open family tree", "tree") { tab = 1 }
                    NavigationLink(value: Route.screen(.importExport)) { quickLabel("Import GEDCOM", "square.and.arrow.down") }.buttonStyle(.plain)
                    NavigationLink(value: Route.screen(.dna)) { quickLabel("DNA Intelligence", "allergens") }.buttonStyle(.plain)
                    NavigationLink(value: Route.screen(.fameLines)) { quickLabel("FameLines", "star.circle") }.buttonStyle(.plain)
                    NavigationLink(value: Route.screen(.evidence)) { quickLabel("Evidence Center", "checkmark.seal") }.buttonStyle(.plain)
                }
            }
            .padding()
        }
        .screenBackground()
        .navigationTitle("WorldFamilyTree DNA")
        .navigationBarTitleDisplayMode(.inline)
    }

    func hero(stats: WorldStore.Statistics) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("The Discovery of Humanity").font(.caption.weight(.semibold)).foregroundStyle(Theme.goldLight).textCase(.uppercase)
            if let me = model.rootPerson {
                NavigationLink(value: Route.person(me.id)) {
                    HStack {
                        PersonAvatar(name: me.displayName, sex: me.sex, size: 48)
                        VStack(alignment: .leading) {
                            Text(me.displayName).font(.title2.weight(.bold)).foregroundStyle(.white)
                            Text(stats.oldestBirthYear.map { "Your records reach back to \($0 < 0 ? "\(-$0) BCE" : "\($0)")" } ?? "Add ancestors to start exploring")
                                .font(.footnote).foregroundStyle(.white.opacity(0.8))
                        }
                    }
                }.buttonStyle(.plain)
            } else {
                Text("Choose who you are").font(.title2.weight(.bold)).foregroundStyle(.white)
                Text("Open the family tree, select your own profile and tap “Set as me”.").font(.footnote).foregroundStyle(.white.opacity(0.8))
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.heroGradient, in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Theme.gold.opacity(0.4)))
    }

    func quick(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { quickLabel(title, symbol) }.buttonStyle(.plain)
    }

    func quickLabel(_ title: String, _ symbol: String) -> some View {
        HStack { Image(systemName: symbol).foregroundStyle(Theme.gold); Text(title).font(.subheadline.weight(.medium)); Spacer() }
            .padding(12)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.cardBorder))
    }
}

struct DiscoverView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let _ = model.revision
        List {
            Section {
                ForEach(FameEngine.allCases, id: \.self) { e in
                    NavigationLink(value: Route.fameEngine(e)) {
                        Label { VStack(alignment: .leading) { Text(e.title); Text(e.subtitle).font(.caption).foregroundStyle(.secondary) } }
                            icon: { Image(systemName: e.symbol).foregroundStyle(Theme.gold) }
                    }
                }
            } header: { Text("Famous connections") } footer: {
                Text("Connections are reported only along documented paths in your records and indexed reference trees, each with its evidence status.")
            }
            Section("DNA") {
                link(.dna); link(.thruLines); link(.chromosomes)
            }
            Section("Family structure") {
                link(.relationshipCalculator); link(.biologicalFamily); link(.ancestorRecovery)
            }
        }
        .navigationTitle("Discover")
    }
    func link(_ s: Screen) -> some View {
        NavigationLink(value: Route.screen(s)) { Label(s.title, systemImage: s.symbol) }
    }
}

struct LibraryView: View {
    var body: some View {
        List {
            Section("Research") { link(.discoveryCenter); link(.evidence); link(.researchHistory) }
            Section("History") { link(.timeMachine); link(.atlas) }
            Section("Records") { link(.vault); link(.importExport) }
            Section("App") { link(.modelManager); link(.settings) }
        }
        .navigationTitle("Library")
    }
    func link(_ s: Screen) -> some View {
        NavigationLink(value: Route.screen(s)) { Label(s.title, systemImage: s.symbol) }
    }
}
