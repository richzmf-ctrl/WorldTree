import SwiftUI
import WorldTreeKit
import UniformTypeIdentifiers

/// DNA Intelligence. Raw genotype files are parsed and stored encrypted on this device only. Matching people to
/// relatives requires their DNA too, which only the testing companies hold, so match lists are imported from
/// the company's export or entered by hand; two kits on this device can be compared directly.
struct DNACenterView: View {
    @EnvironmentObject var model: AppModel
    @State private var consentFor: DNAImportKind?
    @State private var importKind: DNAImportKind?
    @State private var showImporter = false
    @State private var busy: String?
    @State private var lastReport: String?
    @State private var pendingKit: (RawDNAParser.Result, Data, String)?
    @State private var kitLabel = ""
    @State private var showManual = false
    @State private var compareA: String?
    @State private var compareB: String?
    @State private var comparison: KitComparison.Result?

    var body: some View {
        let _ = model.revision
        let kits = (try? model.store.kits()) ?? []
        let matches = (try? model.store.matches(limit: 2000)) ?? []
        List {
            Section {
                InfoNote(text: "A raw DNA file alone cannot reveal relatives: finding matches needs other people's DNA, which testing companies keep. Import your match list from the company, or compare two kits stored here. Nothing genetic leaves this iPhone.", symbol: "lock.shield")
            }
            Section("Raw DNA kits") {
                ForEach(kits) { k in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack { Text(k.label).font(.headline); if k.isDemo { DemoBadge() } }
                        Text("\(k.vendor) · build \(k.build) · \(k.snpCount.formatted()) SNPs · \(String(format: "%.1f", Double(k.noCallCount) / Double(max(k.snpCount, 1)) * 100))% no-calls").font(.caption).foregroundStyle(.secondary)
                        Text("Imported \(k.importedAt.formatted(date: .abbreviated, time: .omitted)) · stored encrypted").font(.caption2).foregroundStyle(.secondary)
                    }
                    .swipeActions { Button("Delete", role: .destructive) { deleteKit(k) } }
                }
                Button { begin(.rawKit) } label: { Label("Import raw DNA file", systemImage: "square.and.arrow.down") }
                Text("AncestryDNA, 23andMe, MyHeritage, FamilyTreeDNA and Living DNA downloads (.txt, .csv or .zip).").font(.caption2).foregroundStyle(.secondary)
            }
            if kits.count >= 2 {
                Section {
                    Picker("Kit A", selection: $compareA) { Text("Choose").tag(String?.none); ForEach(kits) { Text($0.label).tag(Optional($0.id)) } }
                    Picker("Kit B", selection: $compareB) { Text("Choose").tag(String?.none); ForEach(kits) { Text($0.label).tag(Optional($0.id)) } }
                    Button("Compare kits") { compareKits() }.disabled(compareA == nil || compareB == nil || compareA == compareB || busy != nil)
                    if let c = comparison {
                        Text("\(String(format: "%.1f", c.totalCM)) cM shared in \(c.segments.count) segment(s); longest \(String(format: "%.1f", c.longestCM)) cM · \(c.overlappingSNPs.formatted()) overlapping SNPs").font(.footnote)
                        ForEach(c.warnings, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
                        Button("Save as a DNA match") { saveComparison(c) }
                    }
                } header: { Text("Compare two kits on this device") } footer: {
                    Text("Half-identical segments of at least 7 cM over 500 SNPs. Genetic positions use an approximate map, so totals can differ from testing companies.")
                }
            }
            Section {
                Button { begin(.matches) } label: { Label("Import match list (CSV)", systemImage: "list.bullet.rectangle") }
                Button { begin(.segments) } label: { Label("Import segment data (CSV)", systemImage: "chart.bar.doc.horizontal") }
                Button { begin(.shared) } label: { Label("Import shared matches (CSV)", systemImage: "person.3") }
                Button { showManual = true } label: { Label("Add a match by hand", systemImage: "plus") }
                if let r = lastReport { Text(r).font(.caption).foregroundStyle(.secondary) }
            } header: { Text("Matches from testing companies") }
            Section("DNA matches (\(matches.count))") {
                ForEach(matches) { m in
                    NavigationLink(value: Route.match(m.id)) { MatchRow(match: m) }
                }
            }
            Section("Tools") {
                NavigationLink(value: Route.screen(.thruLines)) { Label("ThruLines AI", systemImage: "point.3.connected.trianglepath.dotted") }
                NavigationLink(value: Route.screen(.chromosomes)) { Label("Chromosome browser", systemImage: "chart.bar.xaxis") }
                NavigationLink { ClustersView() } label: { Label("Match clusters", systemImage: "circle.grid.3x3") }
            }
        }
        .navigationTitle("DNA Intelligence")
        .overlay { if let b = busy { ProgressView(b).padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
        .sheet(item: $consentFor) { kind in DNAConsentSheet(kind: kind) { consentFor = nil; importKind = kind; showImporter = true } }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.plainText, .commaSeparatedText, .text, .zip, .data], allowsMultipleSelection: false) { result in
            guard case .success(let urls) = result, let url = urls.first, let kind = importKind else { return }
            handleImport(url: url, kind: kind)
        }
        .sheet(isPresented: Binding(get: { pendingKit != nil }, set: { if !$0 { pendingKit = nil } })) {
            if let pk = pendingKit { KitReviewSheet(result: pk.0, defaultLabel: pk.2) { label in saveKit(pk.0, raw: pk.1, label: label) } }
        }
        .sheet(isPresented: $showManual) { NavigationStack { ManualMatchView() } }
    }

