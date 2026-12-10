import SwiftUI

struct WorldTreeView: View {
    @EnvironmentObject var state: AppState
    @State private var mode = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                PerspectiveBanner().padding(.horizontal)
                Picker("", selection: $mode) {
                    Text("Family tree").tag(0)
                    Text("Network").tag(1)
                    Text("FameLines").tag(2)
                }.pickerStyle(.segmented).padding(.horizontal)
                switch mode {
                case 0: GraphScreen(kind: .tree)
                case 1: GraphScreen(kind: .network)
                default: FameLinesView()
                }
            }
            .navigationTitle("World Tree")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: String.self) { PersonDetailView(personId: $0) }
        }
    }
}

// MARK: - Graph

struct GraphScreen: View {
    enum Kind { case tree, network }
    let kind: Kind
    @EnvironmentObject var state: AppState
    @State private var view: GraphView?
    @State private var focus: String?
    @State private var error: String?
    @State private var up = 4
    @State private var selected: GraphNode?
    @State private var cached = false

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                if kind == .tree {
                    Stepper("Generations up: \(up)", value: $up, in: 1...40).font(.caption)
                }
                Spacer()
                if cached { Badge(text: "offline copy", color: .orange) }
            }.padding(.horizontal)
            if let v = view {
                GraphCanvasView(view: v, selected: $selected)
                if let n = selected {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(n.name).font(.headline)
                            Text("\(n.category) · \(n.layer)\(n.birthYear.map { " · b. \(Fmt.year($0))" } ?? "")").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if !n.isEntity {
                            Button("Center") { focus = n.id; Task { await load() } }.buttonStyle(.bordered)
                            NavigationLink("Profile", value: n.id).buttonStyle(.borderedProminent)
                        }
                    }.padding(.horizontal)
                }
                if v.truncated { Text("Large graph: showing the nearest people only.").font(.caption2).foregroundStyle(.secondary) }
            } else {
                Spacer()
                if let error { Text(error).foregroundStyle(.secondary).padding() } else { ProgressView() }
                Spacer()
            }
        }
        .task(id: "\(state.perspectiveId ?? "")-\(up)-\(kind == .tree)") { await load() }
    }

    private func load() async {
        guard let id = focus ?? state.perspectiveId ?? state.rootPersonId else { error = "Set a root person on the PC (My Family Tree → Set as me) to see your tree."; return }
        do {
            let r: (GraphView, Bool)
            if kind == .tree {
                r = try await APIClient.shared.get("api/people/\(id)/tree", query: ["up": String(up), "down": "2"])
            } else {
                r = try await APIClient.shared.get("api/graph/\(id)", query: ["depth": "2", "max": "250"])
            }
            view = r.0; cached = r.1; error = nil
        } catch { self.error = error.message }
    }
}

/// Layered layout by generation (ancestors above, descendants below), drawn with Canvas. Pinch to zoom, drag to pan, tap to select.
struct GraphCanvasView: View {
    let view: GraphView
    @Binding var selected: GraphNode?
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    private var positions: [String: CGPoint] {
        var byGen: [Int: [GraphNode]] = [:]
        for n in view.nodes { byGen[n.generation, default: []].append(n) }
        var pos: [String: CGPoint] = [:]
        for (g, nodes) in byGen {
            let sorted = nodes.sorted { $0.name < $1.name }
            for (i, n) in sorted.enumerated() {
                let x = (CGFloat(i) - CGFloat(sorted.count - 1) / 2) * 130
                pos[n.id] = CGPoint(x: x, y: CGFloat(-g) * 110)
            }
        }
        return pos
    }

