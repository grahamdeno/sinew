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

/// The family tree as a picture, centred on one person. Their parents and grandparents sit above, partner beside,
/// brothers and sisters next to them, children below. Every missing relative is an empty dashed box: tap it and
/// type a name, and the person is added already linked. Tap anyone in the tree to build out from them.
struct FamilyCanvas: View {
    @EnvironmentObject private var app: AppState
    let people: [PersonData]
    let graph: FamilyGraph
    let rootID: UUID
    @Binding var focusID: UUID
    let onAdd: (TreeSlot) -> Void
    let onOpen: (UUID) -> Void
    /// Opens the editor for a placeholder ("Unknown parent") so its real name can be filled in.
    let onName: (PersonData) -> Void
    @ScaledMetric(relativeTo: .body) private var scaledWide: CGFloat = 108
    @ScaledMetric(relativeTo: .body) private var scaledNarrow: CGFloat = 92
    // Capped so two boxes and the gap still fit across a small iPhone at the largest text sizes.
    private var wide: CGFloat { min(scaledWide, 150) }
    private var narrow: CGFloat { min(scaledNarrow, 130) }

    private var builder: FamilyBuilder { FamilyBuilder(graph: graph, rootID: app.isKeeper ? rootID : nil) }
    private var focus: PersonData? { graph.people[focusID] ?? graph.people[rootID] }
    private func person(_ id: UUID) -> PersonData? { graph.people[id] }
    private var isRootFocus: Bool { (focus?.id ?? rootID) == rootID }
    /// "You" wording only for the keeper, whose own person is the centre.
    private var you: Bool { isRootFocus && app.isKeeper }

    var body: some View {
        if let focus {
            VStack(spacing: 6) {
                if !isRootFocus {
                    Button { withAnimation { focusID = rootID } } label: {
                        Label(app.isKeeper ? "Back to you" : "Back to the start", systemImage: "arrow.uturn.backward")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.mulberry)
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                grandparents(of: focus)
                parents(of: focus)
                centre(focus)
                siblings(of: focus)
                children(of: focus)
            }
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: Rows

    @ViewBuilder private func grandparents(of focus: PersonData) -> some View {
        let parentIDs = sortedParents(of: focus.id)
        if !parentIDs.isEmpty {
            RowLabel(text: you ? "Grandparents" : "\(focus.givenName)'s grandparents")
            ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 14) {
                ForEach(parentIDs, id: \.self) { pid in
                    if let parent = person(pid) {
                        VStack(spacing: 6) {
                            HStack(spacing: 8) { parentBoxes(of: parent, compact: true) }
                            Text(parent.givenName == FamilyBuilder.unknownParentName ? "Their parents" : "\(parent.givenName)'s parents")
                                .font(.caption).foregroundStyle(Palette.muted)
                        }
                    }
                }
            }
            .padding(.horizontal, 2)
            }
            Connector()
        }
    }

    @ViewBuilder private func parents(of focus: PersonData) -> some View {
        RowLabel(text: you ? "Your parents" : "\(focus.givenName)'s parents")
        HStack(spacing: 10) { parentBoxes(of: focus, compact: false) }
        Connector()
    }

    /// Recorded parents, then empty boxes up to two. For the keeper, each empty box names its family line.
    @ViewBuilder private func parentBoxes(of child: PersonData, compact: Bool) -> some View {
        let ids = sortedParents(of: child.id)
        let real = graph.familyParents(of: child.id)
        ForEach(ids, id: \.self) { id in
            if let p = person(id) {
                if p.givenName == FamilyBuilder.unknownParentName && app.canEdit {
                    EmptyBox(title: "Add parent's name", detail: "", compact: compact, width: compact ? narrow : wide) { onName(p) }
                } else {
                    PersonBox(person: p, compact: compact, width: compact ? narrow : wide,
                              note: real.contains(id) ? nil : "Step-parent") { tapped(id) }
                }
            }
        }
        if app.canEdit && real.count < 2 {
            ForEach(0..<(2 - real.count), id: \.self) { i in
                let slot = parentSlot(for: child, index: i, existing: real)
                EmptyBox(title: slot.title, detail: slot.detail, compact: compact, width: compact ? narrow : wide) { onAdd(slot) }
            }
        }
    }

    @ViewBuilder private func centre(_ focus: PersonData) -> some View {
        // Current partners first, then former ones.
        let partners = graph.partners(of: focus.id).sorted { a, b in
            let ea = graph.partnershipEnded(focus.id, a) ? 1 : 0, eb = graph.partnershipEnded(focus.id, b) ? 1 : 0
            return (ea, person(a)?.givenName ?? "") < (eb, person(b)?.givenName ?? "")
        }
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .center, spacing: 10) {
                VStack(spacing: 6) {
                    PersonBox(person: focus, isFocus: true, label: you ? "You" : nil, width: wide, action: nil)
                    Button { onOpen(focus.id) } label: {
                        Text("Open profile").font(.caption.weight(.semibold)).foregroundStyle(Palette.mulberry)
                            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if !partners.isEmpty || app.canEdit {
                    Image(systemName: "heart.fill").font(.caption).foregroundStyle(Palette.orchidMist).accessibilityHidden(true)
                }
                ForEach(partners, id: \.self) { id in
                    if let p = person(id) {
                        PersonBox(person: p, width: wide,
                                  note: graph.partnershipEnded(focus.id, id) ? "Former partner" : "Partner") { tapped(id) }
                    }
                }
                if app.canEdit {
                    EmptyBox(title: partners.isEmpty ? "Add partner" : "Add another partner",
                             detail: partners.isEmpty ? "Spouse or partner" : "Current or former",
                             compact: !partners.isEmpty, width: partners.isEmpty ? wide : narrow) {
                        onAdd(slot(.partner, of: focus, title: "Add partner", detail: ""))
                    }
                }
            }
            .padding(.horizontal, 2)
        }
    }

    @ViewBuilder private func siblings(of focus: PersonData) -> some View {
        let ids = graph.siblings(of: focus.id).sorted { (person($0)?.birthYear ?? 9999) < (person($1)?.birthYear ?? 9999) }
        if !ids.isEmpty || app.canEdit {
            RowLabel(text: you ? "Your brothers and sisters" : "\(focus.givenName)'s brothers and sisters")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(ids, id: \.self) { id in
                        if let p = person(id) {
                            PersonBox(person: p, compact: true, width: narrow,
                                      note: graph.isHalfSibling(focus.id, id) ? "Half-sibling" : nil) { tapped(id) }
                        }
                    }
                    if app.canEdit {
                        EmptyBox(title: "Add brother or sister", detail: "", compact: true, width: narrow) {
                            onAdd(slot(.sibling, of: focus, title: "Add brother or sister", detail: ""))
                        }
                    }
                }
                .padding(.horizontal, 2)
            }
        }
    }

    /// Children grouped by their other parent, so each marriage's children sit together, each group with its
    /// own "Add child" box that already knows both parents.
    @ViewBuilder private func children(of focus: PersonData) -> some View {
        let ids = graph.children(of: focus.id)
        let partners = graph.partners(of: focus.id)
        let groups = childGroups(of: focus.id, children: ids, partners: partners)
        if !ids.isEmpty || app.canEdit {
            Connector()
            ForEach(groups, id: \.key) { group in
                RowLabel(text: groupTitle(focus: focus, otherParent: group.otherParent, single: groups.count == 1))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(group.children, id: \.self) { id in
                            if let p = person(id) {
                                PersonBox(person: p, compact: true, width: narrow,
                                          note: isStepchild(id, of: focus.id) ? "Stepchild" : nil) { tapped(id) }
                            }
                        }
                        if app.canEdit {
                            EmptyBox(title: "Add child", detail: group.otherParent.flatMap { person($0)?.givenName }.map { "with \($0)" } ?? "",
                                     compact: true, width: narrow) {
                                var s = slot(.child, of: focus, title: "Add child", detail: "")
                                s = TreeSlot(anchor: s.anchor, relation: .child,
                                             options: { var o = s.options; o.otherParentID = group.otherParent; return o }(),
                                             title: s.title, detail: s.detail)
                                onAdd(s)
                            }
                        }
                    }
                    .padding(.horizontal, 2)
                }
            }
        }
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

    private func tapped(_ id: UUID) { withAnimation { focusID = id } }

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
            o.side = p.side; o.isPrivate = p.isPrivate
        }
        let detail: String
        if o.isPrivate { detail = "Only you see them" }
        else {
            switch o.side {
            case .sideA: detail = app.settingsData.sideAName
            case .sideB: detail = app.settingsData.sideBName
            case .core: detail = ""
            }
        }
        return TreeSlot(anchor: child, relation: .parent, options: o, title: "Add parent", detail: detail)
    }
}

