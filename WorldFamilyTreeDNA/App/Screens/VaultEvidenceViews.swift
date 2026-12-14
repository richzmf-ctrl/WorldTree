import SwiftUI
import PhotosUI
import Vision
import NaturalLanguage
import UniformTypeIdentifiers
import WorldTreeKit

/// Family Vault: photos and documents stored encrypted on this device. Text is read on-device (Vision) and the
/// facts found are offered as candidates for review — never written into the tree automatically.
struct FamilyVaultView: View {
    @EnvironmentObject var model: AppModel
    @State private var photoItem: PhotosPickerItem?
    @State private var importingFile = false
    @State private var busy = false
    @State private var kind = "document"

    static let kinds = ["photo", "birthCertificate", "deathCertificate", "marriageCertificate", "census", "immigration", "military", "letter", "newspaper", "story", "document"]

    var body: some View {
        let _ = model.revision
        let items = (try? model.store.media()) ?? []
        List {
            Section {
                InfoNote(text: "Files are encrypted with AES-GCM before they are saved, and text recognition runs on this iPhone. Facts found in documents wait for your review in the Evidence Center.", symbol: "lock.doc")
                Picker("Type of record", selection: $kind) { ForEach(Self.kinds, id: \.self) { Text(label($0)).tag($0) } }
                PhotosPicker(selection: $photoItem, matching: .images) { Label("Add photo or scanned document", systemImage: "photo.badge.plus") }
                Button { importingFile = true } label: { Label("Add a file (image or PDF)", systemImage: "doc.badge.plus") }
            }
            Section("Stored items (\(items.count))") {
                ForEach(items) { m in
                    NavigationLink { MediaDetailView(item: m) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.title).font(.subheadline)
                            Text("\(label(m.kind)) · \(m.createdAt.formatted(date: .abbreviated, time: .omitted))\(m.ocrText == nil ? "" : " · text read")").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions { Button("Delete", role: .destructive) { delete(m) } }
                }
            }
        }
        .navigationTitle("Family Vault")
        .overlay { if busy { ProgressView("Encrypting and reading…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) { await add(data: data, name: "Photo \(Date().formatted(date: .numeric, time: .shortened))", ext: "jpg") }
                photoItem = nil
            }
        }
        .fileImporter(isPresented: $importingFile, allowedContentTypes: [.image, .pdf], allowsMultipleSelection: false) { r in
            guard case .success(let urls) = r, let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url) { Task { await add(data: data, name: url.lastPathComponent, ext: url.pathExtension) } }
        }
    }

    func label(_ k: String) -> String {
        k.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).capitalized
    }

    func add(data: Data, name: String, ext: String) async {
        busy = true
        defer { busy = false }
        let dir = model.paths.vault
        let store = model.store
        let k = kind
        let text = await DocumentReader.recognizeText(in: data)
        let r = await model.background { () throws -> Void in
            let file = try VaultCrypto.store(data, in: dir, ext: ext.isEmpty ? "bin" : ext)
            let item = MediaItem(kind: k, title: name, storedFile: file, originalName: name, sha256: VaultCrypto.sha256(data), ocrText: text, provenance: "Added on this device")
            try store.insert(item)
            if let text, !text.isEmpty {
                for f in FactExtractor.extract(text) + DocumentReader.namedEntities(text) {
                    let key = "fact:\(item.id):\(f.kind.rawValue):\(f.value)"
                    if try store.candidateExists(kind: .extractedFact, subjectId: nil, key: key) { continue }
                    try store.addCandidate(ResearchCandidate(kind: .extractedFact, title: key,
                        rationale: "\(f.kind.rawValue.capitalized) “\(f.value)” found in “\(name)”: …\(f.context)…",
                        payload: ["mediaId": item.id, "kind": f.kind.rawValue, "value": f.value]))
                }
                try store.remember(kind: .document, subject: name, content: "Document added; text recognised on device.", refType: "media", refId: item.id)
            }
        }
        if case .failure(let e) = r { model.errorMessage = model.describe(e) }
        model.refresh()
    }

    func delete(_ m: MediaItem) {
        model.perform {
            if let f = m.storedFile { try? FileManager.default.removeItem(at: model.paths.vault.appendingPathComponent(f)) }
            try model.store.deleteMedia(m.id)
        }
    }
}

