import SwiftData
import SwiftUI

/// Every link a person has, in words ("Step-parent", "Former partner"), each with a visible
/// Change button: change the kind, mark a partnership as former, or remove the link. Also links this person to
/// someone already in the tree, so a wrong or missing link never means removing and re-entering people.
struct RelationshipsSection: View {
    @EnvironmentObject private var app: AppState
    let person: PersonData
    @Query private var people: [Person]
    @Query private var relationships: [Relationship]
    @State private var linking = false
    @State private var removing: RelationshipData?
    /// The keeper's last removed link, offered back for a few seconds.
    @State private var undoable: RelationshipData?

    private var links: [RelationshipData] {
        relationships.map(\.data).filter { $0.fromID == person.id || $0.toID == person.id }
            .sorted { order($0) < order($1) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "Family links")
            if links.isEmpty {
                Text("Not linked to anyone yet.").font(.subheadline).foregroundStyle(Palette.muted)
            }
            ForEach(links, id: \.id) { r in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(role(of: r)).font(.caption.weight(.semibold)).foregroundStyle(Palette.muted)
                        Text(otherName(r)).font(.body).foregroundStyle(Palette.ink)
                    }
                    Spacer()
                    if app.canEdit {
                        Menu {
                            changeOptions(r)
                            Divider()
                            Button("Remove this link", systemImage: "link.badge.minus", role: .destructive) {
                                // The keeper's removal is undoable, so no question first. A contributor's removal is a
                                // suggestion to the keeper and is confirmed as before.
                                if app.isKeeper { remove(r) } else { removing = r }
                            }
                        } label: {
                            Text("Change").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.mulberryInk)
                                .frame(minWidth: 64, minHeight: 44).contentShape(Rectangle())
                        }
                        .accessibilityLabel("Change link with \(otherName(r))")
                    }
                }
                .padding(.vertical, 2)
                .accessibilityElement(children: .contain)
            }
            if let r = undoable {
                UndoBar(text: "Link with \(otherName(r)) removed") { restore(r) }
                    .task(id: r.id) {
                        // With VoiceOver or Switch Control the bar stays until it is used or the screen is left.
                        guard !UndoBar.needsMoreTime else { return }
                        try? await Task.sleep(for: .seconds(6))
                        if !Task.isCancelled, undoable?.id == r.id { undoable = nil }
                    }
            }
            if app.canEdit {
                Button { linking = true } label: {
                    Label("Link to someone in the tree", systemImage: "link.badge.plus")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.mulberryInk)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .cardStyle()
        .sheet(isPresented: $linking) {
            NavigationStack { LinkExistingSheet(person: person) }.presentationDetents([.medium, .large])
        }
        .confirmationDialog("Remove this link?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible) {
            Button("Remove link", role: .destructive) {
                if let r = removing { Task { _ = await app.commit(.deletion(type: .relationship, recordID: r.id.uuidString)) } }
                removing = nil
            }
        } message: {
            Text("Both people stay in the tree. Only the link between them is removed.")
        }
    }

    private func remove(_ r: RelationshipData) {
        Task {
            if await app.commit(.deletion(type: .relationship, recordID: r.id.uuidString), quiet: true) { undoable = r }
        }
    }

    /// Puts the link back as a new record (a fresh id, so it never reuses the id of a deleted record).
    private func restore(_ r: RelationshipData) {
        undoable = nil
        var copy = r
        copy.id = UUID()
        Task { if await app.commit(.relationship(copy), quiet: true) { app.banner = "Link put back." } }
    }

    // MARK: Wording

    private func order(_ r: RelationshipData) -> Int {
        if r.kind == .parent && r.toID == person.id { return 0 }
        if r.kind == .spouse { return 1 }
        return 2
    }

    private func role(of r: RelationshipData) -> String {
        switch r.kind {
        case .spouse: return r.ended ? "Former partner" : "Partner"
        case .parent:
            let isParentOfPerson = r.toID == person.id
            switch r.qualifier {
            case .biological: return isParentOfPerson ? "Parent" : "Child"
            case .adoptive: return isParentOfPerson ? "Adoptive parent" : "Adopted child"
            case .step: return isParentOfPerson ? "Step-parent" : "Stepchild"
            case .foster: return isParentOfPerson ? "Foster parent" : "Foster child"
            }
        }
    }

    private func otherName(_ r: RelationshipData) -> String {
        let other = r.fromID == person.id ? r.toID : r.fromID
        return people.first { $0.id == other }?.fullName ?? "Someone removed"
    }

    @ViewBuilder private func changeOptions(_ r: RelationshipData) -> some View {
        switch r.kind {
        case .spouse:
            Button(r.ended ? "Mark as current partner" : "Mark as former or late partner") {
                var u = r; u.ended.toggle(); save(u)
            }
        case .parent:
            ForEach(RelationshipQualifier.allCases) { q in
                if q != r.qualifier {
                    Button(r.toID == person.id ? "Make it \(parentWord(q))" : "Make it \(childWord(q))") {
                        var u = r; u.qualifier = q; save(u)
                    }
                }
            }
            Button("Swap: \(otherName(r)) is the \(r.toID == person.id ? "child" : "parent")") {
                var u = r; let from = u.fromID; u.fromID = u.toID; u.toID = from; save(u)
            }
        }
    }

    private func parentWord(_ q: RelationshipQualifier) -> String {
        switch q { case .biological: return "a parent"; case .adoptive: return "an adoptive parent"
        case .step: return "a step-parent"; case .foster: return "a foster parent" }
    }
    private func childWord(_ q: RelationshipQualifier) -> String {
        switch q { case .biological: return "a child"; case .adoptive: return "an adopted child"
        case .step: return "a stepchild"; case .foster: return "a foster child" }
    }

    private func save(_ r: RelationshipData) { Task { _ = await app.commit(.relationship(r)) } }
}

