import SwiftUI

/// A spot in the tree: either someone recorded, or an empty dashed box that adds a person there.
struct TreeSlot: Identifiable {
    let id = UUID()
    let anchor: PersonData
    let relation: AddRelation
    let options: AddOptions
    let title: String
    let detail: String
}

/// One box in the drawn tree, keyed so connector lines can find it.
struct TreeNode: Identifiable {
    enum Kind {
        case person(PersonData, note: String?)
        /// A placeholder parent ("Unknown parent") whose real name can be filled in.
        case unnamed(PersonData)
        case slot(TreeSlot)
    }
    let key: String
    let kind: Kind
    var id: String { key }
    var personID: UUID? {
        switch kind { case .person(let p, _), .unnamed(let p): return p.id; case .slot: return nil }
    }
}

/// A connector line between boxes: parents to a child (one bus from the couple), or between partners.
struct TreeEdge {
    enum Kind { case parentChild(parents: [String], child: String), couple(String, String) }
    let kind: Kind
    var dashed = false
}

private struct NodeRectsKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { a, _ in a }
    }
}

private extension View {
    func treeNode(_ key: String) -> some View {
        background(GeometryReader { g in
            Color.clear.preference(key: NodeRectsKey.self, value: [key: g.frame(in: .named("tree"))])
        })
    }
}

