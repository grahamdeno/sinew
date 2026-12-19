import SwiftData
import SwiftUI

/// Screen 7: family health. Patterns need at least two blood relatives; wording never diagnoses.
struct HealthView: View {
    @EnvironmentObject private var app: AppState
    @Query(sort: \Person.givenName) private var people: [Person]
    @Query private var relationships: [Relationship]
    @Query private var conditions: [Condition]
    @State private var rootID: UUID?
    @State private var adding = false
    @State private var confirmShare = false
    @State private var shareURL: URL?

    private var graph: FamilyGraph { FamilyGraph(people: people.map(\.data), relationships: relationships.map(\.data)) }
    private var root: UUID? { rootID ?? app.keeperPersonID ?? people.first?.id }
    private var patterns: [HealthPattern] {
        guard let root else { return [] }
        return HealthPatterns.find(for: root, graph: graph, conditions: conditions.map(\.data))
    }
    private var coreAndChildren: [Person] { people.filter { $0.side == .core } }
    private var rootName: String {
        guard let root else { return "" }
        return root == app.keeperPersonID ? "You" : (people.first { $0.id == root }?.fullName ?? "")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ScreenTitle(text: "Family health")
                if coreAndChildren.count > 1 {
                    // One control that always shows whose patterns these are, however big the family.
                    Menu {
                        Picker("Patterns for", selection: Binding(get: { root }, set: { rootID = $0 })) {
                            ForEach(coreAndChildren) { p in
                                Text(p.id == app.keeperPersonID ? "You" : p.fullName).tag(UUID?.some(p.id))
                            }
                        }
                    } label: {
                        HStack(spacing: Space.s) {
                            Text("Patterns for:").foregroundStyle(Palette.muted)
                            Text(rootName).fontWeight(.semibold).foregroundStyle(Palette.ink)
                            Spacer()
                            Image(systemName: "chevron.up.chevron.down").font(.footnote).foregroundStyle(Palette.mulberryInk)
                        }
                        .padding(.horizontal, Space.l)
                        .frame(maxWidth: .infinity, minHeight: ButtonMetrics.height)
                        .background(Palette.card, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).stroke(Palette.divider))
                    }
                    .accessibilityLabel("Patterns for \(rootName)")
                    .accessibilityHint("Choose whose patterns to show")
                } else {
                    Text("What runs in the family").font(.subheadline).foregroundStyle(Palette.muted)
                }
                if patterns.isEmpty {
                    EmptyStateView(symbol: "heart.text.square", title: "No patterns yet",
                                   message: "When two or more blood relatives share a kind of condition, it shows here.",
                                   actionTitle: conditions.isEmpty && app.canEdit && !people.isEmpty ? "Add the first health entry" : nil,
                                   actionSymbol: "plus") { adding = true }
                } else {
                    Text("\(patterns.count) pattern\(patterns.count == 1 ? "" : "s") across \(Set(patterns.flatMap(\.relativeIDs)).count) relatives' records")
                        .font(Typeface.serif(20, relativeTo: .title3)).foregroundStyle(Palette.plumNoir)
                    ForEach(patterns) { p in PatternCard(pattern: p, people: people) }
                }
                SectionLabel(text: "Everything recorded")
                ForEach(people.filter { person in conditions.contains { $0.personID == person.id } }) { person in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack { Text(person.fullName).font(.headline).foregroundStyle(Palette.ink); SideTag(side: person.side) }
                        ForEach(conditions.filter { $0.personID == person.id }) { ConditionRow(condition: $0) }
                    }
                }
                Text("Sinew keeps what your family reports. It isn't medical advice and doesn't diagnose anything. Talk to your doctor about what your family history means for you.")
                    .font(.caption).foregroundStyle(Palette.muted)
                Button("Share summary with my doctor") { confirmShare = true }
                    .font(.subheadline).foregroundStyle(Palette.mulberryInk)
                    .frame(minHeight: 44)
                    .disabled(conditions.isEmpty)
            }
            .padding(20)
        }
        .screenBackground()
        .navigationTitle("Health")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if app.canEdit {
                ToolbarItem(placement: .primaryAction) {
                    Button { adding = true } label: { Label("Add health entry", systemImage: "plus") }.disabled(people.isEmpty)
                }
            }
        }
        .sheet(isPresented: $adding) { NavigationStack { ConditionEditor(original: nil, personID: root ?? people.first?.id ?? UUID()) } }
        .alert("Share outside Sinew?", isPresented: $confirmShare) {
            Button("Create PDF") { makePDF() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This summary is a normal file once you send it. Anyone you share it with can read it and pass it on.")
        }
        .sheet(item: Binding(get: { shareURL.map(ShareBox.init) }, set: { if $0 == nil { cleanUp() } })) { box in
            ShareSheet(items: [box.url])
        }
    }

    private func makePDF() {
        guard let root else { return }
        let store = app.store
        let rows = DoctorSummary.rows(store: store, root: root)
        let sentences = patterns.map { HealthPatterns.sentence($0, settings: app.settingsData) }
        let name = people.first { $0.id == root }?.fullName ?? "Family"
        let data = DoctorSummary.pdf(title: "Family health history for \(name)", rows: rows, patterns: sentences)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Family health history.pdf")
        try? data.write(to: url, options: [.atomic, .completeFileProtection])
        shareURL = url
    }

    private func cleanUp() {
        if let shareURL { try? FileManager.default.removeItem(at: shareURL) }
        shareURL = nil
    }
}

