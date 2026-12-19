import SwiftData
import SwiftUI

/// Screen 2: the family tree, drawn full screen and centered on the keeper. The whole family is also in a
/// searchable list ("Everyone"), filterable by family line.
struct TreeView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var sync: SyncEngine
    @Query private var people: [Person]
    @Query private var relationships: [Relationship]
    @Query(sort: \PhotoItem.createdAt) private var photos: [PhotoItem]
    @Query(sort: \SuggestionItem.createdAt, order: .reverse) private var suggestions: [SuggestionItem]
    @State private var adding = false
    @State private var quickAdd: QuickAddTarget?
    @State private var focusID: UUID?
    @State private var openID: UUID?
    @State private var showEveryone = false
    @State private var searchFirst = false
    @Namespace private var zoom
    @Environment(\.dynamicTypeSize) private var typeSize
    /// At accessibility text sizes the Family tab is a list of generations; the drawn tree is one tap away.
    @State private var drawnAnyway = false
    private var showList: Bool { typeSize.isAccessibilitySize && !drawnAnyway }
    @State private var naming: PersonData?
    @State private var inviting = false
    @State private var showQuestions = false
    @State private var confirmingInvite: String?
    @State private var inviteTick = 0

    struct QuickAddTarget: Identifiable {
        let id = UUID(); let anchor: PersonData; let relation: AddRelation; var options: AddOptions? = nil
    }

    private var graph: FamilyGraph { FamilyGraph(people: people.map(\.data), relationships: relationships.map(\.data)) }

    private var rootID: UUID? { app.keeperPersonID ?? people.first(where: { $0.side == .core })?.id ?? people.first?.id }

    /// Each person's first photo, as their portrait.
    private var sentWaiting: Int {
        suggestions.filter { !$0.isIncoming && $0.status != .approved && $0.status != .declined }.count
    }

    private var portraits: [UUID: UUID] {
        var out: [UUID: UUID] = [:]
        for ph in photos { for id in ph.personIDs where out[id] == nil { out[id] = ph.attachmentID } }
        return out
    }

    var body: some View {
        Group {
            if let rootID, showList {
                EveryoneList(rootID: rootID, embedded: true) { id in
                    focusID = id
                    drawnAnyway = true
                } onOpen: { id in openID = id }
            } else if let rootID {
                FamilyCanvas(people: people.map(\.data), graph: graph, rootID: rootID, portraits: portraits,
                             focusID: Binding(get: { focusID ?? rootID }, set: { focusID = $0 }),
                             onAdd: { slot in quickAdd = QuickAddTarget(anchor: slot.anchor, relation: slot.relation, options: slot.options) },
                             onOpen: { openID = $0 },
                             onName: { naming = $0 },
                             zoomNamespace: zoom)
            } else {
                ScrollView {
                    EmptyStateView(symbol: "tree", title: "Your tree starts here", message: "Add yourself, then parents and grandparents.",
                                   actionTitle: app.canEdit ? "Add yourself" : nil, actionSymbol: "person.badge.plus") { adding = true }
                        .padding(Space.l)
                }
            }
        }
        .screenBackground()
        .safeAreaInset(edge: .top, spacing: 0) {
            if app.isKeeper && people.count < 4 {
                Button("Answer a few questions") { showQuestions = true }
                    .font(.subheadline).foregroundStyle(Palette.mulberryInk)
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            ForEach(waitingForCode, id: \.id) { item in
                Button {
                    confirmingInvite = item.id
                } label: {
                    Text(codeBanner(item.record))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Palette.ink)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(.bar)
                }
                .buttonStyle(.plain)
            }
            let pending = PendingPeople.waiting(suggestions) { app.store.person($0) != nil }
            if !showList, app.role == .contributor, !pending.isEmpty {
                PendingPeopleBanner(items: pending, phrase: app.approverPhrase)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.bar)
            }
        }
        .navigationTitle(app.settingsData.familyName)
        .navigationBarTitleDisplayMode(.inline)
        // Find anyone from the bottom, where the thumb is. The list also holds "Add someone on their own".
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if rootID != nil {
                Button { searchFirst = true; showEveryone = true } label: {
                    HStack(spacing: Space.s) {
                        Image(systemName: "magnifyingglass").accessibilityHidden(true)
                        Text("Search \(people.count) \(people.count == 1 ? "person" : "people")")
                        Spacer()
                        Image(systemName: "list.bullet").accessibilityHidden(true)
                    }
                    .font(.body)
                    .foregroundStyle(Palette.muted)
                    .padding(.horizontal, Space.l)
                    .frame(minHeight: 48)
                    .background(Palette.card, in: Capsule())
                    .overlay(Capsule().stroke(Palette.divider))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Search \(people.count) \(people.count == 1 ? "person" : "people")")
                .accessibilityInputLabels(["Search", "Search the family", "Search \(people.count) people"])
                .accessibilityHint("Shows everyone as a list")
                .padding(.horizontal, Space.l)
                .padding(.vertical, Space.s)
            }
        }
        .toolbar {
            if typeSize.isAccessibilitySize && rootID != nil {
                ToolbarItem(placement: .topBarLeading) {
                    Button(drawnAnyway ? "List" : "Tree") { drawnAnyway.toggle() }
                        .accessibilityLabel(drawnAnyway ? "Show as a list" : "Show the drawn tree")
                }
                if showList && app.canEdit {
                    // The list has no dashed boxes, so adding is a button here.
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { adding = true } label: { Label("Add someone", systemImage: "person.badge.plus") }
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if app.isKeeper {
                    Button { inviting = true } label: { Text("Invite").fontWeight(.semibold) }
                        .accessibilityLabel("Invite family")
                }
            }
            if app.role == .contributor, sentWaiting > 0 {
                ToolbarItem(placement: .bottomBar) {
                    NavigationLink("Waiting (\(sentWaiting))") { InboxView() }
                }
            }
        }
        .navigationDestination(for: UUID.self) { PersonView(personID: $0) }
        .navigationDestination(item: $openID) { id in
            // The page grows out of the tapped box, and shrinks back into it on Back.
            PersonView(personID: id).navigationTransition(.zoom(sourceID: id, in: zoom))
        }
        .sheet(isPresented: $inviting) {
            NavigationStack { InviteSetupView() }
        }
        .sheet(item: Binding(get: { confirmingInvite.map(InviteIDBox.init) }, set: { if $0 == nil { confirmingInvite = nil } })) { box in
            NavigationStack {
                RemoteInviteView(id: box.id)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { confirmingInvite = nil } } }
            }
        }
        .task {
            while !Task.isCancelled {
                if app.isKeeper {
                    for item in sync.remoteInvites where !item.record.dead && !item.record.added {
                        await sync.pollRemoteInvite(item.id)
                    }
                    inviteTick += 1
                }
                try? await Task.sleep(for: .seconds(4))
            }
        }
        .sheet(isPresented: $showQuestions) {
            NavigationStack { FamilyInterviewView() }
        }
        .sheet(isPresented: $showEveryone, onDismiss: { searchFirst = false }) {
            NavigationStack {
                EveryoneList(rootID: rootID, startSearching: searchFirst) { id in
                    showEveryone = false
                    focusID = id
                } onOpen: { id in
                    showEveryone = false
                    openID = id
                }
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showEveryone = false } } }
            }
        }
        .sheet(item: Binding(get: { naming.map(NamingBox.init) }, set: { if $0 == nil { naming = nil } })) { box in
            NavigationStack { PersonEditor(original: box.person) }
        }
        .sheet(isPresented: $adding) { NavigationStack { PersonEditor(original: nil) } }
        .sheet(item: $quickAdd) { t in
            NavigationStack { QuickAddSheet(anchor: t.anchor, relation: t.relation, preset: t.options) }
                .presentationDetents([.medium, .large])
        }
        // Setup ends on the tree. The recovery code is asked for later, only before inviting or backing up.
        .sheet(isPresented: $app.showInterview) { NavigationStack { FamilyInterviewView() } }
    }

    /// Invitations whose relative has asked to join and is waiting for the 6 numbers.
    private var waitingForCode: [(id: String, record: RemoteInviteRecord)] {
        _ = inviteTick
        return sync.remoteInvites.filter { !$0.record.dead && !$0.record.added && !$0.record.ready.isEmpty }
    }

    private func codeBanner(_ rec: RemoteInviteRecord) -> String {
        let name = rec.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "A relative asked to join. Enter the 6 numbers."
                            : "\(name) asked to join. Enter the 6 numbers."
    }
}

