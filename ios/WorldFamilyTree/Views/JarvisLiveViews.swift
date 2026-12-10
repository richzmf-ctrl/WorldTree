import SwiftUI

// MARK: - JARVIS

struct ChatLine: Identifiable { let id = UUID(); let fromUser: Bool; let text: String; let plan: [JarvisStep] }

struct JarvisView: View {
    @State private var lines: [ChatLine] = [ChatLine(fromUser: false, text: "J.A.R.V.I.S. online. Ask me how two people are related, to find a path, to show your FameLines, or to start research.", plan: [])]
    @State private var input = ""
    @State private var busy = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(lines) { l in
                                VStack(alignment: l.fromUser ? .trailing : .leading, spacing: 4) {
                                    Text(l.text).padding(10)
                                        .background(l.fromUser ? Palette.accent.opacity(0.25) : Palette.card, in: RoundedRectangle(cornerRadius: 12))
                                    if !l.plan.isEmpty {
                                        Text(l.plan.map { "\($0.department): \($0.action)" }.joined(separator: " → "))
                                            .font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: l.fromUser ? .trailing : .leading)
                                .id(l.id)
                            }
                            if busy { ProgressView().padding() }
                        }.padding()
                    }
                    .onChange(of: lines.count) { _, _ in if let last = lines.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } } }
                }
                HStack {
                    TextField("Ask JARVIS…", text: $input, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...4)
                    Button { Task { await send() } } label: { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                        .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty || busy)
                }.padding()
            }
            .navigationTitle("JARVIS")
            .toolbar { NavigationLink { DepartmentsView() } label: { Image(systemName: "square.grid.3x3") } }
        }
    }

    private func send() async {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        input = ""
        lines.append(ChatLine(fromUser: true, text: text, plan: []))
        busy = true; defer { busy = false }
        struct Body: Encodable { let text: String }
        do {
            let r: JarvisReply = try await APIClient.shared.send("POST", "api/jarvis", body: Body(text: text))
            lines.append(ChatLine(fromUser: false, text: r.answer + (r.usedLanguageModel ? "\n(worded by local model)" : ""), plan: r.plan))
        } catch {
            lines.append(ChatLine(fromUser: false, text: "⚠︎ " + error.message, plan: []))
        }
    }
}

struct DepartmentsView: View {
    @State private var depts: [Department] = []
    var body: some View {
        List(depts) { d in
            VStack(alignment: .leading, spacing: 2) {
                Text(d.code).font(.headline)
                Text(d.role).font(.caption)
                Text(d.tools.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Departments")
        .task { depts = (try? await APIClient.shared.fetch("api/departments")) ?? [] }
    }
}

// MARK: - LIVE command center

struct LiveView: View {
    @EnvironmentObject var live: LiveFeed
    @EnvironmentObject var state: AppState
    @State private var runs: [ResearchRun] = []
    @State private var showNew = false
    @State private var taskRun: ResearchRun?
    @State private var filter = "ALL"
    @State private var error: String?

    private var departments: [String] { ["ALL"] + Array(Set(live.events.map(\.department))).sorted() }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Circle().fill(live.connected ? Color.green : .red).frame(width: 10, height: 10)
                        Text(live.connected ? "Live" : "Reconnecting…")
                        Spacer()
                        if state.isOwner {
                            Button(live.researchPaused ? "Resume all research" : "Pause all research") {
                                Task { await post(live.researchPaused ? "api/research/resume-all" : "api/research/pause-all") }
                            }.buttonStyle(.bordered).font(.caption)
                        }
                    }
                    if let hb = live.lastHeartbeat { Text("Last heartbeat \(hb.formatted(date: .omitted, time: .standard))").font(.caption2).foregroundStyle(.secondary) }
                    ErrorText(error: error)
                }
                Section("Research assignments") {
                    if state.isOwner { Button("New research assignment…") { showNew = true } }
                    ForEach(runs.prefix(15)) { r in
                        VStack(alignment: .leading) {
                            RunCard(run: r, onAction: state.isOwner ? { a in Task { await post("api/research/runs/\(r.id)/\(a)") } } : nil)
                            Button("Show tasks ›") { taskRun = r }.buttonStyle(.borderless).font(.caption)
                        }
                    }
                }
                Section {
                    Picker("Department", selection: $filter) { ForEach(departments, id: \.self) { Text($0).tag($0) } }
                    ForEach(live.events.filter { filter == "ALL" || $0.department == filter }.prefix(200)) { e in ActivityRow(e: e) }
                } header: { Text("Activity timeline") }
            }
            .navigationTitle("Live Command Center")
            .navigationBarTitleDisplayMode(.inline)
            .task { await load() }
            .refreshable { await load() }
            .sheet(isPresented: $showNew) { NewResearchView { Task { await load() } } }
            .navigationDestination(item: $taskRun) { RunTasksView(run: $0) }
        }
    }

    private func load() async {
        do { runs = try await APIClient.shared.fetch("api/research/runs"); error = nil } catch { self.error = error.message }
    }

    private func post(_ path: String) async {
        do { try await APIClient.shared.post(path); await load() } catch { self.error = error.message }
    }
}