enum DocumentReader {
    /// On-device text recognition (Vision). Returns nil for non-images or when nothing is found.
    static func recognizeText(in data: Data) async -> String? {
        guard let image = UIImage(data: data)?.cgImage else { return nil }
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true
                do { try VNImageRequestHandler(cgImage: image).perform([request]) } catch { cont.resume(returning: nil); return }
                let lines = request.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
                cont.resume(returning: lines.isEmpty ? nil : lines.joined(separator: "\n"))
            }
        }
    }

    /// Personal names and places tagged by Apple's Natural Language framework (on device).
    static func namedEntities(_ text: String) -> [ExtractedFact] {
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        var out: [ExtractedFact] = []
        var seen = Set<String>()
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType, options: [.omitWhitespace, .omitPunctuation, .joinNames]) { tag, range in
            let v = String(text[range])
            guard v.count > 2, seen.insert(v).inserted else { return true }
            if tag == .personalName { out.append(ExtractedFact(kind: .name, value: v, context: v)) }
            if tag == .placeName { out.append(ExtractedFact(kind: .place, value: v, context: v)) }
            return true
        }
        return out
    }
}

struct MediaDetailView: View {
    @EnvironmentObject var model: AppModel
    let item: MediaItem
    @State private var image: UIImage?
    @State private var personId: String?

    var body: some View {
        List {
            if let image { Section { Image(uiImage: image).resizable().scaledToFit() } }
            Section {
                LabeledContent("Type", value: item.kind)
                LabeledContent("Added", value: item.createdAt.formatted())
                if let h = item.sha256 { LabeledContent("SHA-256", value: String(h.prefix(16)) + "…").font(.caption) }
                PersonPicker(title: "Attach to a person", selection: $personId)
                Button("Save attachment") { model.perform { var m = item; m.personId = personId; try model.store.updateMedia(m) } }.disabled(personId == nil)
            }
            if let t = item.ocrText {
                Section("Recognised text (on device)") { Text(t).font(.footnote).textSelection(.enabled) }
            }
        }
        .navigationTitle(item.title)
        .task {
            personId = item.personId
            if let f = item.storedFile, let d = try? VaultCrypto.load(f, in: model.paths.vault) { image = UIImage(data: d) }
        }
    }
}

struct EvidenceCenterView: View {
    @EnvironmentObject var model: AppModel
    @State private var segment = 0
    @State private var checking = false

    var body: some View {
        let _ = model.revision
        List {
            Picker("", selection: $segment) {
                Text("Findings").tag(0); Text("Review").tag(1); Text("Identities").tag(2); Text("Merges").tag(3); Text("Rules").tag(4)
            }
            .pickerStyle(.segmented)
            switch segment {
            case 0: findings
            case 1: review
            case 2: identities
            case 3: merges
            default: rules
            }
        }
        .navigationTitle("Evidence Center")
    }

    @ViewBuilder var findings: some View {
        let flags = (try? model.store.openFlags()) ?? []
        Section {
            Button(checking ? "Checking…" : "Run EvidenceLock on all trees") {
                checking = true
                let store = model.store
                Task {
                    let r = await model.background { try EvidenceLock.verify(store: store) }
                    if case .failure(let e) = r { model.errorMessage = model.describe(e) }
                    checking = false
                    model.refresh()
                }
            }.disabled(checking)
        } footer: { Text("Checks circular ancestry, impossible dates and ages, contradictory parents, anachronistic places, unsupported ancient and royal links, copied-tree-only links and likely duplicates.") }
        Section("Open findings (\(flags.count))") {
            ForEach(flags) { f in
                VStack(alignment: .leading, spacing: 4) {
                    HStack { TagBadge(text: f.severity.rawValue.uppercased(), color: Theme.color(for: f.severity)); Text(f.code).font(.caption2).foregroundStyle(.secondary) }
                    Text(f.message).font(.footnote)
                    if f.subjectType == .person { NavigationLink("Open person", value: Route.person(f.subjectId)).font(.caption) }
                    else if let first = f.relatedIds.first { NavigationLink("Open person", value: Route.person(first)).font(.caption) }
                }
                .swipeActions { Button("Resolved") { model.perform { try model.store.resolveFlag(f.id) } }.tint(Theme.emerald) }
            }
        }
    }