    func begin(_ kind: DNAImportKind) {
        if model.store.setting("dna.consent") == nil || kind == .rawKit { consentFor = kind } else { importKind = kind; showImporter = true }
    }

    func readFile(_ url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try Data(contentsOf: url)
    }

    func handleImport(url: URL, kind: DNAImportKind) {
        do {
            var data = try readFile(url)
            if GedZip.isZip(data) {
                let entries = try GedZip.read(data)
                guard let e = entries.first(where: { $0.name.lowercased().hasSuffix(".txt") || $0.name.lowercased().hasSuffix(".csv") }) else {
                    model.errorMessage = "The ZIP file does not contain a .txt or .csv file."; return
                }
                data = e.data
            }
            let text = String(decoding: data, as: UTF8.self)
            let store = model.store
            switch kind {
            case .rawKit:
                busy = "Reading DNA file…"
                Task {
                    let r = await model.background { try RawDNAParser.parse(data: data) }
                    busy = nil
                    switch r {
                    case .success(let res): pendingKit = (res, data, url.deletingPathExtension().lastPathComponent)
                    case .failure(let e): model.errorMessage = model.describe(e)
                    }
                }
            case .matches:
                model.perform { lastReport = try store.importMatchesCSV(text, vendor: nil, consentRecorded: true).description }
            case .segments:
                model.perform { lastReport = try store.importSegmentsCSV(text, consentRecorded: true).description }
            case .shared:
                model.perform { lastReport = try store.importSharedMatchesCSV(text).description }
            }
        } catch { model.errorMessage = model.describe(error) }
    }

    func saveKit(_ res: RawDNAParser.Result, raw: Data, label: String) {
        let dir = model.paths.dna
        let store = model.store
        busy = "Encrypting and saving…"
        Task {
            let r = await model.background { () throws -> Void in
                let packed = RawDNAParser.pack(res.calls)
                let file = try VaultCrypto.store(packed, in: dir, ext: "wftdna")
                let kit = DNAKit(label: label, vendor: res.validation.vendor, build: res.validation.build, snpCount: res.validation.snps,
                                 noCallCount: res.validation.noCalls, chromosomeCounts: res.validation.perChromosome,
                                 sha256: VaultCrypto.sha256(raw), storedFile: file, consentRecorded: true)
                try store.insert(kit)
                try store.remember(kind: .dnaMatch, subject: label, content: "Raw DNA kit imported (\(res.validation.vendor), \(res.validation.snps) SNPs).")
            }
            busy = nil
            pendingKit = nil
            if case .failure(let e) = r { model.errorMessage = model.describe(e) }
            model.refresh()
        }
    }

    func deleteKit(_ k: DNAKit) {
        model.perform {
            if let f = k.storedFile { try? FileManager.default.removeItem(at: model.paths.dna.appendingPathComponent(f)) }
            try model.store.deleteKit(k.id)
        }
    }

