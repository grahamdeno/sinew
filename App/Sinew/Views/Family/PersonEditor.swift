import SwiftData
import SwiftUI

/// Adds or edits a person, and optionally connects them to someone already in the tree.
struct PersonEditor: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Person.givenName) private var people: [Person]
    let original: PersonData?
    @State private var draft = PersonData()
    @State private var birthYear = ""
    @State private var deathYear = ""
    @State private var connectTo: UUID?
    @State private var connection: Connection = .parentOf
    @State private var qualifier: RelationshipQualifier = .biological
    @State private var note = ""
    @State private var confirmDelete = false
    @State private var loaded = false
    @State private var otherNames: [NameEntry] = []
    /// New relatives are not saved as living until this is answered. Editing keeps the answer already on the record.
    @State private var livingAnswered = false

    /// One row of "Other last names"; identified so deleting a row never edits the wrong one.
    struct NameEntry: Identifiable { let id = UUID(); var text = "" }

    enum Connection: String, CaseIterable, Identifiable {
        case parentOf = "Parent of", childOf = "Child of", partnerOf = "Partner of"
        var id: String { rawValue }
    }

    var body: some View {
        Form {
            Section("Name") {
                TextField("First name", text: $draft.givenName)
                TextField("Last name", text: $draft.familyName)
                TextField("Last name at birth (if different)", text: $draft.birthName)
            }
            // Change 45: a plain list, no dates. Visible to whoever can see this person, so the footer says so.
            Section {
                ForEach($otherNames) { $entry in
                    TextField("Other last name", text: $entry.text)
                }
                .onDelete { otherNames.remove(atOffsets: $0) }
                if otherNames.count < PersonNames.maxOtherNames {
                    Button("Add another last name") { otherNames.append(NameEntry()) }
                        .frame(minHeight: 44)
                }
            } header: {
                Text("Other last names")
            } footer: {
                Text("Everyone who can see this person sees these names.")
            }
            Section("Life") {
                if original == nil {
                    LivingChoice(name: draft.givenName, answered: $livingAnswered, isLiving: $draft.isLiving)
                } else {
                    Toggle("Still living", isOn: $draft.isLiving)
                }
                TextField("Birth year", text: $birthYear).keyboardType(.numberPad)
                if !draft.isLiving { TextField("Year of death", text: $deathYear).keyboardType(.numberPad) }
                Toggle("Dates are approximate", isOn: $draft.datesApproximate)
                TextField("Birthplace", text: $draft.birthPlace)
            }
            Section {
                Picker("Family line", selection: $draft.side) {
                    Text("Immediate family").tag(Side.core)
                    ForEach(app.lines) { Text($0.name).tag($0.id) }
                }
                if app.isKeeper { Toggle("Only me", isOn: $draft.isPrivate) }
            } header: { Text("Family line") } footer: {
                Text("Immediate family is you, your partner, siblings and children; everyone you invite can see them. Each family line is shared only with the relatives you choose. Add or rename lines in Settings.")
            }
            if original == nil, !people.isEmpty {
                Section("Connect to") {
                    Picker("Relationship", selection: $connection) {
                        ForEach(Connection.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Person", selection: $connectTo) {
                        Text("No one yet").tag(UUID?.none)
                        ForEach(people) { Text($0.fullName).tag(UUID?.some($0.id)) }
                    }
                    if connection != .partnerOf {
                        Picker("Kind", selection: $qualifier) { ForEach(RelationshipQualifier.allCases) { Text($0.label).tag($0) } }
                    }
                }
            }
            Section("Notes") { TextField("A line about them", text: $draft.notes, axis: .vertical).lineLimit(3...8) }
            if app.role == .contributor {
                Section { TextField("Note for \(app.approverPhrase) (optional)", text: $note) } footer: {
                    Text("Your change waits until \(app.approverPhrase) approves it.")
                }
            }
            if original != nil && app.canEdit {
                Section { Button("Remove this person", role: .destructive) { confirmDelete = true } }
            }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle(original == nil ? "Add a relative" : "Edit details")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        }
        .bottomAction(app.role == .contributor ? "Suggest" : "Save",
                      disabled: draft.givenName.trimmingCharacters(in: .whitespaces).isEmpty || (original == nil && !livingAnswered)) {
            Task { await save() }
        }
        .sensoryFeedback(.warning, trigger: confirmDelete) { _, shown in shown }
        .confirmationDialog("Remove this person?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { Task { await remove() } }
        } message: { Text("Their connections and health entries are removed too.") }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            if let original {
                draft = original
                otherNames = PersonNames.otherNames(original).map { NameEntry(text: $0) }
                birthYear = original.birthYear.map(String.init) ?? ""
                deathYear = original.deathYear.map(String.init) ?? ""
            }
        }
    }

    private func save() async {
        draft.birthYear = Int(birthYear)
        draft.deathYear = draft.isLiving ? nil : Int(deathYear)
        draft.birthName = PersonNames.storedBirthName(draft.birthName, current: draft.familyName)
        draft.otherNames = PersonNames.clamp(otherNames.map(\.text), current: draft.familyName,
                                             birth: PersonNames.birthSurname(draft))
        guard await app.commit(.person(draft), note: note) else { return }
        if let other = connectTo, original == nil {
            let rel: RelationshipData
            switch connection {
            case .parentOf: rel = RelationshipData(fromID: draft.id, toID: other, kind: .parent, qualifier: qualifier)
            case .childOf: rel = RelationshipData(fromID: other, toID: draft.id, kind: .parent, qualifier: qualifier)
            case .partnerOf: rel = RelationshipData(fromID: draft.id, toID: other, kind: .spouse)
            }
            _ = await app.commit(.relationship(rel), note: note)
        }
        dismiss()
    }

    private func remove() async {
        guard let original else { return }
        if await app.commit(.deletion(type: .person, recordID: original.id.uuidString), note: note) { dismiss() }
    }
}