// MARK: Pieces

private struct RowLabel: View {
    let text: String
    var body: some View {
        Text(text).font(.caption.weight(.semibold)).foregroundStyle(Palette.muted)
            .frame(maxWidth: .infinity).padding(.top, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct Connector: View {
    var body: some View {
        Rectangle().fill(Palette.divider).frame(width: 2, height: 14).accessibilityHidden(true)
    }
}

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
    var action: (() -> Void)?

    var body: some View {
        if let action {
            Button(action: action) { card }
                .buttonStyle(.plain)
                .accessibilityLabel(accessibilityText)
                .accessibilityHint("Shows the tree around them")
        } else {
            card
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilityText)
        }
    }

    private var card: some View {
        VStack(spacing: 4) {
            InitialBadge(person: person, size: compact ? 32 : 40)
            Text(label ?? person.givenName)
                .font(Typeface.serif(compact ? 15 : 17, relativeTo: .headline)).foregroundStyle(Palette.ink)
                .lineLimit(2).multilineTextAlignment(.center)
            if !person.familyName.isEmpty && label == nil {
                Text(person.familyName).font(.caption2).foregroundStyle(Palette.muted).lineLimit(1)
            }
            if let years = years { Text(years).font(.caption2).foregroundStyle(Palette.muted) }
            if let note { Tag(text: note, kind: .plum) }
        }
        .frame(width: width)
        .frame(minHeight: min(width, 120))
        .padding(6)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(isFocus ? Palette.antiqueGold : Palette.divider, lineWidth: isFocus ? 2.5 : 1))
        .contentShape(Rectangle())
    }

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
        [label == nil ? nil : "You,", person.givenName, person.familyName, years, note.map { ", \($0)" }].compactMap { $0 }.joined(separator: " ")
    }
}

/// An empty dashed box that adds a relative in that spot.
struct EmptyBox: View {
    let title: String
    let detail: String
    var compact = false
    var width: CGFloat = 108
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: "plus.circle.fill").font(.title3).foregroundStyle(Palette.mulberry).accessibilityHidden(true)
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(Palette.mulberry)
                    .multilineTextAlignment(.center).lineLimit(3)
                if !detail.isEmpty { Text(detail).font(.caption2).foregroundStyle(Palette.muted).multilineTextAlignment(.center) }
            }
            .frame(width: width)
            .frame(minHeight: min(width, 120))
            .padding(6)
            .background(Palette.plumTint.opacity(0.5), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Palette.mulberry, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(detail.isEmpty ? title : "\(title), \(detail)")
    }
}