private struct InviteIDBox: Identifiable {
    let id: String
}

/// Everyone in the tree, one row per generation, searchable and filterable by family line.
struct EveryoneList: View {
    @EnvironmentObject private var app: AppState
    @Query private var people: [Person]
    @Query private var relationships: [Relationship]
    @Query private var stories: [Story]
    @Query private var photos: [PhotoItem]
    @Query(sort: \SuggestionItem.createdAt, order: .reverse) private var suggestions: [SuggestionItem]
    let rootID: UUID?
    var startSearching = false
    /// Shown in place of the drawn tree (large text): no title, search or toolbar of its own.
    var embedded = false
    @Environment(\.dynamicTypeSize) private var typeSize
    let onShow: (UUID) -> Void
    let onOpen: (UUID) -> Void
    @State private var search = ""
    @State private var searching = false
    @State private var line: Side?
    @State private var adding = false

    private var graph: FamilyGraph { FamilyGraph(people: people.map(\.data), relationships: relationships.map(\.data)) }

    private var visible: [Person] {
        people.filter { p in
            let lineOK = line.map { p.side == .core || p.side == $0 } ?? true
            // Any last name the person has had counts (change 44).
            return lineOK && PersonNames.matches(p.data, search: search)
        }
    }

    struct Row: Identifiable { let id: Int; let members: [Person] }

