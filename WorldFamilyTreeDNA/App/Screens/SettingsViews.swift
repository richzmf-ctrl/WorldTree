import SwiftUI
import Speech
import UniformTypeIdentifiers
import WorldTreeKit

enum GedcomImport {
    /// Reads a GEDCOM or GEDZIP file and imports it as a new tree. Returns nil (and shows the error) on failure.
    @MainActor
    static func run(model: AppModel, url: URL, name: String, kind: TreeKind, compare: Bool = true) async -> GedcomImportReport? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data: Data
        do { data = try Data(contentsOf: url) } catch { model.errorMessage = model.describe(error); return nil }
        let store = model.store
        let others = compare ? ((try? store.trees()) ?? []).filter { $0.kind != .reference }.map(\.id) : []
        let r = await model.background { () throws -> GedcomImportReport in
            var gedcom = data
            if GedZip.isZip(data) { gedcom = try GedZip.gedcom(in: data).gedcom }
            return try GedcomImporter(store: store).importData(gedcom, options: GedcomImportOptions(treeName: name, treeKind: kind, compareWithTrees: others))
        }
        switch r {
        case .success(let rep):
            if model.rootId == nil, let root = try? store.tree(rep.treeId)?.rootPersonId { try? store.setSetting("root.person", root); model.rootId = root }
            try? store.remember(kind: .document, subject: name, content: "GEDCOM imported: \(rep.individuals) people, \(rep.families) families.")
            model.refresh()
            return rep
        case .failure(let e):
            model.errorMessage = model.describe(e)
            return nil
        }
    }
}

struct ImportExportView: View {
    @EnvironmentObject var model: AppModel
    @State private var importing = false
    @State private var treeName = ""
    @State private var kind: TreeKind = .personal
    @State private var report: GedcomImportReport?
    @State private var busy = false
    @State private var exportTree = ""
    @State private var scope = "tree"
    @State private var version: GedcomExportOptions.Version = .v551
    @State private var includeLiving = false
    @State private var asZip = false
    @State private var exported: URL?

    var body: some View {
        let _ = model.revision
        let trees = (try? model.store.trees()) ?? []
        Form {
            Section {
                TextField("Name for the imported tree", text: $treeName)
                Picker("Tree type", selection: $kind) {
                    ForEach([TreeKind.personal, .biological, .adoptive, .reference, .match], id: \.self) { Text($0.label).tag($0) }
                }
                Button(busy ? "Importing…" : "Choose GEDCOM or GEDZIP file…") { importing = true }.disabled(busy)
            } header: { Text("Import") } footer: {
                Text("GEDCOM 5.5, 5.5.1 and 7.0 and GEDZIP. Unknown custom tags are preserved for export. Possible duplicates with your other trees are proposed for review, never merged automatically.")
            }
            if let r = report {
                Section("Import report") {
                    LabeledContent("GEDCOM version", value: r.version)
                    if let s = r.sourceSystem { LabeledContent("Created by", value: s) }
                    LabeledContent("People", value: "\(r.individuals)")
                    LabeledContent("Families", value: "\(r.families)")
                    LabeledContent("Parent links", value: "\(r.parentLinks) (\(r.adoptiveLinks) adoptive/other)")
                    LabeledContent("Sources / citations", value: "\(r.sources) / \(r.citations)")
                    LabeledContent("Events", value: "\(r.events)")
                    LabeledContent("Custom structures kept", value: "\(r.customStructuresPreserved)")
                    LabeledContent("Merge proposals", value: "\(r.mergeProposals)")
                    LabeledContent("Time", value: "\(r.durationMs) ms")
                    ForEach(r.rejectedLinks, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
                    ForEach(r.warnings.prefix(20), id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                }
            }
            Section {
                Picker("Tree", selection: $exportTree) {
                    Text("Choose").tag("")
                    ForEach(trees) { Text($0.name).tag($0.id) }
                }
                Picker("Include", selection: $scope) {
                    Text("Whole tree").tag("tree")
                    Text("My biological relatives").tag("bio")
                    Text("My ancestors").tag("anc")
                    Text("My descendants").tag("desc")
                    Text("My verified ancestors").tag("verified")
                    Text("My famous relatives' lines").tag("famous")
                }
                Picker("Format", selection: $version) { Text("GEDCOM 5.5.1").tag(GedcomExportOptions.Version.v551); Text("GEDCOM 7.0").tag(GedcomExportOptions.Version.v70) }
                Toggle("GEDZIP package", isOn: $asZip)
                Toggle("Include living people's details", isOn: $includeLiving)
                Button("Create export") { export() }.disabled(exportTree.isEmpty || busy)
                if let url = exported { ShareLink(item: url) { Label("Share \(url.lastPathComponent)", systemImage: "square.and.arrow.up") } }
            } header: { Text("Export") } footer: {
                Text("Living people are exported as “Living” with no dates or places unless you choose otherwise. Exports are created in temporary storage and only leave the device if you share them.")
            }
        }
        .navigationTitle("Import & Export")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .plainText, .zip], allowsMultipleSelection: false) { r in
            guard case .success(let urls) = r, let url = urls.first else { return }
            busy = true
            Task {
                report = await GedcomImport.run(model: model, url: url, name: treeName.isEmpty ? url.deletingPathExtension().lastPathComponent : treeName, kind: kind)
                busy = false
            }
        }
    }