    @ViewBuilder var review: some View {
        let cands = (try? model.store.candidates(limit: 500)) ?? []
        Section("Waiting for your decision (\(cands.count))") {
            ForEach(cands) { c in
                VStack(alignment: .leading, spacing: 2) {
                    TagBadge(text: c.kind.rawValue, color: .teal)
                    CandidateRow(candidate: c)
                }
            }
            if cands.isEmpty { Text("Nothing to review.").foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder var identities: some View {
        let links = (try? model.store.identityLinks()) ?? []
        Section {
            Button("Find duplicates and propose merges") {
                let store = model.store
                Task {
                    let r = await model.background { try IdentityMatcher(store: store).proposeMerges() }
                    if case .success(let n) = r { model.lastResearchSummary = "\(n) merge proposal(s) added for review." }
                    model.refresh()
                }
            }
        } footer: { Text("An identity link says two records describe the same person without merging them. Unconfirmed links are shown as potential connections only.") }
        Section("Identity links (\(links.count))") {
            ForEach(links) { l in
                let a = try? model.store.person(l.personA), b = try? model.store.person(l.personB)
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(a??.displayName ?? "?") ⇄ \(b??.displayName ?? "?")").font(.subheadline)
                    Text("\(l.score) points · \(l.state.rawValue) · \(l.rationale)").font(.caption2).foregroundStyle(.secondary)
                    if l.state == .proposed {
                        HStack {
                            Button("Confirm") { model.perform { try model.store.setIdentityLink(l.id, state: .confirmed) } }.buttonStyle(.borderedProminent).tint(Theme.emerald)
                            Button("Reject") { model.perform { try model.store.setIdentityLink(l.id, state: .rejected) } }.buttonStyle(.bordered)
                        }.font(.caption)
                    }
                }
            }
        }
    }

    @ViewBuilder var merges: some View {
        let history = (try? IdentityMatcher(store: model.store).mergeHistory()) ?? []
        Section("Merge history") {
            ForEach(Array(history.enumerated()), id: \.offset) { _, h in
                VStack(alignment: .leading, spacing: 2) {
                    Text("Kept \((try? model.store.person(h.kept))??.displayName ?? h.kept)").font(.subheadline)
                    Text("\(h.at)\(h.undone ? " · undone" : "")").font(.caption2).foregroundStyle(.secondary)
                    if !h.undone { Button("Undo merge") { model.perform { try IdentityMatcher(store: model.store).undoMerge(h.id) } }.font(.caption) }
                }
            }
            if history.isEmpty { Text("No merges yet.").foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder var rules: some View {
        Section("Evidence statuses") {
            ForEach(EvidenceStatus.allCases, id: \.self) { s in
                VStack(alignment: .leading, spacing: 4) { StatusBadge(status: s); Text(EvidenceLock.explanation(for: s)).font(.caption) }
            }
        }
        Section("Source reliability") {
            ForEach(SourceReliability.allCases, id: \.self) { r in LabeledContent(r.label, value: r.canSupport ? "can support" : "never evidence").font(.caption) }
        }
        Section { Text("AI-generated text, including anything J.A.R.V.I.S. writes, can never be cited as evidence. User-contributed trees are leads, not proof.").font(.caption) }
    }
}

struct ResearchHistoryView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let _ = model.revision
        let results = (try? model.store.researchResults(limit: 300)) ?? []
        let log = (try? model.http.outboundLog(limit: 300)) ?? []
        List {
            Section("Results (\(results.count))") {
                ForEach(Array(results.enumerated()), id: \.offset) { _, r in
                    VStack(alignment: .leading, spacing: 2) {
                        if let u = URL(string: r.record.url) { Link(r.record.title, destination: u).font(.subheadline) } else { Text(r.record.title) }
                        Text("\(r.record.provider.name) · “\(r.query)” · \(r.saved ? "cited" : "lead")").font(.caption2).foregroundStyle(.secondary)
                        if let s = r.record.snippet { Text(s).font(.caption).lineLimit(2) }
                    }
                }
            }
            Section {
                ForEach(Array(log.enumerated()), id: \.offset) { _, e in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(e.host) — \(e.purpose)").font(.caption.weight(.medium))
                        Text("\(e.at) · \(e.status.map { "HTTP \($0)" } ?? "network error")").font(.caption2).foregroundStyle(.secondary)
                        Text(e.detail).font(.caption2).lineLimit(2).foregroundStyle(.secondary)
                    }
                }
            } header: { Text("Everything sent from this device (\(log.count))") } footer: {
                Text("Each request to an outside source is logged with what was asked. DNA data, documents and living people's details are never sent.")
            }
        }
        .navigationTitle("Research History")
    }
}