    /// Generations are counted from the person holding this phone when we know who they are.
    /// Otherwise they stay counted from the keeper, and the labels use the keeper's name.
    private var labelAnchor: UUID? {
        if app.isKeeper { return rootID }
        return app.viewerPersonID ?? rootID
    }

    private var nameTheKeeper: Bool { !app.isKeeper && app.viewerPersonID == nil }

    private var rows: [Row] {
        guard let labelAnchor else { return [Row(id: 0, members: visible)] }
        let gens = graph.generations(from: labelAnchor)
        let grouped = Dictionary(grouping: visible) { gens[$0.id] ?? 99 }
        return grouped.keys.sorted().map { g in
            Row(id: g, members: grouped[g]!.sorted { ($0.side.rawValue, $0.birthYear ?? 9999, $0.givenName) < ($1.side.rawValue, $1.birthYear ?? 9999, $1.givenName) })
        }
    }

    var body: some View {
        if embedded {
            list
        } else {
            list
                .searchable(text: $search, isPresented: $searching, prompt: "Search the family")
                // Activating search while the sheet is still sliding up is ignored, so wait for it to settle.
                .task {
                    guard startSearching else { return }
                    try? await Task.sleep(for: .milliseconds(400))
                    guard !Task.isCancelled else { return }
                    searching = true
                }
                .navigationTitle("Everyone")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if app.canEdit {
                        ToolbarItem(placement: .topBarLeading) {
                            Button { adding = true } label: { Label("Add someone", systemImage: "person.badge.plus") }
                        }
                    }
                }
                .sheet(isPresented: $adding) { NavigationStack { PersonEditor(original: nil) } }
        }
    }

    @ViewBuilder private func card(_ p: Person, wide: Bool) -> some View {
        Button { onOpen(p.id) } label: { PersonCard(person: p, isYou: p.id == youID, fillsWidth: wide) }
            .buttonStyle(.plain)
            .accessibilityAction(named: "Show in the tree") { onShow(p.id) }
            .contextMenu { Button("Show in the tree", systemImage: "tree") { onShow(p.id) } }
    }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                let pending = PendingPeople.waiting(suggestions) { app.store.person($0) != nil }
                if app.role == .contributor, !pending.isEmpty {
                    PendingPeopleBanner(items: pending, phrase: app.approverPhrase)
                }
                HStack {
                    Text("\(people.count) people · \(stories.count) stories · \(photos.count) photos")
                        .font(.subheadline).foregroundStyle(Palette.muted)
                    Spacer()
                    Tag(text: "Private", kind: .plum)
                }
                Picker("Family line", selection: $line) {
                    Text("Everyone").tag(Side?.none)
                    ForEach(app.lines) { Text($0.name).tag(Side?.some($0.id)) }
                }
                .pickerStyle(.menu)
                .tint(Palette.mulberryInk)
                if let line {
                    Text("Showing \(app.lineName(line)). Choose Everyone above to see the whole family. People on other sides are hidden.")
                        .font(.subheadline).foregroundStyle(Palette.ink)
                }
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 8) {
                        SectionLabel(text: label(row.id))
                        if typeSize.isAccessibilitySize {
                            // Large text: one person per row, full width, nothing cut off.
                            VStack(spacing: 10) { ForEach(row.members) { card($0, wide: true) } }
                        } else {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 10) { ForEach(row.members) { card($0, wide: false) } }
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .screenBackground()
    }

    /// The person holding this phone, when they are in the tree. Never the keeper on a relative's phone.
    private var youID: UUID? { app.isKeeper ? rootID : app.viewerPersonID }

    private func label(_ gen: Int) -> String {
        if nameTheKeeper {
            let name = app.keeperFirstName
            switch gen {
            case ...(-4): return "Earlier than \(name)'s great-grandparents"
            case -3: return "\(name)'s great-grandparents"
            case -2: return "\(name)'s grandparents"
            case -1: return "\(name)'s parents, aunts and uncles"
            case 0: return "\(name)'s generation"
            case 1: return "\(name)'s children"
            case 2: return "\(name)'s grandchildren"
            case 99: return "Not connected yet"
            default: return "Later generations"
            }
        }
        switch gen {
        case ...(-4): return "Earlier generations"
        case -3: return "Great-grandparents"
        case -2: return "Grandparents"
        case -1: return "Parents, aunts and uncles"
        case 0: return "Your generation"
        case 1: return "Children"
        case 2: return "Grandchildren"
        case 99: return "Not connected yet"
        default: return "Later generations"
        }
    }
}