    func loadCalls(_ id: String) throws -> ([SNPCall], DNAKit) {
        guard let k = try model.store.kits().first(where: { $0.id == id }), let f = k.storedFile else { throw StoreError.notFound("kit file") }
        guard let calls = RawDNAParser.unpack(try VaultCrypto.load(f, in: model.paths.dna)) else { throw StoreError.invalid("The stored kit could not be read.") }
        return (calls, k)
    }

    func compareKits() {
        guard let a = compareA, let b = compareB else { return }
        busy = "Comparing…"
        Task {
            do {
                let (ca, ka) = try loadCalls(a), (cb, kb) = try loadCalls(b)
                let r = await model.background { KitComparison.compare(ca, cb, buildA: ka.build, buildB: kb.build) }
                if case .success(let c) = r { comparison = c }
            } catch { model.errorMessage = model.describe(error) }
            busy = nil
        }
    }

    func saveComparison(_ c: KitComparison.Result) {
        guard let a = compareA, let b = compareB, let ka = try? model.store.kits().first(where: { $0.id == a }), let kb = try? model.store.kits().first(where: { $0.id == b }) else { return }
        model.perform {
            let m = DNAMatch(kitId: ka.id, name: kb.label, sharedCM: c.totalCM, segmentCount: c.segments.count, longestSegmentCM: c.longestCM,
                             origin: "kit-comparison", notes: "Compared on this device with kit \(ka.label).")
            try model.store.insert(m)
            for s in c.segments {
                try model.store.insert(DNASegment(matchId: m.id, chromosome: ChromosomeMap.label(s.chromosome), start: s.start, end: s.end, centimorgans: s.cm, snps: s.snps))
            }
            comparison = nil
        }
    }
}

enum DNAImportKind: String, Identifiable { case rawKit, matches, segments, shared; var id: String { rawValue } }

struct DNAConsentSheet: View {
    let kind: DNAImportKind
    let onAgree: () -> Void
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State private var ownData = false
    @State private var understood = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Genetic data is sensitive. Before importing, please confirm:").font(.headline)
                    Toggle("This is my own DNA data, or I have permission from the person it belongs to (or their legal guardian).", isOn: $ownData)
                    Toggle("I understand DNA can reveal unexpected relationships, such as unknown parentage or adoption.", isOn: $understood)
                }
                Section("How it is handled") {
                    Text("• Processed only on this iPhone; never uploaded.\n• Raw genotypes are encrypted (AES-GCM) with a key kept in this device's Keychain.\n• You can delete any kit, or all data, at any time in Settings.\n• J.A.R.V.I.S. never contacts relatives for you.").font(.footnote)
                }
            }
            .navigationTitle("DNA consent")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Continue") {
                        try? model.store.setSetting("dna.consent", ISO8601DateFormatter().string(from: Date()))
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { onAgree() }
                    }.disabled(!(ownData && understood))
                }
            }
        }
    }
}

struct KitReviewSheet: View {
    let result: RawDNAParser.Result
    let defaultLabel: String
    let onSave: (String) -> Void
    @State private var label = ""
    @Environment(\.dismiss) var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section("Validation") {
                    let v = result.validation
                    LabeledContent("Vendor", value: v.vendor)
                    LabeledContent("Genome build", value: "\(v.build) (\(v.buildSource))")
                    LabeledContent("SNPs", value: v.snps.formatted())
                    LabeledContent("No-calls", value: String(format: "%.2f%%", v.noCallRate * 100))
                    LabeledContent("X calls (heterozygous)", value: "\(v.xCalls) (\(v.xHeterozygous))")
                    LabeledContent("Y calls", value: "\(v.yCalls)")
                    LabeledContent("Mitochondrial calls", value: "\(v.mtCalls)")
                    ForEach(v.problems, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
                    if v.isUsable { Label("Usable for comparison", systemImage: "checkmark.seal").foregroundStyle(Theme.emerald) }
                }
                Section("Name") { TextField("Kit name", text: $label) }
                Section { Text("This app does not estimate ethnicity or ancient-population ancestry: doing that honestly needs reference panels that are not included.").font(.caption).foregroundStyle(.secondary) }
            }
            .navigationTitle("Review DNA file")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save encrypted") { onSave(label.isEmpty ? defaultLabel : label) } }
            }
            .onAppear { label = defaultLabel }
        }
    }
}

