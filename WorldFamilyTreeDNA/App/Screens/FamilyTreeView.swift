import SwiftUI
import WorldTreeKit

/// Interactive tree. The layout is computed for the generations around the focus person and only the part inside
/// the viewport is drawn, so very large trees stay smooth. Tapping a person selects them; "Focus here" moves the
/// view, which is how any number of generations can be explored.
struct FamilyTreeView: View {
    @EnvironmentObject var model: AppModel

    enum Mode: String, CaseIterable, Identifiable { case ancestors = "Ancestors", descendants = "Descendants"; var id: String { rawValue } }
    enum Lineage: String, CaseIterable, Identifiable {
        case biological = "Biological", combined = "Biological + adoptive", documented = "Documented history only"
        var id: String { rawValue }
        var filter: FamilyGraph.EdgeFilter {
            switch self { case .biological: return .biological; case .combined: return .familial; case .documented: return .documentedBiological }
        }
    }

    @State private var graph: FamilyGraph?
    @State private var loading = false
    @State private var treeScope: String = "all"
    @State private var mode: Mode = .ancestors
    @State private var lineage: Lineage = .combined
    @State private var depth = 5
    @State private var focusId: String?
    @State private var selected: Int?
    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero
    @State private var search = ""
    @State private var showGenerations = false
    @State private var addRelativeFor: AddRelativeRequest?
    @State private var showNewPerson = false
    @State private var loadedRevision = -1

    var body: some View {
        let trees = (try? model.store.trees()) ?? []
        VStack(spacing: 0) {
            controls(trees: trees)
            ZStack {
                if let graph, let focus = focusIndex(graph) {
                    TreeCanvas(graph: graph, layout: layout(graph: graph, focus: focus), scale: $scale, baseScale: $baseScale,
                               offset: $offset, baseOffset: $baseOffset, selected: $selected,
                               onAdd: { idx, kind in addRelativeFor = AddRelativeRequest(personId: graph.nodes[idx].id, kind: kind) })
                } else if loading {
                    ProgressView("Loading tree…")
                } else {
                    ContentUnavailableView {
                        Label("No family tree yet", systemImage: "tree")
                    } description: {
                        Text("Add yourself, import a GEDCOM file, or load the demonstration data from Settings.")
                    } actions: {
                        Button("Add a person") { showNewPerson = true }
                        NavigationLink("Import GEDCOM", value: Route.screen(.importExport))
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            if let g = graph, let s = selected, s < g.count { selectionBar(g, s) }
        }
        .screenBackground()
        .navigationTitle("Family Tree")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "Find a person")
        .searchSuggestions { suggestions }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { showGenerations = true } label: { Image(systemName: "list.number") }.accessibilityLabel("All generations")
                Button { showNewPerson = true } label: { Image(systemName: "person.badge.plus") }.accessibilityLabel("Add person")
                Button { resetView() } label: { Image(systemName: "scope") }.accessibilityLabel("Re-centre")
            }
        }
        .sheet(isPresented: $showGenerations) {
            if let g = graph, let f = focusIndex(g) { GenerationsSheet(graph: g, focus: f, filter: lineage.filter) }
        }
        .sheet(item: $addRelativeFor) { req in
            NavigationStack { PersonEditorView(mode: .relative(req)) }
        }
        .sheet(isPresented: $showNewPerson) {
            NavigationStack { PersonEditorView(mode: .new(treeId: treeScope == "all" ? nil : treeScope)) }
        }
        .task(id: model.revision) { await reload() }
        .onChange(of: treeScope) { _, _ in Task { await reload(force: true) } }
    }

    // MARK: Controls

