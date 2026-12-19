import SwiftData
import SwiftUI

/// Adds one or more relatives of a person in one step. Each new person is linked as they are saved, so there is
/// no separate "connect" step, and their family line is filled in from where they were added.
struct QuickAddSheet: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @Query private var people: [Person]
    @Query private var relationships: [Relationship]
    let anchor: PersonData
    let relation: AddRelation
    /// Placement chosen by where the empty box was in the tree.
    var preset: AddOptions? = nil
    @State private var showOptions = false
    @State private var entries: [QuickEntry] = [QuickEntry()]
    @State private var options: AddOptions?
    /// For two parents added together: where the second one goes.
    @State private var secondParent: AddOptions?
    @State private var note = ""
    @State private var saving = false
    @FocusState private var focused: UUID?
    /// A typed name that matches someone already in the tree: link them instead of adding a second copy.
    @State private var linkingMatch: MatchLink?
    @State private var lastMatch: MatchLink?
    /// Set by the link sheet once the link (or a contributor's suggestion of it) is saved.
    @State private var matchLinked = false

    struct MatchLink: Identifiable { let id = UUID(); let entryID: UUID; let personID: UUID }

    /// People already in the tree whose name starts like the typed one, not already linked to the anchor.
    private func matches(for entry: QuickEntry) -> [Person] {
        let given = entry.givenName.trimmingCharacters(in: .whitespaces)
        guard given.count >= 2 else { return [] }
        let family = entry.familyName.trimmingCharacters(in: .whitespaces)
        let linked = Set(graph.parents(of: anchor.id) + graph.children(of: anchor.id) + graph.partners(of: anchor.id)
                         + graph.siblings(of: anchor.id))
        return people.filter { p in
            p.id != anchor.id && !linked.contains(p.id)
                && p.givenName.range(of: given, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil
                && PersonNames.surnameStarts(p.data, with: family)
        }
        .prefix(3).map { $0 }
    }

    private var builder: FamilyBuilder {
        FamilyBuilder(graph: FamilyGraph(people: people.map(\.data), relationships: relationships.map(\.data)),
                      rootID: app.isKeeper ? app.keeperPersonID : nil, lines: app.lines)
    }
    private var graph: FamilyGraph { builder.graph }
    private var maxEntries: Int {
        switch relation {
        case .parent: return max(0, 2 - graph.familyParents(of: anchor.id).count)
        case .partner: return 1
        case .child, .sibling: return 12
        }
    }
    private var filled: [QuickPerson] { entries.map(\.person).filter { !$0.isEmpty } }

    /// Parents and grandparents are not saved as living until someone answers.
    private var livingReady: Bool {
        relation != .parent || entries.allSatisfy { $0.person.isEmpty || $0.livingAnswered }
    }

    /// After a match was linked, its typed row goes; when nothing typed is left, the sheet closes.
    private func dropLinkedEntries() {
        guard let m = lastMatch else { return }
        lastMatch = nil
        guard matchLinked else { return } // cancelled: keep what they typed
        matchLinked = false
        entries.removeAll { $0.id == m.entryID }
        if entries.isEmpty { entries = [QuickEntry()] }
        if filled.isEmpty { dismiss() }
    }

    var body: some View {
        Form {
            Section {
                ForEach($entries) { $entry in
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("First name", text: $entry.givenName)
                            .font(.headline)
                            .focused($focused, equals: entry.id)
                            .submitLabel(.next)
                            .onSubmit { addRowIfNeeded(after: entry.id) }
                        AdaptiveRow {
                            TextField("Last name", text: $entry.familyName)
                            TextField("Born", text: $entry.birthYear)
                                .keyboardType(.numberPad)
                                .frame(minWidth: 64, maxWidth: 140)
                                .accessibilityLabel("Birth year")
                        }
                        // Asked once, while adding, so a birth surname isn't lost (change 41).
                        if relation == .partner || relation == .parent {
                            TextField("Last name at birth (if different)", text: $entry.birthName)
                        }
                        if relation == .parent {
                            LivingChoice(name: entry.givenName, answered: $entry.livingAnswered, isLiving: $entry.isLiving)
                        } else {
                            Toggle("Still living", isOn: $entry.isLiving).tint(Palette.mulberry)
                        }
                        if !entry.isLiving && (relation != .parent || entry.livingAnswered) {
                            TextField("Year of death (if you know it)", text: $entry.deathYear)
                                .keyboardType(.numberPad)
                                .accessibilityLabel("Year of death")
                        }
                        ForEach(matches(for: entry)) { match in
                            Button {
                                let m = MatchLink(entryID: entry.id, personID: match.id)
                                lastMatch = m
                                linkingMatch = m
                            } label: {
                                Label("Already in the tree? Link \(match.fullName)\(match.lifespan.isEmpty ? "" : " (\(match.lifespan))")",
                                      systemImage: "link")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Palette.mulberryInk)
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .onDelete { idx in if entries.count > 1 { entries.remove(atOffsets: idx) } }
                if entries.count < maxEntries {
                    Button { addRow() } label: { Label("Add another \(relation.label.lowercased())", systemImage: "plus") }
                }
            } header: {
                Text(header)
            } footer: {
                if relation == .parent && maxEntries == 0 {
                    Text("\(anchor.givenName) already has two parents recorded. To add a step-parent, open the parent's profile and add a partner.")
                }
            }

            if relation == .child, let binding = optionsBinding, !graph.partners(of: anchor.id).isEmpty {
                Section {
                    Picker("Other parent", selection: binding.otherParentID) {
                        ForEach(graph.partners(of: anchor.id), id: \.self) { id in
                            Text(partnerLabel(id)).tag(UUID?.some(id))
                        }
                        if let preset = options?.otherParentID, !graph.partners(of: anchor.id).contains(preset) {
                            Text(name(preset) ?? "Other parent").tag(UUID?.some(preset))
                        }
                        Text("Someone else, or not recorded").tag(UUID?.none)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: { Text("Who is the other parent?") }
            }
            if relation == .partner, let binding = optionsBinding {
                Section {
                    Toggle("Former or late partner", isOn: binding.ended).tint(Palette.mulberry)
                } footer: {
                    Text("Divorced, separated or widowed. Children are still linked to both parents.")
                }
            }

            if let binding = optionsBinding {
                Section {
                  DisclosureGroup(isExpanded: $showOptions) {
                    PlacementPicker(title: twoParents ? "First parent's family line" : "Family line", options: binding,
                                    allowPrivate: app.isKeeper, newLineName: "\(anchor.givenName)'s family")
                    if twoParents, let second = secondBinding {
                        PlacementPicker(title: "Second parent's family line", options: second, allowPrivate: app.isKeeper,
                                        newLineName: "\(anchor.givenName)'s family")
                    }
                    linkToggles(binding)
                    if relation != .partner {
                        Picker("How they're related", selection: binding.qualifier) {
                            ForEach(RelationshipQualifier.allCases) { Text($0.label).tag($0) }
                        }
                    }
                  } label: {
                    Text("Family line and how they're related").frame(minHeight: 44)
                  }
                } footer: { Text(sideFooter(binding.wrappedValue)) }
            }

            if app.role == .contributor {
                Section { TextField("Note for \(app.approverPhrase) (optional)", text: $note) } footer: {
                    Text("Your additions wait until \(app.approverPhrase) approves them.")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        }
        .sheet(item: $linkingMatch, onDismiss: dropLinkedEntries) { m in
            NavigationStack { LinkExistingSheet(person: anchor, relation: relation, otherID: m.personID) { matchLinked = true } }
                .presentationDetents([.medium, .large])
        }
        .bottomAction(app.role == .contributor ? "Suggest" : "Save",
                      disabled: filled.isEmpty || saving || maxEntries == 0 || !livingReady) { Task { await save() } }
        .onAppear {
            if options == nil {
                options = preset ?? builder.defaultOptions(for: relation, of: anchor)
                if relation == .parent {
                    // The second parent of the keeper usually belongs on the other side.
                    var o = builder.defaultOptions(for: relation, of: anchor)
                    if graph.parents(of: anchor.id).isEmpty, anchor.id == app.keeperPersonID, app.isKeeper {
                        // The other of the keeper's two parent placements, never the partner's family side.
                        let first = FamilyBuilder.Placement(side: options!.side, isPrivate: options!.isPrivate,
                                                            newLine: options!.newLine)
                        let other = builder.rootParentPlacements().first { $0 != first } ?? first
                        o.side = other.side; o.isPrivate = other.isPrivate; o.newLine = other.newLine
                    } else if let line = options!.newLine, line.id == options!.side, o.newLine != nil {
                        // Both parents of a partner belong on the same new line, not two lines with one name.
                        o.side = line.id; o.newLine = line; o.isPrivate = options!.isPrivate
                    }
                    secondParent = o
                }
            }
            if entries.count == 1, entries[0].givenName.isEmpty, entries[0].familyName.isEmpty {
                entries[0].familyName = suggestedFamilyName
                focused = entries[0].id
            }
        }
    }

    private var twoParents: Bool { relation == .parent && entries.count == 2 }

    private var secondBinding: Binding<AddOptions>? {
        guard secondParent != nil else { return nil }
        return Binding(get: { secondParent! }, set: { secondParent = $0 })
    }

    private var optionsBinding: Binding<AddOptions>? {
        guard options != nil else { return nil }
        return Binding(get: { options! }, set: { options = $0 })
    }

    @ViewBuilder private func linkToggles(_ o: Binding<AddOptions>) -> some View {
        switch relation {
        case .parent:
            let existing = graph.familyParents(of: anchor.id)
            if existing.count == 1, graph.partners(of: existing[0]).isEmpty, let name = name(existing[0]) {
                Toggle("Partner of \(name)", isOn: o.partnerOfOtherParent).tint(Palette.mulberry)
            } else if existing.isEmpty && entries.count == 2 {
                Toggle("They were partners", isOn: o.partnerOfOtherParent).tint(Palette.mulberry)
            }
            let sibs = graph.siblings(of: anchor.id).filter { graph.parents(of: $0).count < 2 }
            if !sibs.isEmpty {
                Toggle("Also parent of \(names(sibs))", isOn: o.parentOfSiblings).tint(Palette.mulberry)
            }
        case .child:
            let steps = graph.currentPartners(of: anchor.id).filter { $0 != o.wrappedValue.otherParentID }
            if !steps.isEmpty {
                Toggle("\(names(steps)) is their step-parent", isOn: o.stepParentsFromPartners).tint(Palette.mulberry)
            }
        case .partner:
            let single = graph.children(of: anchor.id).filter { graph.familyParents(of: $0).count < 2 }
            let paired = graph.children(of: anchor.id).filter { graph.familyParents(of: $0).count >= 2 }
            if !single.isEmpty {
                Toggle("Also parent of \(names(single))", isOn: o.parentOfChildren).tint(Palette.mulberry)
            }
            if !paired.isEmpty && !o.wrappedValue.ended {
                Toggle("Step-parent of \(names(paired))", isOn: o.stepParentOfChildren).tint(Palette.mulberry)
            }
        case .sibling:
            if graph.parents(of: anchor.id).isEmpty {
                Text("\(anchor.givenName)'s parents aren't recorded yet, so an \"Unknown parent\" links them. Rename it when you know.")
                    .font(.footnote).foregroundStyle(Palette.muted)
            }
        }
    }

    private var title: String { "Add \(relation.label.lowercased())" }

    private var header: String {
        let who = anchor.id == app.keeperPersonID ? "your" : "\(anchor.givenName)'s"
        switch relation {
        case .parent: return "\(who.capitalizedFirst) parents"
        case .partner: return "\(who.capitalizedFirst) partner"
        case .child: return "\(who.capitalizedFirst) children"
        case .sibling: return "\(who.capitalizedFirst) brothers and sisters"
        }
    }

    private func sideFooter(_ o: AddOptions) -> String {
        let who = anchor.isPrivate || o.isPrivate ? (app.isKeeper ? "Only you" : "Only the keeper")
            : (o.newLine?.id == o.side ? "Family on \(o.newLine!.name)"
                                       : ScopePolicy.audience(Scope(side: o.side), lines: app.lines))
        return "Linked to \(anchor.givenName) when you save. \(who) can see them."
    }

    /// Parents and brothers or sisters get the anchor's last name at birth, when known (change 42).
    private var suggestedFamilyName: String {
        switch relation {
        case .parent: return graph.parents(of: anchor.id).isEmpty ? PersonNames.suggestedSurname(for: .parent, anchor: anchor) : ""
        default: return PersonNames.suggestedSurname(for: relation, anchor: anchor)
        }
    }

    private func name(_ id: UUID) -> String? { people.first { $0.id == id }?.givenName }

    private func partnerLabel(_ id: UUID) -> String {
        let n = name(id) ?? "Partner"
        return graph.partnershipEnded(anchor.id, id) ? "\(n) (former partner)" : n
    }
    private func names(_ ids: [UUID]) -> String {
        let list = ids.compactMap(name)
        return list.count <= 2 ? list.joined(separator: " and ") : "\(list[0]), \(list[1]) and \(list.count - 2) more"
    }

    private func addRow() {
        var e = QuickEntry()
        e.familyName = relation == .parent ? "" : suggestedFamilyName
        entries.append(e)
        focused = e.id
    }

    private func addRowIfNeeded(after id: UUID) {
        if entries.last?.id == id, entries.count < maxEntries, relation == .child || relation == .sibling { addRow() }
    }

    private func save() async {
        guard let options else { return }
        saving = true
        defer { saving = false }
        let payloads: [RecordPayload]
        if twoParents, let second = secondParent {
            var first = options
            first.partnerOfOtherParent = options.partnerOfOtherParent
            var secondOptions = second
            secondOptions.qualifier = options.qualifier
            payloads = builder.planParents([(entries[0].person, first), (entries[1].person, secondOptions)], of: anchor)
        } else {
            payloads = builder.plan(adding: filled, as: relation, of: anchor, options: options)
        }
        if await app.commitAll(payloads, note: note) {
            if app.isKeeper {
                let names = filled.map(\.givenName).map { $0.trimmingCharacters(in: .whitespaces) }
                app.banner = "\(ListFormatter.localizedString(byJoining: names)) added and linked to \(anchor.givenName)."
            }
            dismiss()
        }
    }
}

/// One row of the quick-add form.
struct QuickEntry: Identifiable, Equatable {
    let id = UUID()
    var givenName = ""
    var familyName = ""
    var birthName = ""
    var birthYear = ""
    var deathYear = ""
    var isLiving = true
    /// False until they tap Yes or No. Parents and grandparents require an answer.
    var livingAnswered = false

    var person: QuickPerson {
        QuickPerson(givenName: givenName, familyName: familyName, birthName: birthName,
                    birthYear: Int(birthYear.trimmingCharacters(in: .whitespaces)),
                    deathYear: Int(deathYear.trimmingCharacters(in: .whitespaces)), isLiving: isLiving)
    }
}

/// The four "add" buttons shown on a person's profile and in the tree. Two rows at large text sizes.
struct AddRelativesBar: View {
    let onAdd: (AddRelation) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { buttons }
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow { button(.parent); button(.partner) }
                GridRow { button(.child); button(.sibling) }
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        ForEach(AddRelation.allCases) { button($0) }
    }

    private func button(_ r: AddRelation) -> some View {
        Button { onAdd(r) } label: {
            VStack(spacing: 4) {
                Image(systemName: "plus").font(.subheadline.weight(.semibold)).accessibilityHidden(true)
                Text(r.label).font(.caption.weight(.semibold)).fixedSize()
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .padding(.horizontal, 6)
            .foregroundStyle(Palette.mulberryInk)
            .background(Palette.plumTint, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Add \(r.label.lowercased())")
    }
}

/// Chooses a family line, a new line, or "Only me" for the keeper.
struct PlacementPicker: View {
    @EnvironmentObject private var app: AppState
    let title: String
    @Binding var options: AddOptions
    var allowPrivate = true
    /// The name a new line gets if chosen here, such as "Claire's family". Renamed any time in Settings.
    var newLineName: String = "New family line"

    enum Choice: Hashable { case core, line(Side), newLine, onlyMe }

    var body: some View {
        Picker(title, selection: Binding<Choice>(get: {
            if options.isPrivate { return Choice.onlyMe }
            if options.side == .core { return .core }
            if let n = options.newLine, n.id == options.side { return .newLine }
            return .line(options.side)
        }, set: { c in
            switch c {
            case .onlyMe: options.isPrivate = true
            case .core: options.isPrivate = false; options.side = .core
            case .line(let side): options.isPrivate = false; options.side = side
            case .newLine:
                if options.newLine == nil { options.newLine = app.newLine(named: newLineName) }
                options.isPrivate = false; options.side = options.newLine!.id
            }
        })) {
            Text("Immediate family").tag(Choice.core)
            ForEach(app.lines) { Text($0.name).tag(Choice.line($0.id)) }
            if app.isKeeper && (app.canAddLine || options.newLine != nil) {
                Text(options.newLine.map { "New line: \($0.name)" } ?? "New line: \(newLineName)").tag(Choice.newLine)
            }
            if allowPrivate || options.isPrivate { Text("Only me").tag(Choice.onlyMe) }
        }
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// Yes or No, with neither chosen until they tap. Used for parents and grandparents.
struct LivingChoice: View {
    let name: String
    @Binding var answered: Bool
    @Binding var isLiving: Bool

    private var question: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Are they still living?" : "Is \(trimmed) still living?"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(question).font(.headline).foregroundStyle(Palette.ink)
            HStack(spacing: 8) {
                ChoiceChip(text: "Yes", isOn: answered && isLiving) { answered = true; isLiving = true }
                ChoiceChip(text: "No", isOn: answered && !isLiving) { answered = true; isLiving = false }
            }
            if !answered {
                Text("Choose one before you save. This changes how they appear in the tree.")
                    .font(.caption).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }
}
