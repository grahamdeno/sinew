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
    @State private var entries: [QuickEntry] = [QuickEntry()]
    @State private var options: AddOptions?
    @State private var note = ""
    @State private var saving = false
    @FocusState private var focused: UUID?

    private var builder: FamilyBuilder {
        FamilyBuilder(graph: FamilyGraph(people: people.map(\.data), relationships: relationships.map(\.data)),
                      rootID: app.keeperPersonID)
    }
    private var graph: FamilyGraph { builder.graph }
    private var maxEntries: Int {
        switch relation {
        case .parent: return max(0, 2 - graph.parents(of: anchor.id).count)
        case .partner: return 1
        case .child, .sibling: return 12
        }
    }
    private var filled: [QuickPerson] { entries.map(\.person).filter { !$0.isEmpty } }

    var body: some View {
        Form {
            Section {
                ForEach($entries) { $entry in
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("First name", text: $entry.givenName)
                            .textContentType(.givenName)
                            .font(.headline)
                            .focused($focused, equals: entry.id)
                            .submitLabel(.next)
                            .onSubmit { addRowIfNeeded(after: entry.id) }
                        HStack {
                            TextField("Last name", text: $entry.familyName).textContentType(.familyName)
                            TextField("Born", text: $entry.birthYear)
                                .keyboardType(.numberPad)
                                .frame(width: 64)
                                .accessibilityLabel("Birth year")
                        }
                        Toggle("Living", isOn: $entry.isLiving).tint(Palette.mulberry)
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

            if let binding = optionsBinding {
                Section {
                    Picker("Family line", selection: binding.side) {
                        Text("Immediate family").tag(Side.core)
                        Text(app.settingsData.sideAName).tag(Side.sideA)
                        Text(app.settingsData.sideBName).tag(Side.sideB)
                    }
                    linkToggles(binding)
                    if relation != .partner {
                        Picker("Kind", selection: binding.qualifier) {
                            ForEach(RelationshipQualifier.allCases) { Text($0.label).tag($0) }
                        }
                    }
                } header: { Text("Filled in for you") } footer: { Text(sideFooter(binding.wrappedValue.side)) }
            }

            if app.role == .contributor {
                Section { TextField("Note for the keeper (optional)", text: $note) } footer: {
                    Text("Your additions wait in the keeper's inbox until they approve them.")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(app.role == .contributor ? "Suggest" : "Save") { Task { await save() } }
                    .disabled(filled.isEmpty || saving || maxEntries == 0)
            }
        }
        .onAppear {
            if options == nil { options = builder.defaultOptions(for: relation, of: anchor) }
            if entries.count == 1, entries[0].givenName.isEmpty, entries[0].familyName.isEmpty {
                entries[0].familyName = suggestedFamilyName
                focused = entries[0].id
            }
        }
    }

    private var optionsBinding: Binding<AddOptions>? {
        guard options != nil else { return nil }
        return Binding(get: { options! }, set: { options = $0 })
    }

    @ViewBuilder private func linkToggles(_ o: Binding<AddOptions>) -> some View {
        switch relation {
        case .parent:
            let existing = graph.parents(of: anchor.id)
            if existing.count == 1, graph.partners(of: existing[0]).isEmpty, let name = name(existing[0]) {
                Toggle("Partner of \(name)", isOn: o.partnerOfOtherParent).tint(Palette.mulberry)
            } else if existing.isEmpty && entries.count == 2 {
                Toggle("They were partners", isOn: o.partnerOfOtherParent).tint(Palette.mulberry)
            }
            let sibs = graph.siblings(of: anchor.id)
            if !sibs.isEmpty {
                Toggle("Also parent of \(names(sibs))", isOn: o.parentOfSiblings).tint(Palette.mulberry)
            }
        case .child:
            let partner = graph.partners(of: anchor.id)
            if partner.count == 1, let name = name(partner[0]) {
                Toggle("Also \(name)'s child", isOn: o.childOfPartner).tint(Palette.mulberry)
            }
        case .partner:
            let kids = graph.children(of: anchor.id).filter { graph.parents(of: $0).count == 1 }
            if !kids.isEmpty {
                Toggle("Step-parent of \(names(kids))", isOn: o.parentOfChildren).tint(Palette.mulberry)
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

    private func sideFooter(_ side: Side) -> String {
        if anchor.isPrivate { return "Linked to \(anchor.givenName) when you save. Only you can see them, like \(anchor.givenName)." }
        return "Linked to \(anchor.givenName) when you save. " + ScopePolicy.audience(side == .core ? .core : side == .sideA ? .sideA : .sideB,
                                                                                settings: app.settingsData) + " can see them."
    }

    private var suggestedFamilyName: String {
        switch relation {
        case .child, .sibling: return anchor.familyName
        case .parent: return graph.parents(of: anchor.id).isEmpty ? anchor.familyName : ""
        case .partner: return ""
        }
    }

    private func name(_ id: UUID) -> String? { people.first { $0.id == id }?.givenName }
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
        let payloads = builder.plan(adding: filled, as: relation, of: anchor, options: options)
        if await app.commitAll(payloads, note: note) { dismiss() }
    }
}

/// One row of the quick-add form.
struct QuickEntry: Identifiable, Equatable {
    let id = UUID()
    var givenName = ""
    var familyName = ""
    var birthYear = ""
    var isLiving = true

    var person: QuickPerson {
        QuickPerson(givenName: givenName, familyName: familyName,
                    birthYear: Int(birthYear.trimmingCharacters(in: .whitespaces)), isLiving: isLiving)
    }
}

/// The four "add" buttons shown on a person's profile and in the tree.
struct AddRelativesBar: View {
    let onAdd: (AddRelation) -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach(AddRelation.allCases) { r in
                Button { onAdd(r) } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "plus").font(.subheadline.weight(.semibold))
                        Text(r.label).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .foregroundStyle(Palette.mulberry)
                    .background(Palette.plumTint, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add \(r.label.lowercased())")
            }
        }
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
