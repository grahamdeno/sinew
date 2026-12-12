import SwiftData
import SwiftUI

/// Screen 2: the family tree, one row per generation from the keeper, filterable by side.
struct TreeView: View {
    @EnvironmentObject private var app: AppState
    @Query private var people: [Person]
    @Query private var relationships: [Relationship]
    @Query private var stories: [Story]
    @Query private var photos: [PhotoItem]
    @State private var filter: Filter = .everyone
    @State private var search = ""
    @State private var adding = false
    @State private var quickAdd: QuickAddTarget?
    @State private var focusID: UUID?
    @State private var openID: UUID?
    @State private var showEveryone = false
    @State private var naming: PersonData?
    @State private var inviting = false

    struct QuickAddTarget: Identifiable {
        let id = UUID(); let anchor: PersonData; let relation: AddRelation; var options: AddOptions? = nil
    }

    enum Filter: String, CaseIterable, Identifiable { case everyone, sideA, sideB; var id: String { rawValue } }

    private var graph: FamilyGraph { FamilyGraph(people: people.map(\.data), relationships: relationships.map(\.data)) }

    private var rootID: UUID? { app.keeperPersonID ?? people.first(where: { $0.side == .core })?.id ?? people.first?.id }

    private var visible: [Person] {
        people.filter { p in
            let sideOK: Bool
            switch filter {
            case .everyone: sideOK = true
            case .sideA: sideOK = p.side != .sideB
            case .sideB: sideOK = p.side != .sideA
            }
            return sideOK && (search.isEmpty || p.fullName.localizedCaseInsensitiveContains(search))
        }
    }

    struct Row: Identifiable { let id: Int; let members: [Person] }

    private var rows: [Row] {
        guard let rootID else { return [Row(id: 0, members: visible)] }
        let gens = graph.generations(from: rootID)
        let grouped = Dictionary(grouping: visible) { gens[$0.id] ?? 99 }
        return grouped.keys.sorted().map { g in
            Row(id: g, members: grouped[g]!.sorted { ($0.side.rawValue, $0.birthYear ?? 9999, $0.givenName) < ($1.side.rawValue, $1.birthYear ?? 9999, $1.givenName) })
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(app.settingsData.familyName).font(Typeface.serif(32, relativeTo: .largeTitle)).foregroundStyle(Palette.plumNoir)
                        Spacer()
                        Tag(text: "Encrypted", kind: .plum)
                    }
                    Text("\(people.count) people · \(stories.count) stories · \(photos.count) photos")
                        .font(.subheadline).foregroundStyle(Palette.muted)
                }
                if let rootID {
                    if app.canEdit {
                        Text("Tap a dashed box to add someone. Tap a person to see and add their family.")
                            .font(.subheadline).foregroundStyle(Palette.ink)
                    }
                    FamilyCanvas(people: people.map(\.data), graph: graph, rootID: rootID,
                                 focusID: Binding(get: { focusID ?? rootID }, set: { focusID = $0 }),
                                 onAdd: { slot in quickAdd = QuickAddTarget(anchor: slot.anchor, relation: slot.relation, options: slot.options) },
                                 onOpen: { openID = $0 },
                                 onName: { naming = $0 })
                        .cardStyle(padding: 12)
                } else if people.isEmpty {
                    EmptyStateView(symbol: "tree", title: "Your tree starts here", message: "Add yourself, then parents and grandparents.")
                }