/// The family tree, drawn: portraits in boxes joined by lines, centred on one person. Grandparents and parents sit
/// above, brothers and sisters to the left, partners to the right, children below grouped by their other parent.
/// Every missing relative is an empty dashed box: tap it, type a name, and the person is added already linked.
/// Tap anyone to open their page. Center the tree from their page, or press and hold their box.
/// Pinch to zoom (zoom steps are accessibility actions); drag to move around.
struct FamilyCanvas: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let people: [PersonData]
    let graph: FamilyGraph
    let rootID: UUID
    /// First photo of each person, used as their portrait.
    var portraits: [UUID: UUID] = [:]
    @Binding var focusID: UUID
    let onAdd: (TreeSlot) -> Void
    let onOpen: (UUID) -> Void
    let onName: (PersonData) -> Void
    /// Shared with the tree screen so a box can grow into the person's page (iOS zoom transition).
    var zoomNamespace: Namespace.ID? = nil

    @ScaledMetric(relativeTo: .body) private var scaledWide: CGFloat = 112
    @ScaledMetric(relativeTo: .body) private var scaledNarrow: CGFloat = 96
    private var wide: CGFloat { min(scaledWide, 170) }
    private var narrow: CGFloat { min(scaledNarrow, 150) }

    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1
    @State private var natural: CGSize = .zero
    @State private var viewport: CGSize = .zero
    @State private var rects: [String: CGRect] = [:]
    @State private var position = ScrollPosition()
    /// Set when the person in the middle changes (or on first show); the next layout of their box centres once,
    /// so adding someone or a layout shift never pulls the view away from where it was moved.
    @State private var pendingCentre = true
    private var scale: CGFloat { min(max(zoom * pinch, 0.6), 1.8) }

    private var builder: FamilyBuilder { FamilyBuilder(graph: graph, rootID: app.isKeeper ? rootID : nil, lines: app.lines) }
    private var focus: PersonData? { graph.people[focusID] ?? graph.people[rootID] }
    private func person(_ id: UUID) -> PersonData? { graph.people[id] }
    /// A family line picked from the chips above the tree; people outside it fade (their tags still say which line).
    @State private var lineFilter: Side?
    /// People already drawn, and those just added, which spring into place once.
    @State private var seen: Set<UUID> = []
    @State private var fresh: Set<UUID> = []

    private func faded(_ p: PersonData) -> Bool {
        guard let lineFilter else { return false }
        return p.side != lineFilter && p.side != .core
    }

    /// Until the first parent is added, one box asks for a mother and the other empty boxes stay quiet.
    private var quietBoxes: Bool {
        app.isKeeper && graph.parents(of: rootID).isEmpty && people.contains { $0.id == rootID }
    }
    private var isRootFocus: Bool { (focus?.id ?? rootID) == rootID }
    private var you: Bool { isRootFocus && app.isKeeper }

    var body: some View {
        if let focus {
            let layout = makeLayout(focus)
            ScrollView([.horizontal, .vertical]) {
                tree(layout, focus: focus)
                    .fixedSize()
                    .padding(.horizontal, 40).padding(.top, 70).padding(.bottom, 110)
                    .coordinateSpace(.named("tree"))
                    .backgroundPreferenceValue(NodeRectsKey.self) { r in
                        Canvas { ctx, _ in draw(layout.edges, rects: r, in: &ctx) }.accessibilityHidden(true)
                    }
                    .onPreferenceChange(NodeRectsKey.self) { rects = $0 }
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { natural = $0 }
                    .scaleEffect(scale, anchor: .topLeading)
                    .frame(width: natural.width * scale, height: natural.height * scale, alignment: .topLeading)
                    // A tree smaller than the screen sits in the middle, across and down.
                    .frame(minWidth: viewport.width, minHeight: viewport.height, alignment: .center)
            }
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGSize.self) { $0.containerSize } action: { _, size in viewport = size }
            .simultaneousGesture(
                MagnifyGesture()
                    .updating($pinch) { v, state, _ in state = v.magnification }
                    .onEnded { v in zoom = min(max(zoom * v.magnification, 0.6), 1.8) }
            )
            .overlay(alignment: .topLeading) { topBar }
            .overlay(alignment: .topTrailing) { centreButton }
            // Pinch to zoom; the same steps are actions for VoiceOver and Switch Control, without buttons on screen.
            .accessibilityAction(named: "Zoom in") { zoom = min(zoom * 1.25, 1.8) }
            .accessibilityAction(named: "Zoom out") { zoom = max(zoom / 1.25, 0.6) }
            .onChange(of: focusID) { pendingCentre = true }
            .onAppear { seen = Set(people.map(\.id)) }
            .onChange(of: people.map(\.id)) { _, ids in
                fresh = Set(ids).subtracting(seen)
                seen.formUnion(ids)
                // Someone added next to the person in the middle: settle once on them after the new layout is placed.
                // People arriving from a sync elsewhere in the tree don't move the view.
                let near = Set(graph.parents(of: focusID) + graph.children(of: focusID) + graph.partners(of: focusID)
                               + graph.siblings(of: focusID))
                if !fresh.isDisjoint(with: near) {
                    pendingCentre = true
                    // If the middle box didn't move, nothing consumes the flag; clear it so it can't fire later.
                    Task { try? await Task.sleep(for: .seconds(1)); pendingCentre = false }
                }
                // Spring once: clear before the tree next rebuilds, so nobody springs in again.
                if !fresh.isEmpty { Task { try? await Task.sleep(for: .seconds(0.8)); fresh = [] } }
            }
            // A chosen line that is gone, or chips that are hidden, never leave people faded.
            .onChange(of: app.lines) { _, lines in
                if let f = lineFilter, !lines.contains(where: { $0.id == f }) { lineFilter = nil }
            }
            // Centre once the new layout has placed the person (rects come from the current layout).
            .onChange(of: rects["centre:\(focus.id)"]) { if pendingCentre { centre(animated: true) } }
            .onChange(of: viewport) { if pendingCentre { centre(animated: false) } }
        }
    }

    // MARK: Tree

    @ViewBuilder private func tree(_ l: Layout, focus: PersonData) -> some View {
        VStack(spacing: 48) {
            if !l.grand.isEmpty {
                HStack(alignment: .bottom, spacing: 36) {
                    ForEach(l.grand, id: \.key) { g in
                        VStack(spacing: 6) {
                            Text(g.title).font(.caption).foregroundStyle(Palette.muted)
                            HStack(alignment: .top, spacing: 14) { ForEach(g.nodes) { node($0, compact: true) } }
                        }
                    }
                }
            }
            HStack(alignment: .top, spacing: 18) { ForEach(l.parents) { node($0, compact: false) } }
            HStack(alignment: .top, spacing: 18) {
                ForEach(l.siblings) { node($0, compact: true) }
                // One tap on the person in the middle opens their page; there is no separate link to find.
                PersonBox(person: focus, isFocus: true, label: you ? "You" : nil, width: wide,
                          portrait: portraits[focus.id], hint: "Opens their page") { onOpen(focus.id) }
                    .zoomSource(focus.id, in: zoomNamespace)
                    .treeNode("p:\(focus.id)")
                    .treeNode("centre:\(focus.id)") // only the middle box, so centring waits for the new layout
                ForEach(l.partners) { node($0, compact: false) }
            }
            if !l.childGroups.isEmpty {
                HStack(alignment: .top, spacing: 36) {
                    ForEach(l.childGroups, id: \.key) { g in
                        VStack(spacing: 6) {
                            HStack(alignment: .top, spacing: 14) { ForEach(g.nodes) { node($0, compact: true) } }
                            Text(g.title).font(.caption).foregroundStyle(Palette.muted)
                                .multilineTextAlignment(.center).frame(maxWidth: CGFloat(max(g.nodes.count, 1)) * (narrow + 26))
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func node(_ n: TreeNode, compact: Bool) -> some View {
        let w = compact ? narrow : wide
        switch n.kind {
        case .person(let p, let note):
            PersonBox(person: p, compact: compact, width: w, note: note, portrait: portraits[p.id],
                      hint: "Opens their page") { onOpen(p.id) }
                .zoomSource(p.id, in: zoomNamespace)
                .opacity(faded(p) ? 0.35 : 1)
                .accessibilityValue(faded(p) ? "Outside the chosen family line" : "")
                .modifier(SpringIn(active: fresh.contains(p.id) && !reduceMotion))
                .contextMenu {
                    Button("Center the tree on \(p.givenName)", systemImage: "scope") { centerOn(p.id) }
                }
                .accessibilityAction(named: "Center the tree on them") { centerOn(p.id) }
                .treeNode(n.key)
        case .unnamed(let p):
            EmptyBox(title: "Add parent's name", detail: "", compact: compact, width: w) { onName(p) }
                .treeNode(n.key)
        case .slot(let s):
            EmptyBox(title: s.title, detail: "", compact: compact, width: w,
                     emphasized: s.title == "Add your mother",
                     quiet: quietBoxes && s.title != "Add your mother") { onAdd(s) }
                .treeNode(n.key)
        }
    }

    // MARK: Overlays

    private var topBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let lineFilter {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { self.lineFilter = nil }
                } label: {
                    Text("Showing \(app.lineName(lineFilter)) — Show everyone")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink)
                        .padding(.horizontal, 12).frame(minHeight: 44)
                        .background(Palette.goldTint, in: Capsule())
                        .overlay(Capsule().stroke(Palette.goldInk, lineWidth: 1.5))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Showing \(app.lineName(lineFilter)). Show everyone")
            }
            if !isRootFocus {
                Button { focusID = rootID } label: {
                    Label(app.isKeeper ? "Back to you" : "Back to the start", systemImage: "arrow.uturn.backward")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.mulberryInk)
                        .padding(.horizontal, 12).frame(minHeight: 44)
                        .background(Palette.card, in: Capsule())
                        .overlay(Capsule().stroke(Palette.divider))
                }
                .buttonStyle(.plain)
            } else if app.canEdit && people.count < 4 {
                // A first-week hint only; once the tree has a few people it gets out of the way.
                Text("Tap a dashed box to add someone. Tap a person to open their page.")
                    .font(.caption).foregroundStyle(Palette.ink)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Palette.card.opacity(0.95), in: Capsule())
            }
            lineChips
        }
        .padding(12)
    }

    /// Each family line with how many people are on it. Tap one to fade everyone outside it; tap again to clear.
    @ViewBuilder private var lineChips: some View {
        let counts = Dictionary(grouping: people.filter { $0.side.isLine }, by: \.side).mapValues(\.count)
        let lines = app.lines.filter { (counts[$0.id] ?? 0) > 0 }
        if lines.count <= 1, lineFilter != nil {
            Color.clear.frame(width: 0, height: 0).onAppear { lineFilter = nil }
        }
        if lines.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.s) {
                    ForEach(lines) { line in
                        let on = lineFilter == line.id
                        let colors = Palette.line(line.colorIndex)
                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { lineFilter = on ? nil : line.id }
                        } label: {
                            HStack(spacing: Space.xs) {
                                if on { Image(systemName: "checkmark").font(.caption.weight(.bold)).accessibilityHidden(true) }
                                Text("\(SideTag.shortName(line.name)) · \(counts[line.id] ?? 0)")
                            }
                            .font(.caption.weight(.bold))
                            .foregroundStyle(colors.ink)
                            .padding(.horizontal, Space.m)
                            .frame(minHeight: 44)
                            .background(colors.tint, in: Capsule())
                            .overlay(Capsule().stroke(on ? colors.ink : .clear, lineWidth: 1.5))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(line.name), \(counts[line.id] ?? 0) people")
                        .accessibilityHint(on ? "Shows everyone again" : "Fades people outside this line")
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
            .frame(maxWidth: 280)
        }
    }

    /// One control on the tree: put the person in the middle back in the middle, at normal size.
    private var centreButton: some View {
        zoomButton("scope", "Center on \(focus?.givenName ?? "them")") { zoom = 1; centre(animated: true) }
            .background(Palette.card, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).stroke(Palette.divider))
            .padding(Space.m)
    }

    private func zoomButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(Palette.mulberryInk)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func centerOn(_ id: UUID) {
        if reduceMotion { focusID = id } else { withAnimation(.easeInOut(duration: 0.3)) { focusID = id } }
    }

    /// Scrolls so the person in the middle is in the middle of the screen, at the current zoom.
    private func centre(animated: Bool) {
        // The person actually in the middle (the start person when the chosen one no longer exists).
        guard let r = rects["centre:\(focus?.id ?? rootID)"], viewport != .zero else { return }
        pendingCentre = false
        // When the scaled tree is smaller than the screen it is centred, so offset by those margins.
        let marginX = max((viewport.width - natural.width * scale) / 2, 0)
        // Never ask for a spot past the end of the content; the scroll view would bounce back (the "pull-back").
        let maxX = max(natural.width * scale + 2 * marginX - viewport.width, 0)
        let marginY = max((viewport.height - natural.height * scale) / 2, 0)
        let maxY = max(natural.height * scale + 2 * marginY - viewport.height, 0)
        let x = min(max(r.midX * scale + marginX - viewport.width / 2, 0), maxX)
        let y = min(max(r.midY * scale + marginY - viewport.height / 2, 0), maxY)
        if animated && !reduceMotion { withAnimation { position.scrollTo(point: CGPoint(x: x, y: y)) } }
        else { position.scrollTo(point: CGPoint(x: x, y: y)) }
    }

    // MARK: Lines

    private func draw(_ edges: [TreeEdge], rects r: [String: CGRect], in ctx: inout GraphicsContext) {
        let solid = StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
        let dashed = StrokeStyle(lineWidth: 1.2, lineCap: .round, dash: [4, 4])
        for e in edges {
            var path = Path()
            switch e.kind {
            case .couple(let a, let b):
                guard let ra = r[a], let rb = r[b] else { continue }
                let (left, right) = ra.midX < rb.midX ? (ra, rb) : (rb, ra)
                let y = min(left.midY, right.midY)
                path.move(to: CGPoint(x: left.maxX, y: y)); path.addLine(to: CGPoint(x: right.minX, y: y))
            case .parentChild(let parents, let child):
                let ps = parents.compactMap { r[$0] }
                guard let c = r[child], !ps.isEmpty else { continue }
                let joinY = (ps.map(\.maxY).max() ?? 0) + 10
                let xs = ps.map(\.midX)
                for p in ps { path.move(to: CGPoint(x: p.midX, y: p.maxY)); path.addLine(to: CGPoint(x: p.midX, y: joinY)) }
                if xs.count > 1 {
                    path.move(to: CGPoint(x: xs.min()!, y: joinY)); path.addLine(to: CGPoint(x: xs.max()!, y: joinY))
                }
                let startX = xs.reduce(0, +) / CGFloat(xs.count)
                let busY = max(c.minY - 14, joinY)
                path.move(to: CGPoint(x: startX, y: joinY))
                path.addLine(to: CGPoint(x: startX, y: busY))
                path.addLine(to: CGPoint(x: c.midX, y: busY))
                path.addLine(to: CGPoint(x: c.midX, y: c.minY))
            }
            ctx.stroke(path, with: .color(e.dashed ? Palette.orchidMist : Palette.divider), style: e.dashed ? dashed : solid)
        }
    }

    // MARK: Layout

    struct TreeGroup { let key: String; let title: String; let nodes: [TreeNode] }
    struct Layout {
        var grand: [TreeGroup] = []
        var parents: [TreeNode] = []
        var siblings: [TreeNode] = []
        var partners: [TreeNode] = []
        var childGroups: [TreeGroup] = []
        var edges: [TreeEdge] = []
    }

    private func key(_ id: UUID) -> String { "p:\(id)" }

    /// A person's parents as boxes (step-parents tagged), then empty boxes up to two real parents.
    private func parentNodes(of child: PersonData) -> [TreeNode] {
        let real = graph.familyParents(of: child.id)
        var out: [TreeNode] = sortedParents(of: child.id).compactMap { id in
            guard let p = person(id) else { return nil }
            if p.givenName == FamilyBuilder.unknownParentName && app.canEdit { return TreeNode(key: key(id), kind: .unnamed(p)) }
            return TreeNode(key: key(id), kind: .person(p, note: real.contains(id) ? nil : "Step-parent"))
        }
        if app.canEdit && real.count < 2 {
            for i in 0..<(2 - real.count) {
                out.append(TreeNode(key: "s:parent:\(child.id):\(i)", kind: .slot(parentSlot(for: child, index: i, existing: real))))
            }
        }
        return out
    }

    /// Lines from a row of parent boxes to one child: one bus from the real parents, a dashed line from each
    /// step-parent and from each empty parent box.
    private func parentEdges(_ nodes: [TreeNode], to child: UUID) -> [TreeEdge] {
        let real = Set(graph.familyParents(of: child))
        let all = Set(graph.parents(of: child))
        var edges: [TreeEdge] = []
        let solid = nodes.filter { $0.personID.map(real.contains) ?? false }.map(\.key)
        if !solid.isEmpty { edges.append(TreeEdge(kind: .parentChild(parents: solid, child: key(child)))) }
        for n in nodes {
            if let id = n.personID, all.contains(id), !real.contains(id) {
                edges.append(TreeEdge(kind: .parentChild(parents: [n.key], child: key(child)), dashed: true))
            }
            if case .slot(let s) = n.kind, s.anchor.id == child {
                edges.append(TreeEdge(kind: .parentChild(parents: [n.key], child: key(child)), dashed: true))
            }
        }
        // Couples among these parents.
        let people = nodes.compactMap(\.personID)
        for (i, a) in people.enumerated() {
            for b in people.dropFirst(i + 1) where graph.partners(of: a).contains(b) {
                edges.append(TreeEdge(kind: .couple(key(a), key(b)), dashed: graph.partnershipEnded(a, b)))
            }
        }
        return edges
    }

    private func makeLayout(_ focus: PersonData) -> Layout {
        var l = Layout()
        // Grandparents: one group per parent of the focus.
        for pid in sortedParents(of: focus.id) {
            guard let parent = person(pid) else { continue }
            let nodes = parentNodes(of: parent)
            guard !nodes.isEmpty else { continue }
            let title = parent.givenName == FamilyBuilder.unknownParentName ? "Their parents" : "\(parent.givenName)'s parents"
            l.grand.append(TreeGroup(key: pid.uuidString, title: title, nodes: nodes))
            l.edges += parentEdges(nodes, to: pid)
        }
        // Parents.
        l.parents = parentNodes(of: focus)
        // Brothers and sisters, oldest first, then an empty box.
        let sibs = graph.siblings(of: focus.id).sorted { (person($0)?.birthYear ?? 9999) < (person($1)?.birthYear ?? 9999) }
        l.siblings = sibs.compactMap { id in
            person(id).map { TreeNode(key: key(id), kind: .person($0, note: graph.isHalfSibling(focus.id, id) ? "Half brother or sister" : nil)) }
        }
        if app.canEdit {
            l.siblings.insert(TreeNode(key: "s:sibling", kind: .slot(slot(.sibling, of: focus, title: "Add brother or sister", detail: ""))), at: 0)
        }
        l.edges += parentEdges(l.parents, to: focus.id)
        for id in sibs { l.edges += parentEdges(l.parents, to: id).filter { if case .couple = $0.kind { return false }; return true } }
        // Partners: current first, then former; then an empty box.
        let partners = graph.partners(of: focus.id).sorted { a, b in
            let ea = graph.partnershipEnded(focus.id, a) ? 1 : 0, eb = graph.partnershipEnded(focus.id, b) ? 1 : 0
            return (ea, person(a)?.givenName ?? "") < (eb, person(b)?.givenName ?? "")
        }
        l.partners = partners.compactMap { id in
            person(id).map { TreeNode(key: key(id), kind: .person($0, note: graph.partnershipEnded(focus.id, id) ? "Former partner" : "Partner")) }
        }
        for id in partners {
            l.edges.append(TreeEdge(kind: .couple(key(focus.id), key(id)), dashed: graph.partnershipEnded(focus.id, id)))
        }
        if app.canEdit {
            l.partners.append(TreeNode(key: "s:partner", kind: .slot(slot(.partner, of: focus,
                title: partners.isEmpty ? "Add partner" : "Add another partner",
                detail: partners.isEmpty ? "Spouse or partner" : "Current or former"))))
            l.edges.append(TreeEdge(kind: .couple(key(focus.id), "s:partner"), dashed: true))
        }
        // Children, grouped by their other parent.
        let kids = graph.children(of: focus.id)
        let groups = childGroups(of: focus.id, children: kids, partners: partners)
        if !kids.isEmpty || app.canEdit {
            for g in groups {
                var nodes: [TreeNode] = g.children.compactMap { id in
                    person(id).map { TreeNode(key: key(id), kind: .person($0, note: isStepchild(id, of: focus.id) ? "Stepchild" : nil)) }
                }
                for id in g.children {
                    let real = Set(graph.familyParents(of: id))
                    let ps = [focus.id] + (g.otherParent.map { [$0] } ?? [])
                    let solid = ps.filter(real.contains).map(key)
                    if !solid.isEmpty { l.edges.append(TreeEdge(kind: .parentChild(parents: solid, child: key(id)))) }
                    else { l.edges.append(TreeEdge(kind: .parentChild(parents: [key(focus.id)], child: key(id)), dashed: true)) }
                }
                if app.canEdit {
                    var s = slot(.child, of: focus, title: "Add child", detail: "")
                    var o = s.options; o.otherParentID = g.otherParent
                    let other = g.otherParent.flatMap { person($0)?.givenName }
                    s = TreeSlot(anchor: focus, relation: .child, options: o, title: "Add child",
                                 detail: other.map { "with \($0)" } ?? "")
                    let k = "s:child:\(g.key)"
                    nodes.append(TreeNode(key: k, kind: .slot(s)))
                    l.edges.append(TreeEdge(kind: .parentChild(parents: [key(focus.id)] + (g.otherParent.map { [key($0)] } ?? []),
                                                               child: k), dashed: true))
                }
                l.childGroups.append(TreeGroup(key: g.key, title: groupTitle(focus: focus, otherParent: g.otherParent, single: groups.count == 1),
                                           nodes: nodes))
            }
        }
        return l
    }

    private func isStepchild(_ child: UUID, of parent: UUID) -> Bool {
        graph.relationships.contains { $0.kind == .parent && $0.fromID == parent && $0.toID == child && $0.qualifier == .step }
    }

    struct ChildGroup { let key: String; let otherParent: UUID?; let children: [UUID] }

    private func childGroups(of id: UUID, children: [UUID], partners: [UUID]) -> [ChildGroup] {
        var byOther: [UUID?: [UUID]] = [:]
        for c in children { byOther[graph.otherParent(of: c, besides: id), default: []].append(c) }
        let sortKids: ([UUID]) -> [UUID] = { $0.sorted { (person($0)?.birthYear ?? 9999) < (person($1)?.birthYear ?? 9999) } }
        var groups: [ChildGroup] = []
        // One group per partner (even with no children yet, so "Add child with ..." is always there).
        for p in partners { groups.append(ChildGroup(key: p.uuidString, otherParent: p, children: sortKids(byOther[p] ?? []))) }
        // Children whose other parent isn't a recorded partner.
        for (other, kids) in byOther where other.map({ !partners.contains($0) }) ?? true {
            if let other { groups.append(ChildGroup(key: other.uuidString, otherParent: other, children: sortKids(kids))) }
        }
        let alone = sortKids(byOther[nil] ?? [])
        if partners.isEmpty || !alone.isEmpty { groups.append(ChildGroup(key: "none", otherParent: nil, children: alone)) }
        return groups
    }

    private func groupTitle(focus: PersonData, otherParent: UUID?, single: Bool) -> String {
        let whose = you ? "Your children" : "\(focus.givenName)'s children"
        guard let other = otherParent, let name = person(other)?.givenName else {
            return single ? whose : "\(whose), other parent not recorded"
        }
        return "\(whose) with \(name)"
    }

    // MARK: Helpers


    private func sortedParents(of id: UUID) -> [UUID] {
        graph.parents(of: id).sorted {
            ((person($0)?.side.rawValue ?? ""), person($0)?.givenName ?? "") < ((person($1)?.side.rawValue ?? ""), person($1)?.givenName ?? "")
        }
    }

    private func slot(_ r: AddRelation, of anchor: PersonData, title: String, detail: String) -> TreeSlot {
        TreeSlot(anchor: anchor, relation: r, options: builder.defaultOptions(for: r, of: anchor), title: title, detail: detail)
    }

    /// The keeper's two empty parent boxes go on the two sides; other people's follow the suggested line.
    private func parentSlot(for child: PersonData, index: Int, existing: [UUID]) -> TreeSlot {
        var o = builder.defaultOptions(for: .parent, of: child)
        let isKeeperChild = child.id == rootID && app.isKeeper
        if isKeeperChild && existing.isEmpty {
            let p = builder.rootParentPlacements()[index]
            o.side = p.side; o.isPrivate = p.isPrivate; o.newLine = p.newLine
        }
        let title = (isKeeperChild && existing.isEmpty && index == 0) ? "Add your mother" : "Add parent"
        return TreeSlot(anchor: child, relation: .parent, options: o, title: title, detail: "")
    }
}