    var body: some View {
        GeometryReader { geo in
            let pos = positions
            let center = CGPoint(x: geo.size.width / 2 + offset.width, y: geo.size.height / 2 + offset.height)
            let tf: (CGPoint) -> CGPoint = { CGPoint(x: center.x + $0.x * scale, y: center.y + $0.y * scale) }
            Canvas { ctx, _ in
                for l in view.links {
                    guard let a = pos[l.from], let b = pos[l.to] else { continue }
                    var path = Path(); path.move(to: tf(a)); path.addLine(to: tf(b))
                    let dashed = l.status == "proposed" || l.status == "disputed" || l.status == "unverified"
                    ctx.stroke(path, with: .color(linkColor(l).opacity(0.7)), style: StrokeStyle(lineWidth: 1.5, dash: dashed ? [5, 4] : []))
                }
                for n in view.nodes {
                    guard let p = pos[n.id] else { continue }
                    let c = tf(p)
                    let r: CGFloat = (n.id == view.focusId ? 13 : 9) * max(scale, 0.6)
                    let rect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
                    let shape = n.isEntity ? Path(roundedRect: rect, cornerRadius: 3) : Path(ellipseIn: rect)
                    ctx.fill(shape, with: .color(Palette.category(n.isEntity ? "entity" : n.category)))
                    if n.id == selected?.id { ctx.stroke(shape, with: .color(.white), lineWidth: 2) }
                    if scale > 0.45 {
                        ctx.draw(Text(n.name).font(.system(size: 10 * min(max(scale, 0.8), 1.6))).foregroundColor(.white),
                                 at: CGPoint(x: c.x, y: c.y + r + 8))
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture()
                .onChanged { v in offset = CGSize(width: lastOffset.width + v.translation.width, height: lastOffset.height + v.translation.height) }
                .onEnded { _ in lastOffset = offset })
            .simultaneousGesture(MagnificationGesture()
                .onChanged { v in scale = min(max(lastScale * v, 0.2), 4) }
                .onEnded { _ in lastScale = scale })
            .onTapGesture { loc in
                selected = view.nodes.min { a, b in dist(tf(pos[a.id] ?? .zero), loc) < dist(tf(pos[b.id] ?? .zero), loc) }
                    .flatMap { dist(tf(pos[$0.id] ?? .zero), loc) < 30 ? $0 : nil }
            }
        }
        .background(Color.black.opacity(0.3))
    }

    private func dist(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
    private func linkColor(_ l: GraphLink) -> Color {
        switch l.category {
        case "biological": return Palette.accent
        case "legal", "marriage": return .pink
        case "professional": return .orange
        case "social": return .cyan
        case "historical": return .yellow
        default: return .gray
        }
    }
}

// MARK: - FameLines

/// FAMELINES — like DNA ThruLines, but for famous people and with no generation ceiling: every documented
/// ancestor, at any depth, with the famous people who descend from them and both lines shown.
struct FameLinesView: View {
    @EnvironmentObject var state: AppState
    @State private var result: FameLinesResponse?
    @State private var includeTraditions = false
    @State private var error: String?
    @State private var info: String?
    @State private var loading = false

    var body: some View {
        List {
            Section {
                Toggle("Include traditional / legendary lines (labelled)", isOn: $includeTraditions).font(.caption)
                if let r = result {
                    Text("\(r.famousCount) famous relatives through \(r.lines.count) ancestors · \(r.ancestorsExplored) ancestors explored · deepest generation \(r.deepestGeneration)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if state.isOwner {
                    Button("Extend FameLines (research deeper ancestry on HQ)") { Task { await extend() } }
                }
                if let info { Text(info).font(.caption).foregroundStyle(.green) }
                ErrorText(error: error)
            }
            if let r = result {
                if r.lines.isEmpty {
                    Section { Text("No famous relatives found yet. FameLines keeps going as research documents more ancestors — it has no 5th-great-grandparent limit.").font(.callout) }
                }
                ForEach(r.lines) { line in
                    Section {
                        NavigationLink { FameLineDetail(line: line) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(line.ancestorName).font(.headline)
                                    if line.isFamousAncestor { Badge(text: "famous ancestor", color: .orange) }
                                    if line.lineProvisional { Badge(text: "provisional", color: .yellow) }
                                }
                                Text("Your \(line.ancestorLabel) · generation \(line.generation)").font(.caption).foregroundStyle(.secondary)
                                ForEach(line.famousRelatives.prefix(4)) { f in
                                    Text("★ \(f.name) — your \(f.relationship)").font(.caption)
                                }
                                if line.famousRelatives.count > 4 { Text("+\(line.famousRelatives.count - 4) more").font(.caption2).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
                if !r.frontier.isEmpty {
                    Section("Research frontier (lines continue beyond here)") {
                        ForEach(r.frontier.prefix(30)) { f in Text("\(f.name) · generation \(f.generation)").font(.caption) }
                    }
                }
            } else if loading {
                ProgressView()
            }
        }
        .task(id: "\(state.perspectiveId ?? "")-\(includeTraditions)") { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        loading = true; defer { loading = false }
        do {
            result = try await APIClient.shared.fetch("api/famelines", query: ["root": state.perspectiveId, "includeTraditions": includeTraditions ? "true" : "false"])
            error = nil
        } catch { self.error = error.message }
    }

    private func extend() async {
        struct Body: Encodable { let personId: String? }
        do {
            let r: RunCreated = try await APIClient.shared.send("POST", "api/famelines/extend", body: Body(personId: state.perspectiveId))
            info = "FameLines research started on HQ (run \(r.runId.prefix(8))). Progress appears in LIVE."
        } catch { self.error = error.message }
    }
}

struct FameLineDetail: View {
    let line: FameLineAncestor
    var body: some View {
        List {
            Section("You → \(line.ancestorName) (\(line.ancestorLabel))") { ChainView(steps: line.lineFromRoot) }
            if let s = line.spouseName { Section { Text("With spouse \(s)").font(.caption) } }
            ForEach(line.famousRelatives) { f in
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(f.name).font(.headline)
                            Badge(text: f.category == "historical" ? "historical" : "famous", color: .orange)
                            if f.layer != "documented" { Badge(text: f.layer, color: .purple) }
                        }
                        Text("Your \(f.relationship)").font(.subheadline).foregroundStyle(Palette.accent)
                        if let o = f.occupation { Text(o).font(.caption).foregroundStyle(.secondary) }
                        if f.half { Text("Half relationship (shares only one ancestor of the couple)").font(.caption2) }
                        if f.provisional { Text("Provisional: some links in this line are not yet verified.").font(.caption2).foregroundStyle(.yellow) }
                        Text("Line from \(line.ancestorName):").font(.caption).padding(.top, 4)
                        ChainView(steps: f.lineFromAncestor)
                        NavigationLink("Open profile", value: f.personId).font(.caption)
                    }
                }
            }
        }
        .navigationTitle(line.ancestorName)
    }
}
