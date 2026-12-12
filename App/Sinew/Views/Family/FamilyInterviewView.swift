import SwiftData
import SwiftUI

/// A short guided interview that builds both sides of the tree from a few questions: partner, parents,
/// brothers and sisters, children, grandparents, aunts and uncles, and the partner's parents. Every step can be
/// skipped, and it can be run again later; people already recorded are shown and not asked for twice.
struct FamilyInterviewView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @Query private var storedPeople: [Person]
    @Query private var storedRelationships: [Relationship]

    // A working copy, updated as each step saves, so later questions can use the names given earlier.
    @State private var people: [PersonData] = []
    @State private var relationships: [RelationshipData] = []
    @State private var loaded = false
    @State private var stepIndex = 0
    @State private var entries: [QuickEntry] = [QuickEntry()]
    @State private var parentSides: [Side] = [.sideA, .sideB]
    @State private var addedCount = 0
    @State private var saving = false
    @FocusState private var focused: UUID?

    enum Step: Equatable {
        case partner, rootParents, rootSiblings, rootChildren
        case grandparents(Int), auntsUncles(Int), partnersParents
    }
    private let allSteps: [Step] = [.partner, .rootParents, .rootSiblings, .rootChildren,
                                    .grandparents(0), .grandparents(1),
                                    .auntsUncles(0), .auntsUncles(1), .partnersParents]

    private var graph: FamilyGraph { FamilyGraph(people: people, relationships: relationships) }
    private var root: PersonData? { app.keeperPersonID.flatMap { id in people.first { $0.id == id } } }
    private var builder: FamilyBuilder { FamilyBuilder(graph: graph, rootID: root?.id) }

    /// Steps that still apply, given what is recorded now.
    private var steps: [Step] { allSteps.filter { anchor(for: $0) != nil && capacity(for: $0) > 0 } }
    private var current: Step? { stepIndex < steps.count ? steps[stepIndex] : nil }

    var body: some View {
        Group {
            if !loaded {
                ProgressView()
            } else if root == nil {
                EmptyStateView(symbol: "person.crop.circle.badge.plus", title: "Add yourself first",
                               message: "The interview builds the tree out from you.")
            } else if let step = current, let anchor = anchor(for: step) {
                form(step, anchor: anchor)
            } else {
                finished
            }
        }
        .screenBackground()
        .navigationTitle("Build your tree")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(current == nil ? "Close" : "Finish later") { dismiss() } }
        }
        .onAppear {
            guard !loaded else { return }
            people = storedPeople.map(\.data)
            relationships = storedRelationships.map(\.data)
            loaded = true
            resetEntries()
        }
    }

    // MARK: Screens

    private func form(_ step: Step, anchor: PersonData) -> some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Step \(stepIndex + 1) of \(steps.count)").font(.caption.weight(.semibold)).foregroundStyle(Palette.goldInk)
                    Text(question(step, anchor: anchor)).font(Typeface.serif(26, relativeTo: .title)).foregroundStyle(Palette.plumNoir)
                    Text(hint(step, anchor: anchor)).font(.subheadline).foregroundStyle(Palette.muted)
                    let known = alreadyRecorded(step, anchor: anchor)
                    if !known.isEmpty {
                        Text("Already recorded: \(known)").font(.subheadline).foregroundStyle(Palette.ink)
                    }
                }
                .listRowBackground(Color.clear)
            }
            Section {
                ForEach($entries) { $entry in
                    let index = entries.firstIndex(where: { $0.id == entry.id }) ?? 0
                    VStack(alignment: .leading, spacing: 8) {
                        TextField(placeholder(step, index: index), text: $entry.givenName)
                            .textContentType(.givenName)
                            .font(.headline)
                            .focused($focused, equals: entry.id)
                            .submitLabel(.next)
                            .onSubmit { addRowIfNeeded(step, after: entry.id) }
                        HStack {
                            TextField("Last name", text: $entry.familyName).textContentType(.familyName)
                            TextField("Born", text: $entry.birthYear).keyboardType(.numberPad).frame(width: 64)
                                .accessibilityLabel("Birth year")
                        }
                        Toggle("Living", isOn: $entry.isLiving).tint(Palette.mulberry)
                        if step == .rootParents, index < parentSides.count {
                            Picker("Family line", selection: $parentSides[index]) {
                                Text(app.settingsData.sideAName).tag(Side.sideA)
                                Text(app.settingsData.sideBName).tag(Side.sideB)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                if entries.count < capacity(for: step) {
                    Button { addRow(step) } label: { Label("Add another", systemImage: "plus") }
                }
            }
            Section {
                Button(entries.contains { !$0.person.isEmpty } ? "Save and continue" : "Skip this question") {
                    Task { await saveAndContinue(step, anchor: anchor) }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(saving)
                .listRowBackground(Color.clear)
            }
        }
        .scrollContentBackground(.hidden)
        .id(stepIndex)
    }

    private var finished: some View {
        VStack(spacing: 16) {
            Image(systemName: "tree").font(.system(size: 44)).foregroundStyle(Palette.mulberry)
            Text("Your tree is started").font(Typeface.serif(28, relativeTo: .title)).foregroundStyle(Palette.plumNoir)
            Text(addedCount == 0 ? "Nothing new was added. You can run this again any time from the Family tab."
                 : "\(addedCount) \(addedCount == 1 ? "person" : "people") added and linked. To keep going, open anyone in the tree and use + Parent, + Partner, + Child or + Sibling.")
                .multilineTextAlignment(.center).foregroundStyle(Palette.ink)
            Button("Done") { dismiss() }.buttonStyle(PrimaryButtonStyle())
        }
        .padding(28)
    }

    // MARK: Questions

    private func anchor(for step: Step) -> PersonData? {
        guard let root else { return nil }
        switch step {
        case .partner, .rootParents, .rootSiblings, .rootChildren: return root
        case .grandparents(let i), .auntsUncles(let i):
            let parents = graph.parents(of: root.id).compactMap { id in people.first { $0.id == id } }
                .filter { $0.givenName != FamilyBuilder.unknownParentName }
                .sorted { ($0.side.rawValue, $0.givenName) < ($1.side.rawValue, $1.givenName) }
            return i < parents.count ? parents[i] : nil
        case .partnersParents:
            return graph.partners(of: root.id).first.flatMap { id in people.first { $0.id == id } }
        }
    }

    private func relation(for step: Step) -> AddRelation {
        switch step {
        case .partner: return .partner
        case .rootParents, .grandparents, .partnersParents: return .parent
        case .rootSiblings, .auntsUncles: return .sibling
        case .rootChildren: return .child
        }
    }

    private func capacity(for step: Step) -> Int {
        guard let a = anchor(for: step) else { return 0 }
        switch relation(for: step) {
        case .partner: return graph.partners(of: a.id).isEmpty ? 1 : 0
        case .parent: return max(0, 2 - graph.parents(of: a.id).count)
        case .child, .sibling: return 12
        }
    }

    private func question(_ step: Step, anchor a: PersonData) -> String {
        switch step {
        case .partner: return "Do you have a partner or spouse?"
        case .rootParents: return "Who are your parents?"
        case .rootSiblings: return "Any brothers or sisters?"
        case .rootChildren: return "Any children?"
        case .grandparents: return "Who are \(a.givenName)'s parents?"
        case .auntsUncles: return "Did \(a.givenName) have brothers or sisters?"
        case .partnersParents: return "Who are \(a.givenName)'s parents?"
        }
    }

    private func hint(_ step: Step, anchor a: PersonData) -> String {
        switch step {
        case .partner: return "Current or late. Add former partners later from your profile."
        case .rootParents: return "Choose which side each one's family belongs to. You can change it later."
        case .rootSiblings: return "Half-siblings too. They're linked to your parents automatically."
        case .rootChildren: return "They're linked to you and your partner automatically."
        case .grandparents: return "Your grandparents on \(sideName(a.side))."
        case .auntsUncles: return "Your aunts and uncles on \(sideName(a.side))."
        case .partnersParents: return "They go on \(sideName(builder.suggestedSide(for: .parent, of: a))), which your own relatives on the other side don't see."
        }
    }

    private func placeholder(_ step: Step, index: Int) -> String {
        switch step {
        case .rootParents, .grandparents, .partnersParents: return index == 0 ? "First parent's first name" : "Second parent's first name"
        case .partner: return "First name"
        default: return "First name"
        }
    }

    private func alreadyRecorded(_ step: Step, anchor a: PersonData) -> String {
        let ids: [UUID]
        switch relation(for: step) {
        case .parent: ids = graph.parents(of: a.id)
        case .sibling: ids = graph.siblings(of: a.id)
        case .child: ids = graph.children(of: a.id)
        case .partner: ids = graph.partners(of: a.id)
        }
        return ids.compactMap { id in people.first { $0.id == id }?.givenName }.joined(separator: ", ")
    }

    private func sideName(_ side: Side) -> String {
        switch side {
        case .sideA: return app.settingsData.sideAName
        case .sideB: return app.settingsData.sideBName
        case .core: return "your immediate family"
        }
    }

    // MARK: Entry rows

    private func suggestedFamilyName(_ step: Step) -> String {
        guard let a = anchor(for: step) else { return "" }
        switch step {
        case .rootSiblings, .rootChildren, .rootParents, .grandparents, .auntsUncles, .partnersParents: return a.familyName
        case .partner: return ""
        }
    }

    private func resetEntries() {
        guard let step = current else { return }
        var first = QuickEntry()
        first.familyName = suggestedFamilyName(step)
        entries = [first]
        if relation(for: step) == .parent && capacity(for: step) == 2 {
            entries.append(QuickEntry())
        }
        if step == .rootParents {
            let used = graph.parents(of: root?.id ?? UUID()).compactMap { id in people.first { $0.id == id }?.side }
            parentSides = used.contains(.sideA) ? [.sideB, .sideB] : [.sideA, .sideB]
        }
        focused = first.id
    }

    private func addRow(_ step: Step) {
        var e = QuickEntry()
        if relation(for: step) != .parent { e.familyName = suggestedFamilyName(step) }
        entries.append(e)
        focused = e.id
    }

    private func addRowIfNeeded(_ step: Step, after id: UUID) {
        let r = relation(for: step)
        if entries.last?.id == id, entries.count < capacity(for: step), r == .child || r == .sibling { addRow(step) }
    }

    // MARK: Saving

    private func saveAndContinue(_ step: Step, anchor a: PersonData) async {
        saving = true
        defer { saving = false }
        let rel = relation(for: step)
        var payloads: [RecordPayload] = []
        if step == .rootParents {
            // Each parent may go on a different side, so add them one at a time on the working copy.
            var addedIDs: [UUID] = []
            for (i, entry) in entries.enumerated() where !entry.person.isEmpty {
                var o = FamilyBuilder(graph: graph, rootID: root?.id).defaultOptions(for: .parent, of: a)
                o.side = i < parentSides.count ? parentSides[i] : o.side
                o.partnerOfOtherParent = false
                let part = FamilyBuilder(graph: graph, rootID: root?.id).plan(adding: [entry.person], as: .parent, of: a, options: o)
                absorb(part)
                payloads += part
                for case .person(let p) in part { addedIDs.append(p.id) }
            }
            if addedIDs.count == 2 {
                let link = RecordPayload.relationship(RelationshipData(fromID: addedIDs[0], toID: addedIDs[1], kind: .spouse))
                absorb([link]); payloads.append(link)
            } else if addedIDs.count == 1 {
                let others = graph.parents(of: a.id).filter { $0 != addedIDs[0] }
                if others.count == 1, graph.partners(of: others[0]).isEmpty {
                    let link = RecordPayload.relationship(RelationshipData(fromID: others[0], toID: addedIDs[0], kind: .spouse))
                    absorb([link]); payloads.append(link)
                }
            }
        } else {
            let o = builder.defaultOptions(for: rel, of: a)
            payloads = builder.plan(adding: entries.map(\.person), as: rel, of: a, options: o)
            absorb(payloads)
        }
        if !payloads.isEmpty {
            guard await app.commitAll(payloads) else { return }
            addedCount += payloads.filter { if case .person = $0 { return true } else { return false } }.count
        }
        // Steps are recomputed from the updated working copy; move past the one just answered.
        let answered = step
        if let i = steps.firstIndex(of: answered) { stepIndex = i + 1 } else {
            stepIndex = steps.firstIndex { allSteps.firstIndex(of: $0)! > allSteps.firstIndex(of: answered)! } ?? steps.count
        }
        resetEntries()
    }

    private func absorb(_ payloads: [RecordPayload]) {
        for p in payloads {
            switch p {
            case .person(let d): people.append(d)
            case .relationship(let r): relationships.append(r)
            default: break
            }
        }
    }
}