// MARK: Pieces

/// A recorded person in the tree.
struct PersonBox: View {
    @EnvironmentObject private var app: AppState
    let person: PersonData
    var compact = false
    var isFocus = false
    var label: String?
    var width: CGFloat = 108
    /// A short relationship word under the name, such as "Former partner" or "Half-sibling".
    var note: String? = nil
    /// The attachment of the person's first photo, shown as their portrait.
    var portrait: UUID? = nil
    var hint = "Opens their page"
    var action: (() -> Void)?

    var body: some View {
        if let action {
            Button(action: action) { card }
                .buttonStyle(.plain)
                .accessibilityLabel(accessibilityText)
                .accessibilityHint(hint)
        } else {
            card
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilityText)
        }
    }

    private var card: some View {
        VStack(spacing: 4) {
            if let portrait {
                SealedImage(attachmentID: portrait)
                    .frame(width: compact ? 44 : 56, height: compact ? 44 : 56)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(ring, lineWidth: 2))
                    .accessibilityHidden(true)
            } else {
                InitialBadge(person: person, size: compact ? 44 : 56)
            }
            Text(label ?? person.givenName)
                .font(Typeface.serif(compact ? 15 : 17, relativeTo: .headline)).foregroundStyle(Palette.ink)
                .lineLimit(2).multilineTextAlignment(.center)
            if !person.familyName.isEmpty && label == nil {
                Text(person.familyName).font(.caption2).foregroundStyle(Palette.muted).lineLimit(2)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            // Only when it differs from the current last name (change 43).
            if label == nil, let born = PersonNames.bornAs(person) {
                Text("born \(born)").font(.caption2).foregroundStyle(Palette.muted).lineLimit(2)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            if let years = years { Text(years).font(.caption2).foregroundStyle(Palette.muted) }
            // Both, always: the relationship and the family line in words, so color is never the only sign.
            if let note { Tag(text: note, kind: .plum) }
            if person.side.isLine { SideTag(side: person.side) }
        }
        .frame(width: width)
        .frame(minHeight: min(width, 120))
        .padding(6)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(isFocus ? Palette.antiqueGold : Palette.divider, lineWidth: isFocus ? 2.5 : 1))
        .overlay(alignment: .top) {
            // The family line's color along the top edge; the line's name is on the person's profile.
            if let c = app.lineColor(person.side) {
                Capsule().fill(Palette.line(c).ink).frame(width: width * 0.4, height: 4).padding(.top, 3)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
    }

    private var ring: Color { app.lineColor(person.side).map { Palette.line($0).ink } ?? Palette.orchidMist }

    private var years: String? {
        let b = person.birthYear.map(String.init), d = person.deathYear.map(String.init)
        switch (b, d) {
        case let (b?, d?): return "\(b) – \(d)"
        case let (b?, nil): return person.isLiving ? "b. \(b)" : "\(b) –"
        case let (nil, d?): return "d. \(d)"
        default: return nil
        }
    }

    private var accessibilityText: String {
        let name = [label == nil ? nil : "You", PersonNames.described(person)]
            .compactMap { $0 }.joined(separator: ", ")
        return [name, years, note, person.side.isLine ? app.lineName(person.side) : nil]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// An empty dashed box that adds a relative in that spot.
struct EmptyBox: View {
    let title: String
    let detail: String
    var compact = false
    var width: CGFloat = 108
    var emphasized = false
    var quiet = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: "plus.circle.fill").font(emphasized ? .largeTitle : .title3).foregroundStyle(Palette.mulberryInk).accessibilityHidden(true)
                Text(title).font(emphasized ? .subheadline.weight(.semibold) : .caption.weight(.semibold)).foregroundStyle(Palette.mulberryInk)
                    .multilineTextAlignment(.center).lineLimit(3)
                if !detail.isEmpty { Text(detail).font(.caption2).foregroundStyle(Palette.muted).multilineTextAlignment(.center) }
            }
            .frame(width: emphasized ? width + 16 : width)
            .frame(minHeight: emphasized ? 140 : min(width, 120))
            .padding(6)
            .background(Palette.plumTint.opacity(quiet ? 0.25 : 0.5), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Palette.mulberryInk.opacity(quiet ? 0.35 : 1), style: StrokeStyle(lineWidth: emphasized ? 2.5 : 1.5, dash: [5, 4])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(quiet ? 0.45 : 1)
        .accessibilityLabel(detail.isEmpty ? title : "\(title), \(detail)")
    }
}

/// A person who was just added grows out of the spot where the dashed box was, once. Off with Reduce Motion.
private struct SpringIn: ViewModifier {
    let active: Bool
    @State private var scale: CGFloat

    init(active: Bool) {
        self.active = active
        _scale = State(initialValue: active ? 0.6 : 1)
    }

    func body(content: Content) -> some View {
        content
            .scaleEffect(scale)
            .onAppear { if active { pop() } }
            .onChange(of: active) { _, on in if on { pop() } }
    }

    private func pop() {
        scale = 0.6
        DispatchQueue.main.async {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.6)) { scale = 1 }
        }
    }
}

extension View {
    /// Marks a person's box as where their page grows from. The system zoom turns into a fade with Reduce Motion.
    @ViewBuilder func zoomSource(_ id: UUID, in ns: Namespace.ID?) -> some View {
        if let ns { self.matchedTransitionSource(id: id, in: ns) } else { self }
    }
}