struct RunTasksView: View {
    let run: ResearchRun
    @State private var tasks: [ResearchTask] = []
    var body: some View {
        List(tasks) { t in
            VStack(alignment: .leading, spacing: 2) {
                HStack { Text(t.kind).font(.caption.bold()); Spacer(); Badge(text: t.status, color: t.status == "done" ? .green : (t.status == "failed" ? .red : .orange)) }
                Text(t.subject).font(.caption)
                if let r = t.result { Text(r).font(.caption2).foregroundStyle(.secondary).lineLimit(3) }
                if let e = t.error { Text(e).font(.caption2).foregroundStyle(.red).lineLimit(3) }
            }
        }
        .navigationTitle(run.title)
        .task { tasks = (try? await APIClient.shared.fetch("api/research/runs/\(run.id)/tasks")) ?? [] }
    }
}

struct NewResearchView: View {
    var onCreated: () -> Void
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var mode = "famelines"
    @State private var root: PersonDTO?
    @State private var wikidata = ""
    @State private var name = ""
    @State private var unlimitedDepth = true
    @State private var depth = 4
    @State private var maxPeople = 300
    @State private var hours = 8
    @State private var picking = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Picker("Mode", selection: $mode) {
                    Text("FameLines (famous relatives)").tag("famelines")
                    Text("Family ancestry").tag("family")
                    Text("Public figure network").tag("public_figure")
                    Text("Historical figure").tag("historical")
                }
                Section("Start from") {
                    Button(root?.name ?? "Choose a person in the tree…") { picking = true }
                    TextField("…or Wikidata ID (e.g. Q7259)", text: $wikidata).textInputAutocapitalization(.characters)
                    TextField("…or a name to search", text: $name)
                }
                Section("Boundaries") {
                    Toggle("No generation limit", isOn: $unlimitedDepth)
                    if !unlimitedDepth { Stepper("Max generations: \(depth)", value: $depth, in: 1...60) }
                    Stepper("Max new people: \(maxPeople)", value: $maxPeople, in: 10...5000, step: 50)
                    Stepper("Time limit: \(hours) h", value: $hours, in: 1...72)
                    Text("Research only covers historical, deceased, public-figure or consenting people. Living private individuals and minors are never researched.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                ErrorText(error: error)
            }
            .navigationTitle("New assignment")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Start") { Task { await create() } } }
            }
            .sheet(isPresented: $picking) { PersonPicker(title: "Start person") { root = $0 } }
        }
    }

    private func create() async {
        let spec = ResearchRunSpec(title: "\(mode == "famelines" ? "FameLines" : "Research"): \(root?.name ?? (name.isEmpty ? wikidata : name))",
                                   mode: mode, rootPersonId: root?.id ?? (wikidata.isEmpty && name.isEmpty ? state.perspectiveId : nil),
                                   rootWikidataKey: wikidata.isEmpty ? nil : wikidata.uppercased(), rootName: name.isEmpty ? nil : name,
                                   maxDepth: unlimitedDepth ? 0 : depth, maxPeople: maxPeople, timeLimitMinutes: hours * 60)
        do {
            let _: RunCreated = try await APIClient.shared.send("POST", "api/research/runs", body: spec)
            onCreated(); dismiss()
        } catch { self.error = error.message }
    }
}