/// Links a person to someone already in the tree.
struct LinkExistingSheet: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    let person: PersonData
    @Query(sort: \Person.givenName) private var people: [Person]
    @Query private var relationships: [Relationship]
    @State private var relation: AddRelation = .parent
    @State private var otherID: UUID?
    @State private var qualifier: RelationshipQualifier = .biological
    @State private var ended = false
    @State private var search = ""
    @State private var parentName = ""

    /// Called after the link (or the contributor's suggestion of it) was saved.
    var onLinked: (() -> Void)? = nil

    init(person: PersonData, relation: AddRelation = .parent, otherID: UUID? = nil, onLinked: (() -> Void)? = nil) {
        self.person = person
        self.onLinked = onLinked
        _relation = State(initialValue: relation)
        _otherID = State(initialValue: otherID)
    }

    private var candidates: [Person] {
        let others = people.filter { $0.id != person.id }
        let q = search.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? others : others.filter { $0.fullName.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        Form {
            // Reads as one sentence: "Add Dorothy's [parent] … who is [Linda]".
            Section {
                Picker("Relation", selection: $relation) {
                    ForEach(AddRelation.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .sensoryFeedback(.selection, trigger: relation)
                .listRowBackground(Color.clear)
            } header: { Text("\(person.givenName)'s …") }
            Section {
                TextField("Search names", text: $search).textInputAutocapitalization(.words)
                ForEach(candidates) { p in
                    Button { otherID = p.id } label: {
                        HStack {
                            Text(p.fullName).foregroundStyle(Palette.ink)
                            Spacer()
                            if otherID == p.id { Image(systemName: "checkmark").foregroundStyle(Palette.mulberryInk) }
                        }
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(otherID == p.id ? .isSelected : [])
                }
            } header: { Text("is") }
            Section {
                if relation == .partner {
                    Toggle("Former or late partner", isOn: $ended).tint(Palette.mulberry)
                } else if relation != .sibling {
                    Picker("How they're related", selection: $qualifier) { ForEach(RelationshipQualifier.allCases) { Text($0.label).tag($0) } }
                } else if needsParent {
                    // Brothers and sisters are linked through a parent, and neither has one yet: add one right here.
                    Text("Brothers and sisters are linked through a parent. Add their parent now, and both are linked.")
                        .font(.footnote).foregroundStyle(Palette.muted)
                    TextField("Their parent's first name", text: $parentName).textInputAutocapitalization(.words)
                } else {
                    Text("Brothers and sisters are linked through their parents, so \(person.givenName) gets the same parents.")
                        .font(.footnote).foregroundStyle(Palette.muted)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("Link to someone in the tree")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        }
        .bottomAction(needsParent ? "Add their parent" : linkTitle,
                      disabled: otherID == nil || (needsParent && parentName.trimmingCharacters(in: .whitespaces).isEmpty)) {
            Task { await link() }
        }
    }

    /// Linking two people as brother or sister when neither has a parent recorded.
    private var needsParent: Bool {
        // Keeper only: a contributor's three suggestions could be approved apart, leaving links to nobody.
        guard app.isKeeper, relation == .sibling, let other = otherID else { return false }
        let graph = FamilyGraph(people: people.map(\.data), relationships: relationships.map(\.data))
        return graph.familyParents(of: other).isEmpty && graph.familyParents(of: person.id).isEmpty
    }

    private var linkTitle: String {
        guard let id = otherID, let other = people.first(where: { $0.id == id }) else { return "Choose someone" }
        return "Link \(other.givenName) as \(person.givenName)'s \(relation.label.lowercased())"
    }

    private func link() async {
        guard let other = otherID else { return }
        let graph = FamilyGraph(people: people.map(\.data), relationships: relationships.map(\.data))
        var payloads: [RecordPayload] = []
        switch relation {
        case .parent: payloads = [.relationship(RelationshipData(fromID: other, toID: person.id, kind: .parent, qualifier: qualifier))]
        case .child: payloads = [.relationship(RelationshipData(fromID: person.id, toID: other, kind: .parent, qualifier: qualifier))]
        case .partner: payloads = [.relationship(RelationshipData(fromID: person.id, toID: other, kind: .spouse, ended: ended))]
        case .sibling:
            // Brothers and sisters share parents. Copy them only to whichever of the two has none recorded, so
            // nobody ends up with more than two parents.
            let theirs = graph.familyParents(of: other), mine = graph.familyParents(of: person.id)
            if theirs.isEmpty && mine.isEmpty && !app.isKeeper {
                app.banner = "Add a parent to either of them first, then link them as brother or sister."
                return
            } else if theirs.isEmpty && mine.isEmpty {
                let first = parentName.trimmingCharacters(in: .whitespaces)
                guard !first.isEmpty else { return }
                // Kept as private as either child; no last name guessed (it often differs).
                let otherPrivate = people.first { $0.id == other }?.data.isPrivate ?? false
                let parent = PersonData(givenName: first, side: person.side, isPrivate: person.isPrivate || otherPrivate)
                payloads = [.person(parent),
                            .relationship(RelationshipData(fromID: parent.id, toID: person.id, kind: .parent)),
                            .relationship(RelationshipData(fromID: parent.id, toID: other, kind: .parent))]
            } else if mine.isEmpty {
                for p in theirs { payloads.append(.relationship(RelationshipData(fromID: p, toID: person.id, kind: .parent))) }
            } else if theirs.isEmpty {
                for p in mine { payloads.append(.relationship(RelationshipData(fromID: p, toID: other, kind: .parent))) }
            } else if Set(theirs).isDisjoint(with: mine) {
                app.banner = "They already have different parents recorded. To make them half-siblings, add the shared parent to each of them from their profiles."
                return
            } else {
                app.banner = "Nothing to change: they already share a parent, so they show as brother or sister."
                return
            }
        }
        // Skip a link that already exists.
        let existing = relationships.map(\.data)
        payloads = payloads.filter { p in
            guard case .relationship(let r) = p else { return true }
            return !existing.contains { $0.kind == r.kind && Set([$0.fromID, $0.toID]) == Set([r.fromID, r.toID]) }
        }
        if await app.commitAll(payloads) {
            let name = people.first { $0.id == other }?.givenName ?? "them"
            app.banner = "\(person.givenName) linked to \(name)."
            onLinked?()
            dismiss()
        }
    }
}