                if app.isKeeper {
                    Button { app.showInterview = true } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "questionmark.bubble.fill").font(.title2).foregroundStyle(Palette.antiqueGold)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading) {
                                Text("Or answer a few questions").font(.headline).foregroundStyle(Palette.ink)
                                Text("Parents, brothers and sisters, children, grandparents.")
                                    .font(.caption).foregroundStyle(Palette.muted)
                            }
                            Spacer()
                        }
                        .cardStyle()
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                DisclosureGroup(isExpanded: $showEveryone) {
                    VStack(alignment: .leading, spacing: 14) {
                        Picker("Show", selection: $filter) {
                            Text("Everyone").tag(Filter.everyone)
                            Text(short(app.settingsData.sideAName)).tag(Filter.sideA)
                            Text(short(app.settingsData.sideBName)).tag(Filter.sideB)
                        }
                        .pickerStyle(.segmented)
                        .controlSize(.large)
                        ForEach(rows) { row in
                            let gen = row.id, members = row.members
                            VStack(alignment: .leading, spacing: 8) {
                                SectionLabel(text: label(gen))
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 10) {
                                        ForEach(members) { p in
                                            Button { openID = p.id } label: { PersonCard(person: p, isRoot: p.id == rootID) }
                                                .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                        }
                        if app.canEdit {
                            Button { adding = true } label: {
                                Text("Add someone not connected yet").font(.subheadline).foregroundStyle(Palette.mulberry)
                                    .frame(minHeight: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 10)
                } label: {
                    Text("Everyone in the tree (\(people.count))").font(.headline).foregroundStyle(Palette.ink)
                        .frame(minHeight: 44)
                }
                .tint(Palette.mulberry)
            }
            .padding(20)
        }
        .screenBackground()
        .searchable(text: $search, prompt: "Search the family")
        .navigationTitle("Family")
        .toolbar {
            if app.isKeeper {
                ToolbarItem(placement: .primaryAction) {
                    Button { inviting = true } label: { Label("Invite family", systemImage: "person.badge.plus") }
                        .labelStyle(.titleAndIcon)
                }
            }
        }
        .sheet(isPresented: $inviting) {
            NavigationStack {
                MembersView()
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { inviting = false } } }
            }
        }
        .navigationDestination(for: UUID.self) { PersonView(personID: $0) }
        .navigationDestination(item: $openID) { PersonView(personID: $0) }
        .sheet(item: Binding(get: { naming.map(NamingBox.init) }, set: { if $0 == nil { naming = nil } })) { box in
            NavigationStack { PersonEditor(original: box.person) }
        }
        .onChange(of: search) { _, text in if !text.isEmpty { showEveryone = true } }
        .sheet(isPresented: $adding) { NavigationStack { PersonEditor(original: nil) } }
        .sheet(item: $quickAdd) { t in
            NavigationStack { QuickAddSheet(anchor: t.anchor, relation: t.relation, preset: t.options) }
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $app.showInterview, onDismiss: {
            // After the first relatives are in, ask for the recovery code once.
            if app.isKeeper && !app.recoveryCodeSaved { app.showRecoveryCode = true }
        }) { NavigationStack { FamilyInterviewView() } }
        .refreshable { await app.refreshSharing() }
    }

    private func short(_ s: String) -> String { s.replacingOccurrences(of: " side", with: "") }

    private var missingHint: String {
        guard let rootID else { return "Start with yourself" }
        if graph.parents(of: rootID).count < 2 { return "Your parents aren't all recorded yet" }
        for p in graph.parents(of: rootID) where graph.parents(of: p).isEmpty {
            if let name = people.first(where: { $0.id == p })?.givenName { return "\(name)'s parents aren't recorded yet" }
        }
        return "Grandparents, aunts, uncles, cousins"
    }

    private func label(_ gen: Int) -> String {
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
    var isRoot = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                InitialBadge(person: person.data, size: 36)
                Spacer()
                SideTag(side: person.side, settings: app.settingsData)
            }
            Text(person.givenName + (isRoot ? " (you)" : "")).font(Typeface.serif(17, relativeTo: .headline))
                .foregroundStyle(Palette.ink).lineLimit(2)
            if !person.familyName.isEmpty { Text(person.familyName).font(.caption).foregroundStyle(Palette.muted).lineLimit(1) }
            Text(person.lifespan.isEmpty ? " " : person.lifespan).font(.caption).foregroundStyle(Palette.muted)
        }
        .frame(width: 132, alignment: .leading)
        .padding(12)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(isRoot ? Palette.antiqueGold : .clear, lineWidth: 2))
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens profile")
    }
}

private struct NamingBox: Identifiable {
    let person: PersonData
    var id: UUID { person.id }
}