    func export() {
        let store = model.store, tid = exportTree, sc = scope, root = model.rootId, v = version, living = includeLiving, zip = asZip
        let dir = model.paths.exports
        busy = true
        Task {
            let r = await model.background { () throws -> URL in
                var opts = GedcomExportOptions(version: v, includeLivingDetails: living)
                if sc != "tree" {
                    guard let root else { throw StoreError.invalid("Choose your root person first.") }
                    let g = try FamilyGraph.load(from: store, treeIds: [tid])
                    switch sc {
                    case "bio": opts.personIds = ExportScope.biologicalRelatives(of: root, graph: g)
                    case "anc": opts.personIds = ExportScope.ancestors(of: root, graph: g)
                    case "desc": opts.personIds = ExportScope.descendants(of: root, graph: g)
                    case "verified": opts.personIds = ExportScope.verifiedAncestors(of: root, graph: g)
                    default: opts.personIds = try ExportScope.famousRelatives(root: root, store: store, graph: g)
                    }
                }
                let text = try GedcomExporter(store: store).export(treeId: tid, options: opts)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let base = ((try store.tree(tid))?.name ?? "tree").replacingOccurrences(of: "/", with: "-")
                let gedName = "\(base).ged"
                if zip {
                    let url = dir.appendingPathComponent("\(base).gdz")
                    try GedZip.write([GedZip.Entry(name: gedName, data: Data(text.utf8))]).write(to: url, options: .atomic)
                    return url
                }
                let url = dir.appendingPathComponent(gedName)
                try Data(text.utf8).write(to: url, options: .atomic)
                return url
            }
            busy = false
            switch r { case .success(let u): exported = u; case .failure(let e): model.errorMessage = model.describe(e) }
        }
    }
}