struct PersonCard: View {
    @EnvironmentObject private var app: AppState
    let person: Person
    /// This card is the person holding the phone. Never the keeper on an invited relative's phone.
    var isYou = false
    /// Large text: the card takes the row's full width instead of a fixed 132 points.
    var fillsWidth = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                InitialBadge(person: person.data, size: 36)
                Spacer()
                SideTag(side: person.side)
            }
            Text(person.givenName + (isYou ? " (you)" : "")).font(Typeface.serif(17, relativeTo: .headline))
                .foregroundStyle(Palette.ink).lineLimit(fillsWidth ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
            if !person.familyName.isEmpty {
                Text(person.familyName).font(.caption).foregroundStyle(Palette.muted).lineLimit(fillsWidth ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Only when it differs from the current last name (change 43).
            if let born = PersonNames.bornAs(person.data) {
                Text("born \(born)").font(.caption).foregroundStyle(Palette.muted).lineLimit(fillsWidth ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(person.lifespan.isEmpty ? " " : person.lifespan).font(.caption).foregroundStyle(Palette.muted)
        }
        .frame(width: fillsWidth ? nil : 132, alignment: .leading)
        .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
        .padding(12)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(isYou ? Palette.antiqueGold : .clear, lineWidth: 2))
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens profile")
    }
}

private struct NamingBox: Identifiable {
    let person: PersonData
    var id: UUID { person.id }
}