struct MatchRow: View {
    let match: DNAMatch
    var body: some View {
        let est = SharedDNAModel.shared.isWarm ? RelationshipEstimator.estimate(sharedCM: match.sharedCM, maxResults: 2) : []
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(match.name).font(.headline)
                if match.isDemo { DemoBadge() }
                Spacer()
                Text("\(Int(match.sharedCM.rounded())) cM").font(.subheadline.monospacedDigit().weight(.semibold)).foregroundStyle(Theme.gold)
            }
            HStack(spacing: 6) {
                TagBadge(text: match.side.label + (match.sideConfirmed ? " ✓" : ""), color: Theme.color(for: match.side))
                if let s = match.segmentCount { Text("\(s) segments").font(.caption2).foregroundStyle(.secondary) }
                if match.treeId != nil { TagBadge(text: "Tree linked", color: Theme.emerald) }
            }
            if !est.isEmpty { Text("Model suggests: " + est.map(\.model.symmetricLabel).joined(separator: ", ")).font(.caption2).foregroundStyle(.secondary) }
        }
    }
}

struct MatchDetailView: View {
    @EnvironmentObject var model: AppModel
    let matchId: String
    @State private var linkTree = ""
    @State private var linkPerson = ""

    var body: some View {
        let _ = model.revision
        if let m = try? model.store.match(matchId) {
            let est = SharedDNAModel.shared.isWarm ? RelationshipEstimator.estimate(sharedCM: m.sharedCM) : []
            List {
                Section {
                    LabeledContent("Shared DNA", value: String(format: "%.1f cM", m.sharedCM))
                    if let s = m.segmentCount { LabeledContent("Segments", value: "\(s)") }
                    if let l = m.longestSegmentCM { LabeledContent("Longest segment", value: String(format: "%.1f cM", l)) }
                    LabeledContent("Source", value: [m.vendor, m.origin].compactMap { $0 }.joined(separator: " · "))
                    if let n = m.notes { Text(n).font(.caption).foregroundStyle(.secondary) }
                    if m.isDemo { DemoBadge() }
                }
                Section {
                    if est.isEmpty { Text("Preparing the inheritance model (first launch only)… reopen this page in a moment.").font(.caption).foregroundStyle(.secondary) }
                    ForEach(est) { e in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(e.model.symmetricLabel.capitalized)
                                Text("Simulated mean \(Int(e.simulatedMean)) cM · 99% range \(Int(e.simulatedRange.lowerBound))–\(Int(e.simulatedRange.upperBound)) cM").font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !e.withinRange { Text("outside range").font(.caption2).foregroundStyle(.orange) }
                        }
                    }
                } header: { Text("Possible relationships") } footer: {
                    Text("Ranked by a simulation of recombination (an inheritance model, not a survey of real testers). Relative likelihoods are not probabilities; endogamy and pedigree collapse raise shared DNA.")
                }
                Section("Side") {
                    Picker("Side", selection: Binding(get: { m.side }, set: { v in model.perform { var x = m; x.side = v; try model.store.update(x) } })) {
                        ForEach(MatchSide.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    Toggle("Side confirmed by a known relative", isOn: Binding(get: { m.sideConfirmed }, set: { v in model.perform { var x = m; x.sideConfirmed = v; try model.store.update(x) } }))
                }
                Section {
                    let trees = (try? model.store.trees()) ?? []
                    Picker("Their tree", selection: $linkTree) {
                        Text("None").tag("")
                        ForEach(trees) { Text($0.name).tag($0.id) }
                    }
                    if !linkTree.isEmpty {
                        Picker("The match in that tree", selection: $linkPerson) {
                            Text("Choose").tag("")
                            ForEach((try? model.store.persons(treeId: linkTree, limit: 500)) ?? []) { Text($0.displayName).tag($0.id) }
                        }
                    }
                    Button("Save link") {
                        model.perform { var x = m; x.treeId = linkTree.isEmpty ? nil : linkTree; x.matchPersonId = linkPerson.isEmpty ? nil : linkPerson; try model.store.update(x) }
                    }
                } header: { Text("Match's family tree") } footer: {
                    Text("Import the match's shared tree as a GEDCOM (tree type “DNA match's tree”), then link them here so ThruLines can look for common ancestors.")
                }
                Section {
                    NavigationLink("Analyse with ThruLines", value: Route.thruLines(m.id))
                    NavigationLink { ChromosomeBrowserView(matchFilter: m.id) } label: { Text("Segments on chromosomes") }
                    let shared = (try? model.store.sharedMatches(of: m.id)) ?? []
                    if !shared.isEmpty { Text("\(shared.count) shared match(es)").font(.caption) }
                }
                Section { Button("Delete match", role: .destructive) { model.perform { try model.store.deleteMatch(m.id) } } }
            }
            .navigationTitle(m.name)
            .onAppear { linkTree = m.treeId ?? ""; linkPerson = m.matchPersonId ?? "" }
        } else {
            ContentUnavailableView("Match not found", systemImage: "questionmark")
        }
    }
}

struct ManualMatchView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State private var name = ""
    @State private var cm = ""
    @State private var segments = ""
    @State private var longest = ""
    @State private var side: MatchSide = .unknown
    @State private var vendor = ""
    var body: some View {
        Form {
            TextField("Name", text: $name)
            TextField("Shared cM", text: $cm).keyboardType(.decimalPad)
            TextField("Number of segments", text: $segments).keyboardType(.numberPad)
            TextField("Longest segment (cM)", text: $longest).keyboardType(.decimalPad)
            TextField("Testing company", text: $vendor)
            Picker("Side", selection: $side) { ForEach(MatchSide.allCases, id: \.self) { Text($0.label).tag($0) } }
        }
        .navigationTitle("Add DNA match")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    model.perform {
                        guard let v = Double(cm.replacingOccurrences(of: ",", with: ".")), v > 0, v < 4000 else { throw StoreError.invalid("Enter shared centimorgans between 0 and 4000.") }
                        try model.store.insert(DNAMatch(name: name, sharedCM: v, segmentCount: Int(segments), longestSegmentCM: Double(longest), side: side,
                                                        origin: "manual", vendor: vendor.isEmpty ? nil : vendor))
                    }
                    dismiss()
                }.disabled(name.isEmpty || cm.isEmpty)
            }
        }
    }
}