struct ModelManagerView: View {
    @EnvironmentObject var model: AppModel
    @State private var warming = false
    var body: some View {
        let _ = model.revision
        List {
            Section {
                InfoNote(text: "J.A.R.V.I.S. answers with deterministic engines that query your database. A language model, when available, only rewords answers; it never supplies facts.", symbol: "cpu")
            }
            Section("Apple Intelligence") {
                LabeledContent("Foundation Models", value: OnDeviceLanguageModel.statusDescription)
                Toggle("Reword J.A.R.V.I.S. replies on device", isOn: Binding(get: { model.store.boolSetting("jarvis.rephrase") },
                                                                             set: { v in try? model.store.setSetting("jarvis.rephrase", v ? "1" : "0"); model.refresh() }))
                    .disabled(!OnDeviceLanguageModel.isAvailable)
            }
            Section {
                LabeledContent("Status", value: SharedDNAModel.shared.isWarm ? "Ready" : "Not prepared yet")
                LabeledContent("Simulated pairs per relationship", value: "\(SharedDNAModel.shared.trials)")
                LabeledContent("Relationships modelled", value: "\(SharedDNAModel.catalog.count)")
                Button(warming ? "Preparing…" : "Prepare now") {
                    warming = true
                    Task.detached { SharedDNAModel.shared.warmUp(); await MainActor.run { warming = false; model.warmDNAModel(); model.refresh() } }
                }.disabled(warming || SharedDNAModel.shared.isWarm)
            } header: { Text("DNA inheritance model") } footer: {
                Text("Shared-cM ranges come from simulating recombination through each relationship (Haldane map, 7 cM threshold). It is a model, not a survey of real testers, and runs entirely on this device.")
            }
            Section("Other on-device engines") {
                LabeledContent("Text recognition", value: "Apple Vision (on device)")
                LabeledContent("Names and places", value: "Apple Natural Language (on device)")
                LabeledContent("Speech", value: (SFSpeechRecognizer()?.supportsOnDeviceRecognition ?? false) ? "On-device recognition available" : "On-device recognition unavailable")
                LabeledContent("Relationship engine", value: "Lowest-common-ancestor graph search")
                LabeledContent("Identity matching", value: "Explained points scoring")
            }
        }
        .navigationTitle("On-Device Models")
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var naraKey = ""
    @State private var confirmDelete = false
    @State private var confirmRemoveDemo = false

    var body: some View {
        let _ = model.revision
        Form {
            Section("You") {
                if let me = model.rootPerson { NavigationLink(value: Route.person(me.id)) { PersonRow(person: me, detail: "Root person (“me”)") } }
                else { Text("No root person chosen. Open a profile and tap “Set as me”.").foregroundStyle(.secondary) }
            }
            Section {
                Toggle("Online research", isOn: Binding(get: { model.onlineResearch }, set: { model.onlineResearch = $0 }))
                Text("When on, research missions query: Wikidata, Wikipedia, Library of Congress (incl. Chronicling America), Internet Archive, WikiTree public profiles and — with your key — the U.S. National Archives catalog. Queries contain only a first name, surname and birth year of people who are not living. FamilySearch needs an approved developer account and is not connected.")
                    .font(.caption).foregroundStyle(.secondary)
                NavigationLink(value: Route.screen(.researchHistory)) { Text("See everything sent from this device") }
            } header: { Text("Privacy") }
            Section {
                SecureField("National Archives API key (optional)", text: $naraKey)
                Button("Save key") { Keychain.setString(naraKey, for: Keychain.naraKey); model.missions.naraAPIKey = naraKey.isEmpty ? nil : naraKey; naraKey = "" }
                Text(Keychain.string(for: Keychain.naraKey) == nil ? "No key stored." : "A key is stored in the Keychain.").font(.caption)
            } header: { Text("Research accounts") } footer: { Text("Keys are kept in the iOS Keychain on this device only.") }
            Section("Security") {
                Toggle("Lock with \(Biometrics.kindLabel)", isOn: Binding(get: { model.store.boolSetting("security.faceID") },
                                                                          set: { v in try? model.store.setSetting("security.faceID", v ? "1" : "0"); model.refresh() }))
                    .disabled(!Biometrics.available)
                Toggle("Discovery notifications", isOn: Binding(get: { model.store.boolSetting("notifications.enabled") },
                                                                set: { v in if v { model.requestNotificationPermission() } else { try? model.store.setSetting("notifications.enabled", "0"); model.refresh() } }))
                Text("Notifications are sent only for real findings: documented or potential famous connections, possible common ancestors with DNA matches and conflicting records.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Appearance") {
                Picker("Theme", selection: Binding(get: { model.store.setting("appearance") ?? "system" }, set: { try? model.store.setSetting("appearance", $0); model.refresh() })) {
                    Text("System").tag("system"); Text("Dark").tag("dark"); Text("Light").tag("light")
                }
            }
            Section {
                Button("Load demonstration data") { model.perform { let ids = try DemoDataset.load(into: model.store); if model.rootId == nil { try model.store.setSetting("root.person", ids.root); model.rootId = ids.root } } }
                Button("Remove demonstration data") { confirmRemoveDemo = true }
            } header: { Text("Demonstration data") } footer: { Text("Synthetic people, matches and famous figures, all labelled DEMO. None of it is real.") }
            Section {
                Button("Delete all data", role: .destructive) { confirmDelete = true }
            } footer: { Text("Deletes every tree, DNA kit, match, document, research result and key from this device.") }
            Section("About") {
                LabeledContent("Version", value: "0.1.0 · The Discovery of Humanity")
                LabeledContent("Developer", value: "ZMF Technologies")
                Text("Wikidata content is CC0; Wikipedia text is CC BY-SA. Record links open the original sources.").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Settings & Privacy")
        .confirmationDialog("Delete all data?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete everything", role: .destructive) { model.deleteAllData() }
        } message: { Text("This cannot be undone.") }
        .confirmationDialog("Remove demonstration data?", isPresented: $confirmRemoveDemo, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                model.perform {
                    if let r = model.rootId, (try model.store.person(r))?.isDemo == true { try model.store.setSetting("root.person", nil); model.rootId = nil }
                    try DemoDataset.remove(from: model.store)
                }
            }
        }
    }
}