    func controls(trees: [FamilyTree]) -> some View {
        VStack(spacing: 8) {
            HStack {
                Picker("Tree", selection: $treeScope) {
                    Text("WorldTree (all trees)").tag("all")
                    ForEach(trees) { t in Text(t.isDemo ? "\(t.name) · DEMO" : t.name).tag(t.id) }
                }
                .pickerStyle(.menu)
                Spacer()
                Picker("Mode", selection: $mode) { ForEach(Mode.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).frame(maxWidth: 220)
            }
            HStack {
                Picker("Lineage", selection: $lineage) { ForEach(Lineage.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.menu)
                Spacer()
                Stepper("\(depth) generations", value: $depth, in: 2...(mode == .ancestors ? 12 : 10)).font(.caption).fixedSize()
            }
        }
        .padding(.horizontal).padding(.vertical, 6)
        .background(.bar)
    }

    @ViewBuilder var suggestions: some View {
        if search.count >= 2 {
            let hits = (try? model.store.searchPersons(search, treeIds: treeScope == "all" ? nil : [treeScope], limit: 12)) ?? []
            ForEach(hits) { p in
                Button { focusId = p.id; search = ""; resetView() } label: { PersonRow(person: p) }
            }
        }
    }

    func selectionBar(_ g: FamilyGraph, _ s: Int) -> some View {
        let n = g.nodes[s]
        return HStack(spacing: 10) {
            VStack(alignment: .leading) {
                Text(n.name).font(.headline)
                Text(lifeText(n)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            NavigationLink(value: Route.person(n.id)) { Text("Profile") }.buttonStyle(.bordered)
            Button("Focus here") { focusId = n.id; selected = nil; resetView() }.buttonStyle(.borderedProminent)
        }
        .padding()
        .background(.thinMaterial)
    }

    // MARK: Data

    func reload(force: Bool = false) async {
        guard force || loadedRevision != model.revision || graph == nil else { return }
        loading = true
        let store = model.store
        let scope = treeScope == "all" ? nil : [treeScope]
        let result = await model.background { try FamilyGraph.load(from: store, treeIds: scope) }
        loading = false
        loadedRevision = model.revision
        if case .success(let g) = result { graph = g.count == 0 ? nil : g }
        if focusId == nil { focusId = model.rootId }
    }

    func focusIndex(_ g: FamilyGraph) -> Int? {
        if let f = focusId, let i = g.node(f) { return i }
        if let r = model.rootId, let i = g.node(r) { return i }
        if let t = try? model.store.trees().first(where: { treeScope == "all" || $0.id == treeScope }), let r = t.rootPersonId, let i = g.node(r) { return i }
        return g.count > 0 ? 0 : nil
    }

    func resetView() { scale = 1; baseScale = 1; offset = CGSize(width: 24, height: 0); baseOffset = offset }

    func layout(graph g: FamilyGraph, focus: Int) -> TreeLayout {
        mode == .ancestors ? TreeLayout.pedigree(g, focus: focus, depth: depth, filter: lineage.filter)
                           : TreeLayout.descendants(g, focus: focus, depth: depth, filter: lineage.filter)
    }
}

func lifeText(_ n: FamilyGraph.Node) -> String {
    func y(_ v: Int?) -> String { v.map { $0 < 0 ? "\(-$0) BCE" : "\($0)" } ?? "?" }
    if n.birthYear == nil && n.deathYear == nil { return "" }
    return "\(y(n.birthYear)) – \(n.deathYear == nil ? "" : y(n.deathYear))"
}

struct AddRelativeRequest: Identifiable, Hashable {
    enum Kind: String { case father, mother, parent, child, partner }
    var id: String { personId + kind.rawValue }
    var personId: String
    var kind: Kind
}

// MARK: Layout

struct TreeLayout {
    struct Item: Identifiable {
        var id: Int { slot }
        let slot: Int
        let node: Int?          // nil = empty slot (missing parent)
        let point: CGPoint
        let generation: Int
        let duplicateOf: Int?   // pedigree collapse: the slot where this ancestor first appears
        let missingKind: AddRelativeRequest.Kind?
        let childNode: Int?
    }
    struct Line {
        let from: CGPoint
        let to: CGPoint
        let status: EvidenceStatus
        let parentType: ParentType
        let layer: HistoricityLayer
    }
    var items: [Item] = []
    var lines: [Line] = []
    var size: CGSize = .zero
    static let nodeSize = CGSize(width: 170, height: 58)
    static let column: CGFloat = 220
    static let row: CGFloat = 70

    static func pedigree(_ g: FamilyGraph, focus: Int, depth: Int, filter: FamilyGraph.EdgeFilter) -> TreeLayout {
        var L = TreeLayout()
        let height = CGFloat(1 << depth) * row
        L.size = CGSize(width: CGFloat(depth + 1) * column, height: height)
        var slotNode: [Int: Int] = [1: focus]
        var firstSlot: [Int: Int] = [:]
        for gen in 0...depth {
            let first = 1 << gen
            let span = height / CGFloat(first)
            for s in first..<(first << 1) {
                let p = CGPoint(x: CGFloat(gen) * column + nodeSize.width / 2, y: (CGFloat(s - first) + 0.5) * span)
                if let n = slotNode[s] {
                    let dup = firstSlot[n]
                    if dup == nil { firstSlot[n] = s }
                    L.items.append(Item(slot: s, node: n, point: p, generation: gen, duplicateOf: dup, missingKind: nil, childNode: nil))
                    guard gen < depth else { continue }
                    // Choose up to two parents: father slot 2s, mother slot 2s+1.
                    let ps = g.parents[n].filter { filter.allows($0) }.sorted { $0.status < $1.status }
                    var father = ps.first { g.nodes[$0.other].sex == .male }
                    var mother = ps.first { g.nodes[$0.other].sex == .female }
                    for e in ps where father == nil || mother == nil {
                        if e.other == father?.other || e.other == mother?.other { continue }
                        if father == nil { father = e } else if mother == nil { mother = e }
                    }
                    let childP = p
                    for (k, e) in [(2 * s, father), (2 * s + 1, mother)] {
                        let pp = CGPoint(x: CGFloat(gen + 1) * column + nodeSize.width / 2, y: (CGFloat(k - (first << 1)) + 0.5) * (height / CGFloat(first << 1)))
                        if let e {
                            slotNode[k] = e.other
                            L.lines.append(Line(from: CGPoint(x: childP.x + nodeSize.width / 2, y: childP.y), to: CGPoint(x: pp.x - nodeSize.width / 2, y: pp.y),
                                                status: e.status, parentType: e.parentType, layer: e.layer))
                        } else {
                            L.items.append(Item(slot: k, node: nil, point: pp, generation: gen + 1, duplicateOf: nil,
                                                missingKind: k % 2 == 0 ? .father : .mother, childNode: n))
                        }
                    }
                }
            }
        }
        return L
    }

    static func descendants(_ g: FamilyGraph, focus: Int, depth: Int, filter: FamilyGraph.EdgeFilter, cap: Int = 4000) -> TreeLayout {
        var L = TreeLayout()
        var nextRow: CGFloat = 0
        var count = 0
        var seen = Set<Int>()
        var slot = 0
        @discardableResult
        func place(_ n: Int, gen: Int) -> CGPoint {
            count += 1
            slot += 1
            let mySlot = slot
            let kids = gen < depth && count < cap && !seen.contains(n) ? g.children[n].filter { filter.allows($0) } : []
            seen.insert(n)
            var pts: [(CGPoint, FamilyGraph.Edge)] = []
            for e in kids { pts.append((place(e.other, gen: gen + 1), e)) }
            let y: CGFloat
            if pts.isEmpty { y = nextRow * row + row / 2; nextRow += 1 } else { y = (pts.first!.0.y + pts.last!.0.y) / 2 }
            let p = CGPoint(x: CGFloat(gen) * column + nodeSize.width / 2, y: y)
            L.items.append(Item(slot: mySlot, node: n, point: p, generation: gen, duplicateOf: nil, missingKind: nil, childNode: nil))
            for (cp, e) in pts {
                L.lines.append(Line(from: CGPoint(x: p.x + nodeSize.width / 2, y: p.y), to: CGPoint(x: cp.x - nodeSize.width / 2, y: cp.y),
                                    status: e.status, parentType: e.parentType, layer: e.layer))
            }
            return p
        }
        place(focus, gen: 0)
        L.size = CGSize(width: CGFloat(depth + 1) * column, height: max(nextRow, 1) * row)
        return L
    }
}

// MARK: Canvas

struct TreeCanvas: View {
    let graph: FamilyGraph
    let layout: TreeLayout
    @Binding var scale: CGFloat
    @Binding var baseScale: CGFloat
    @Binding var offset: CGSize
    @Binding var baseOffset: CGSize
    @Binding var selected: Int?
    let onAdd: (Int, AddRelativeRequest.Kind) -> Void

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let origin = CGPoint(x: offset.width, y: offset.height + (size.height - layout.size.height * scale) / 2)
            let visible = CGRect(x: -origin.x / scale, y: -origin.y / scale, width: size.width / scale, height: size.height / scale).insetBy(dx: -200, dy: -100)
            let items = layout.items.filter { visible.contains($0.point) }
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    for l in layout.lines where visible.contains(l.from) || visible.contains(l.to) {
                        var path = Path()
                        let a = CGPoint(x: origin.x + l.from.x * scale, y: origin.y + l.from.y * scale)
                        let b = CGPoint(x: origin.x + l.to.x * scale, y: origin.y + l.to.y * scale)
                        let mid = (a.x + b.x) / 2
                        path.move(to: a)
                        path.addCurve(to: b, control1: CGPoint(x: mid, y: a.y), control2: CGPoint(x: mid, y: b.y))
                        let dashed = !l.parentType.isGenetic || l.layer != .documented
                        ctx.stroke(path, with: .color(Theme.color(for: l.status).opacity(0.85)),
                                   style: StrokeStyle(lineWidth: max(1, 2 * scale), dash: dashed ? [6 * scale, 4 * scale] : []))
                    }
                    if scale < 0.45 {
                        // Zoomed out: draw people as simple shapes (fast for thousands of nodes).
                        for it in items {
                            let w = TreeLayout.nodeSize.width * scale, h = TreeLayout.nodeSize.height * scale
                            let r = CGRect(x: origin.x + it.point.x * scale - w / 2, y: origin.y + it.point.y * scale - h / 2, width: w, height: h)
                            if let n = it.node {
                                let c: Color = graph.nodes[n].sex == .female ? .pink : graph.nodes[n].sex == .male ? .blue : Theme.gold
                                ctx.fill(Path(roundedRect: r, cornerRadius: 4 * scale), with: .color(c.opacity(it.node == selected ? 0.9 : 0.45)))
                            } else {
                                ctx.stroke(Path(roundedRect: r, cornerRadius: 4 * scale), with: .color(.gray.opacity(0.4)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                            }
                        }
                    }
                }
                if scale >= 0.45 {
                    ForEach(items) { it in
                        nodeView(it)
                            .frame(width: TreeLayout.nodeSize.width, height: TreeLayout.nodeSize.height)
                            .scaleEffect(scale)
                            .position(x: origin.x + it.point.x * scale, y: origin.y + it.point.y * scale)
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { v in offset = CGSize(width: baseOffset.width + v.translation.width, height: baseOffset.height + v.translation.height) }
                    .onEnded { _ in baseOffset = offset }
                    .simultaneously(with: MagnifyGesture()
                        .onChanged { v in
                            let newScale = min(2.5, max(0.03, baseScale * v.magnification))
                            let c = CGPoint(x: size.width / 2, y: size.height / 2)
                            let k = newScale / scale
                            offset = CGSize(width: c.x - (c.x - offset.width) * k, height: offset.height * k)
                            scale = newScale
                        }
                        .onEnded { _ in baseScale = scale; baseOffset = offset })
            )
            .overlay(alignment: .bottomTrailing) {
                HStack {
                    Button { zoom(0.7, size) } label: { Image(systemName: "minus.magnifyingglass") }
                    Button { zoom(1.4, size) } label: { Image(systemName: "plus.magnifyingglass") }
                }
                .padding(8).background(.thinMaterial, in: Capsule()).padding()
            }
            .overlay(alignment: .bottomLeading) {
                Text("\(items.count) shown · \(layout.items.filter { $0.node != nil }.count) in view range")
                    .font(.caption2).padding(6).background(.thinMaterial, in: Capsule()).padding()
            }
        }
    }

    func zoom(_ k: CGFloat, _ size: CGSize) {
        let newScale = min(2.5, max(0.03, scale * k))
        let c = size.width / 2
        offset = CGSize(width: c - (c - offset.width) * (newScale / scale), height: offset.height * (newScale / scale))
        scale = newScale; baseScale = newScale; baseOffset = offset
    }

    @ViewBuilder
    func nodeView(_ it: TreeLayout.Item) -> some View {
        if let n = it.node {
            let node = graph.nodes[n]
            Button { selected = n } label: {
                HStack(spacing: 8) {
                    PersonAvatar(name: node.name, sex: node.sex, size: 32)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(node.name).font(.caption.weight(.semibold)).lineLimit(1)
                        Text(lifeText(node)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        HStack(spacing: 4) {
                            if it.duplicateOf != nil { Text("↺ repeated ancestor").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.gold) }
                            if node.layer != .documented { Text(node.layer.label).font(.system(size: 9)).foregroundStyle(.indigo) }
                            if graph.provisionalMerges.contains(n) { Text("unconfirmed link").font(.system(size: 9)).foregroundStyle(.orange) }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected == n ? Theme.gold : Theme.cardBorder, lineWidth: selected == n ? 2.5 : 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(node.name), \(lifeText(node))")
        } else if let child = it.childNode, let kind = it.missingKind {
            Button { onAdd(child, kind) } label: {
                Label("Add \(kind.rawValue)", systemImage: "plus")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(style: StrokeStyle(lineWidth: 1, dash: [4, 4])).foregroundStyle(.secondary))
            }
            .buttonStyle(.plain)
        }
    }
}

/// Every generation of ancestors (no depth limit), counted and listed.
struct GenerationsSheet: View {
    let graph: FamilyGraph
    let focus: Int
    let filter: FamilyGraph.EdgeFilter
    @Environment(\.dismiss) var dismiss

    var body: some View {
        let depth = graph.ancestors(of: focus, filter: filter).depth
        let byGen = Dictionary(grouping: depth.keys, by: { depth[$0]! })
        let maxGen = byGen.keys.max() ?? 0
        NavigationStack {
            List {
                Section {
                    Text("\(depth.count - 1) distinct ancestors across \(maxGen) generations (pedigree collapse counted once).").font(.footnote)
                }
                ForEach(1...max(1, maxGen), id: \.self) { g in
                    if let ids = byGen[g] {
                        Section("Generation \(g) · \(ids.count) of \(1 << min(g, 62)) possible") {
                            ForEach(ids.sorted { graph.nodes[$0].name < graph.nodes[$1].name }.prefix(500), id: \.self) { i in
                                NavigationLink(value: Route.person(graph.nodes[i].id)) {
                                    VStack(alignment: .leading) { Text(graph.nodes[i].name); Text(lifeText(graph.nodes[i])).font(.caption).foregroundStyle(.secondary) }
                                }
                            }
                        }
                    }
                }
            }
            .withRoutes()
            .navigationTitle("All generations")
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}