struct ClustersView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let leeds = (try? MatchClustering.leeds(store: model.store)) ?? []
        let comps = (try? MatchClustering.sharedMatchComponents(store: model.store)) ?? []
        let names = Dictionary(((try? model.store.matches(limit: 5000)) ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        List {
            Section {
                ForEach(leeds) { c in clusterRow(c, names) }
                if leeds.isEmpty { Text("Needs 2nd–3rd cousin matches (90–400 cM) with shared-match data.").font(.caption).foregroundStyle(.secondary) }
            } header: { Text("Leeds method (90–400 cM)") } footer: { Text("Clusters often correspond to your four grandparents' lines. A side is suggested only from matches you confirmed.") }
            Section("Shared-match groups") {
                ForEach(comps) { c in clusterRow(c, names) }
                if comps.isEmpty { Text("Import shared matches to group matches.").font(.caption).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Match clusters")
    }
    func clusterRow(_ c: MatchClustering.Cluster, _ names: [String: String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack { Text("Cluster \(c.id + 1)").font(.headline); TagBadge(text: c.suggestedSide.label, color: Theme.color(for: c.suggestedSide)) }
            Text(c.matchIds.compactMap { names[$0] }.joined(separator: ", ")).font(.caption)
            Text(c.sideEvidence).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

struct ThruLinesView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let matches = (try? model.store.matches(limit: 2000)) ?? []
        List {
            Section {
                InfoNote(text: "ThruLines looks for common ancestors between your tree and each match's tree, then checks whether the shared DNA fits the relationship. A fitting paper trail is consistent with the DNA — it is not DNA confirmation of every generation.")
            }
            Section("Matches") {
                ForEach(matches) { m in NavigationLink(value: Route.thruLines(m.id)) { MatchRow(match: m) } }
                if matches.isEmpty { Text("Import or add DNA matches first.").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("ThruLines AI")
    }
}

struct ThruLinesAnalysisView: View {
    @EnvironmentObject var model: AppModel
    let matchId: String
    @State private var report: ThruLinesReport?
    @State private var deep = false
    @State private var running = false

    var body: some View {
        List {
            Section {
                Toggle("Deep mode (no generation limit)", isOn: $deep).onChange(of: deep) { _, _ in run() }
                if running { ProgressView("Analysing…") }
            }
            if let r = report {
                Section { Text(r.message).font(.footnote) }
                ForEach(r.suggestions) { s in
                    Section {
                        Text(s.ancestorName).font(.headline)
                        Text("\(s.relationshipLabel.capitalized)\(s.fullRelationship ? "" : " (one common ancestor)")").foregroundStyle(Theme.gold)
                        TagBadge(text: s.tier.label, color: s.tier == .inconsistentWithDNA ? .orange : Theme.emerald)
                        Text("Model range for this relationship: \(Int(s.modelRange.lowerBound))–\(Int(s.modelRange.upperBound)) cM (mean \(Int(s.modelMean))); match shares \(Int(r.match.sharedCM)) cM.").font(.caption)
                        LabeledContent("Your line", value: s.userPathStatus.label).font(.caption)
                        LabeledContent("Their line", value: s.matchPathStatus.label).font(.caption)
                        Text("Same person in both trees: \(s.identityBasis)").font(.caption2).foregroundStyle(.secondary)
                        ForEach(s.notes, id: \.self) { Text("• \($0)").font(.caption2) }
                        NavigationLink("Your path", value: Route.person(s.userAncestorId))
                    } header: { Text("Possible common ancestor") }
                }
                if !r.researchGaps.isEmpty {
                    Section("Research gaps") { ForEach(r.researchGaps, id: \.self) { Text($0).font(.caption) } }
                }
                Section("Relationship estimates") {
                    ForEach(r.estimates) { e in
                        HStack { Text(e.model.symmetricLabel.capitalized); Spacer(); Text("\(Int(e.simulatedRange.lowerBound))–\(Int(e.simulatedRange.upperBound)) cM").font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
        }
        .navigationTitle("ThruLines")
        .task { run() }
    }

    func run() {
        guard let root = model.rootId else { model.errorMessage = "Choose your root person first."; return }
        running = true
        let store = model.store, id = matchId, d = deep
        Task {
            let r = await model.background { try ThruLinesEngine(store: store).analyse(matchId: id, rootPersonId: root, deep: d) }
            running = false
            switch r { case .success(let rep): report = rep; case .failure(let e): model.errorMessage = model.describe(e) }
        }
    }
}

/// Segments drawn on scaled chromosomes (GRCh37 lengths). Colour = match.
struct ChromosomeBrowserView: View {
    @EnvironmentObject var model: AppModel
    let matchFilter: String?
    var body: some View {
        let segs = (try? model.store.segments(matchId: matchFilter)) ?? []
        let matches = Dictionary(((try? model.store.matches(limit: 5000)) ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let ids = Array(Set(segs.map(\.matchId))).sorted()
        let palette: [Color] = [.blue, .pink, .green, .orange, .purple, .teal, .red, .yellow, .mint, .indigo, .brown, .cyan]
        let color = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, palette[$0 % palette.count]) })
        let longest = Double(ChromosomeMap.grch37Length[1] ?? 1)
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                if segs.isEmpty { InfoNote(text: "No segment data yet. Import a segment CSV from your testing company or compare two kits.") }
                ForEach(Array(1...23), id: \.self) { c in
                    let len = Double(ChromosomeMap.grch37Length[c] ?? 1)
                    HStack(spacing: 8) {
                        Text(ChromosomeMap.label(c)).font(.caption2.monospacedDigit()).frame(width: 22, alignment: .trailing)
                        GeometryReader { geo in
                            let w = geo.size.width * len / longest
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.gray.opacity(0.2)).frame(width: w)
                                ForEach(segs.filter { ChromosomeMap.number($0.chromosome) == c }) { s in
                                    Rectangle().fill(color[s.matchId] ?? .gray)
                                        .frame(width: max(2, w * Double(s.end - s.start) / len))
                                        .offset(x: w * Double(s.start) / len)
                                        .opacity(0.8)
                                }
                            }
                        }
                        .frame(height: 14)
                    }
                }
                Divider().padding(.vertical, 6)
                ForEach(ids, id: \.self) { id in
                    HStack { Circle().fill(color[id] ?? .gray).frame(width: 10); Text(matches[id]?.name ?? id).font(.caption) }
                }
            }
            .padding()
        }
        .navigationTitle("Chromosome Browser")
    }
}