struct ShareBox: Identifiable {
    let url: URL
    var id: String { url.path }
}

struct PatternCard: View {
    @EnvironmentObject private var app: AppState
    let pattern: HealthPattern
    let people: [Person]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(pattern.category.label).font(Typeface.serif(20, relativeTo: .title3)).foregroundStyle(Palette.ink)
                Spacer()
                if pattern.firstDegreeCount > 0 { Tag(text: "Close family", kind: .gold) }
            }
            Text(HealthPatterns.sentence(pattern, settings: app.settingsData)).font(.subheadline).foregroundStyle(Palette.ink)
            HStack {
                ForEach(pattern.relativeIDs, id: \.self) { id in
                    if let p = people.first(where: { $0.id == id }) {
                        VStack(spacing: 2) {
                            InitialBadge(person: p.data, size: 32)
                            Text(p.givenName).font(.caption2).foregroundStyle(Palette.muted).lineLimit(2)
                        }
                    }
                }
            }
            HStack {
                ForEach(Array(pattern.sides).sorted { $0.rawValue < $1.rawValue }, id: \.self) { SideTag(side: $0) }
            }
        }
        .cardStyle()
        .accessibilityElement(children: .combine)
    }
}

struct ConditionRow: View {
    @EnvironmentObject private var app: AppState
    let condition: Condition
    @State private var editing = false

    var body: some View {
        Button { if app.canEdit { editing = true } } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(condition.name).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink)
                    Text([condition.category.label, condition.ageAtOnset.map { "age \($0)" }, condition.confidence.label]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(Palette.muted)
                }
                Spacer()
                if app.isKeeper, app.store.policy.scope(for: .condition(condition.data)) == .private { Tag(text: "Only you") }
            }
            .cardStyle(padding: 12)
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $editing) { NavigationStack { ConditionEditor(original: condition.data, personID: condition.personID) } }
    }
}

struct ConditionEditor: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Person.givenName) private var people: [Person]
    let original: ConditionData?
    @State private var draft: ConditionData
    @State private var onset = ""
    @State private var note = ""
    @State private var confirmDelete = false

    init(original: ConditionData?, personID: UUID) {
        self.original = original
        _draft = State(initialValue: original ?? ConditionData(personID: personID))
        _onset = State(initialValue: original?.ageAtOnset.map(String.init) ?? "")
    }

    private var person: Person? { people.first { $0.id == draft.personID } }

    /// A new entry about a living relative other than the keeper needs their agreement first.
    private var needsConsent: Bool { original == nil && person?.isLiving == true && draft.personID != app.keeperPersonID }

    var body: some View {
        Form {
            Section("Who") {
                Picker("Person", selection: $draft.personID) { ForEach(people) { Text($0.fullName).tag($0.id) } }
            }
            Section("Condition") {
                TextField("For example heart attack, type 2 diabetes", text: $draft.name)
                    .font(.headline)
                DisclosureGroup("More details") {
                    Picker("Kind", selection: $draft.category) { ForEach(ConditionCategory.allCases) { Text($0.label).tag($0) } }
                    TextField("Age when it started", text: $onset).keyboardType(.numberPad)
                    TextField("Outcome or treatment", text: $draft.outcome)
                    if original?.isCauseOfDeath == true || person?.isLiving != true { Toggle("Cause of death", isOn: $draft.isCauseOfDeath) }
                    Picker("How sure", selection: $draft.confidence) {
                        ForEach(Confidence.allCases) { Text($0.question).tag($0) }
                    }
                    TextField("Source, for example Mom", text: $draft.source)
                    if app.isKeeper {
                        Picker("Who can see", selection: $draft.sharing) { ForEach(HealthSharing.allCases) { Text($0.label).tag($0) } }
                        Text(draft.sharing.detail).font(.caption).foregroundStyle(Palette.muted)
                    }
                    // Who will actually see this entry, in words (restored after PR 8, Fable S2).
                    AudienceLabel(scope: app.store.policy.scope(for: .condition(draft)))
                }
            }
            if needsConsent {
                // Asked here, before the one Save, rather than in a pop-up after it (protocol 1.1, item 11).
                Section {
                    Label("\(person?.givenName ?? "This relative") is living. Health details are personal, so ask them before you save this.",
                          systemImage: "person.fill.questionmark")
                        .font(.subheadline).foregroundStyle(Palette.ink)
                }
            }
            if app.role == .contributor {
                Section { TextField("Note for \(app.approverPhrase) (optional)", text: $note) } footer: {
                    Text("This waits until \(app.approverPhrase) approves it.")
                }
            }
            if original != nil && app.canEdit { Section { Button("Delete entry", role: .destructive) { confirmDelete = true } } }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle(original == nil ? "Health entry" : "Edit entry")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        }
        .bottomAction(needsConsent ? (app.role == .contributor ? "They agreed, suggest" : "They agreed, save")
                                   : (app.role == .contributor ? "Suggest" : "Save"),
                      disabled: draft.name.trimmingCharacters(in: .whitespaces).isEmpty) { Task { await save() } }
        .sensoryFeedback(.warning, trigger: confirmDelete) { _, shown in shown }
        .confirmationDialog("Delete this entry?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                Task { if await app.commit(.deletion(type: .condition, recordID: draft.id.uuidString), note: note) { dismiss() } }
            }
        }
    }

    private func save() async {
        draft.ageAtOnset = Int(onset)
        if original == nil, person?.isLiving == true { draft.isCauseOfDeath = false }
        if await app.commit(.condition(draft), note: note) { dismiss() }
    }
}
