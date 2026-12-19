import SwiftData
import SwiftUI

/// A short guided interview that builds both sides of the tree from a few questions: partner, parents,
/// brothers and sisters, children, grandparents, aunts and uncles, and the partner's parents. Every step can be
/// skipped, and it can be run again later; people already recorded are shown and not asked for twice.
struct FamilyInterviewView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    /// Opened from Settings (pushed) rather than as a sheet: the back button replaces Close.
    var pushed = false
    @Query private var storedPeople: [Person]
    @Query private var storedRelationships: [Relationship]

    // A working copy, updated as each step saves, so later questions can use the names given earlier.
    @State private var people: [PersonData] = []
    @State private var relationships: [RelationshipData] = []
    @State private var loaded = false
    /// The number of questions when the interview opened, so "of N" never shrinks partway through.
    @State private var totalSteps = 0
    @State private var stepIndex = 0
    @State private var entries: [QuickEntry] = [QuickEntry()]
    @State private var parentSides: [Side] = [.sideA, .sideB]
    /// Where the partner's family goes; asked on that step because no side may be safe.
    @State private var partnersOptions = AddOptions(side: .sideB)
    @State private var addedCount = 0
    @State private var saving = false
    /// Parents get one extra screen: are they still living? Everyone else is saved from the name.
    @State private var askingLiving = false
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
    private var builder: FamilyBuilder { FamilyBuilder(graph: graph, rootID: root?.id, lines: app.lines) }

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
            } else if askingLiving, let step = current, let anchor = anchor(for: step) {
                livingForm(step, anchor: anchor)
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
            if !pushed {
                ToolbarItem(placement: .cancellationAction) { Button(current == nil ? "Close" : "Finish later") { dismiss() } }
            }
        }
        .onAppear {
            guard !loaded else { return }
            people = storedPeople.map(\.data)
            relationships = storedRelationships.map(\.data)
            loaded = true
            resetEntries()
            totalSteps = steps.count
        }
    }

    // MARK: Screens

    private func form(_ step: Step, anchor: PersonData) -> some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    // How far there is to go, so the interview is a finite task.
                    let total = max(totalSteps, steps.count, 1)
                    let position = min(total - (steps.count - stepIndex) + 1, total)
                    Text("Question \(position) of \(total)").font(.footnote.weight(.semibold)).foregroundStyle(Palette.muted)
                    ProgressView(value: Double(position), total: Double(total))
                        .tint(Palette.mulberryInk)
                        .accessibilityHidden(true)
                    Text(question(step, anchor: anchor)).font(Typeface.serif(26, relativeTo: .title)).foregroundStyle(Palette.plumNoir)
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
                            .font(.headline)
                            .focused($focused, equals: entry.id)
                            .submitLabel(.next)
                            .onSubmit { addRowIfNeeded(step, after: entry.id) }
                        TextField("Last name", text: $entry.familyName)
                            .font(.subheadline)
                            .foregroundStyle(Palette.muted)
                    }
                    .padding(.vertical, 4)
                }
                if entries.count < capacity(for: step) {
                    Button { addRow(step) } label: { Label("Add another", systemImage: "plus") }
                }
            }
            Section {
                Button(entries.contains { !$0.person.isEmpty } ? "Save and continue" : "Skip") {
                    if relation(for: step) == .parent && entries.contains(where: { !$0.person.isEmpty }) {
                        askingLiving = true
                    } else {
                        Task { await saveAndContinue(step, anchor: anchor) }
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(saving)
                .listRowBackground(Color.clear)
                if addedCount > 0 && stepIndex + 1 < steps.count && !entries.contains(where: { !$0.person.isEmpty }) {
                    // Stop with what is already in; the rest can be done later from Settings.
                    Button("Stop here, \(addedCount) \(addedCount == 1 ? "person" : "people") added") { stepIndex = steps.count }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(saving)
                        .listRowBackground(Color.clear)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .id(stepIndex)
    }

    private func livingForm(_ step: Step, anchor: PersonData) -> some View {
        let named = entries.filter { !$0.person.isEmpty }
        return Form {
            Section {
                Text("Are they still living?").font(Typeface.serif(26, relativeTo: .title)).foregroundStyle(Palette.plumNoir)
                    .listRowBackground(Color.clear)
            }
            Section {
                ForEach($entries) { $entry in
                    if !entry.person.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            LivingChoice(name: entry.givenName, answered: $entry.livingAnswered, isLiving: $entry.isLiving)
                            if entry.livingAnswered && !entry.isLiving {
                                TextField("Year of death (if you know it)", text: $entry.deathYear)
                                    .keyboardType(.numberPad)
                            }
                        }
                    }
                }
            }
            Section {
                Button("Save and continue") { Task { await saveAndContinue(step, anchor: anchor) } }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(saving || named.contains { !$0.livingAnswered })
                    .listRowBackground(Color.clear)
            }
        }
        .scrollContentBackground(.hidden)
    }

    /// A calm finish that says what was made: people, generations and family lines. No confetti.
    private var finished: some View {
        let all = storedPeople.map(\.data)
        let graph = FamilyGraph(people: all, relationships: storedRelationships.map(\.data))
        let generations = root.map { Set(graph.generations(from: $0.id).values.filter { $0 != 99 }).count } ?? 1
        let lines = Set(all.filter { $0.side.isLine }.map(\.side)).count
        return VStack(spacing: Space.l) {
            Image(systemName: "tree.fill").font(.system(size: 48)).foregroundStyle(Palette.sageInk).accessibilityHidden(true)
            Text(addedCount == 0 ? "Nothing new this time" : "Your tree has \(all.count) \(all.count == 1 ? "person" : "people")")
                .font(TypeRamp.title).foregroundStyle(Palette.plumNoir).multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            if addedCount == 0 {
                Text("You can run this again any time from Settings.")
                    .multilineTextAlignment(.center).foregroundStyle(Palette.ink)
            } else {
                Text("\(generations) \(generations == 1 ? "generation" : "generations")\(lines > 0 ? ", \(lines) family \(lines == 1 ? "line" : "lines")" : "")")
                    .font(.headline).foregroundStyle(Palette.muted)
                Text("Tap anyone in the tree to add their family or record a story about them.")
                    .multilineTextAlignment(.center).foregroundStyle(Palette.ink)
            }
            Button(pushed ? "Done" : "See my tree") { dismiss() }.buttonStyle(PrimaryButtonStyle())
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
            return (graph.currentPartners(of: root.id).first ?? graph.partners(of: root.id).first).flatMap { id in people.first { $0.id == id } }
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
        case .parent: return max(0, 2 - graph.familyParents(of: a.id).count)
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
        case .auntsUncles: return "Who are \(a.givenName)'s brothers and sisters?"
        case .partnersParents: return "Who are \(a.givenName)'s parents?"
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

    // MARK: Entry rows

    private func suggestedFamilyName(_ step: Step) -> String {
        guard let a = anchor(for: step) else { return "" }
        // Parents and brothers or sisters get the anchor's last name at birth, when known (change 42).
        return PersonNames.suggestedSurname(for: relation(for: step), anchor: a)
    }

    private func blankEntry(_ step: Step) -> QuickEntry {
        var entry = QuickEntry()
        entry.livingAnswered = relation(for: step) != .parent
        return entry
    }

    private func resetEntries() {
        guard let step = current else { return }
        var first = blankEntry(step)
        first.familyName = suggestedFamilyName(step)
        entries = [first]
        if relation(for: step) == .parent && capacity(for: step) == 2 {
            entries.append(blankEntry(step))
        }
        if step == .rootParents {
            parentSides = builder.interviewParentPlacements().map(\.side)
        }
        if step == .partnersParents, let partner = anchor(for: step) {
            let p = builder.suggestedPlacement(for: .parent, of: partner)
            partnersOptions = AddOptions(side: p.side, isPrivate: p.isPrivate, newLine: p.newLine)
        }
        focused = first.id
    }

    private func addRow(_ step: Step) {
        var e = blankEntry(step)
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
        let payloads: [RecordPayload]
        switch step {
        case .rootParents:
            // Each parent may go on a different side.
            let rows = entries.enumerated().map { i, e -> (QuickPerson, AddOptions) in
                var o = builder.defaultOptions(for: .parent, of: a)
                if i < parentSides.count { o.side = parentSides[i]; o.isPrivate = false }
                return (e.person, o)
            }
            payloads = builder.planParents(rows, of: a)
        case .partnersParents:
            var o = builder.defaultOptions(for: .parent, of: a)
            o.side = partnersOptions.side
            o.isPrivate = partnersOptions.isPrivate
            o.newLine = partnersOptions.newLine
            payloads = builder.plan(adding: entries.map(\.person), as: .parent, of: a, options: o)
        default:
            payloads = builder.plan(adding: entries.map(\.person), as: rel, of: a, options: builder.defaultOptions(for: rel, of: a))
        }
        if !payloads.isEmpty {
            // The working copy changes only after the records are saved, so a retry asks the same question.
            guard await app.commitAll(payloads) else { return }
            absorb(payloads)
            if step == .rootParents { await nameLinesAfterParents() }
            addedCount += payloads.filter { if case .person = $0 { return true } else { return false } }.count
        }
        // Steps are recomputed from the updated working copy; move past the one just answered.
        let order = { (x: Step) in allSteps.firstIndex(of: x) ?? 0 }
        stepIndex = steps.firstIndex { order($0) > order(step) } ?? steps.count
        askingLiving = false
        resetEntries()
    }

    /// Names each parent's family line after that parent ("Linda's family") instead of "Mom's side" or "Dad's side",
    /// which don't fit every family. Only a line that still has its starting name, and holds just one named parent,
    /// is renamed; the keeper can rename any line in Settings.
    private func nameLinesAfterParents() async {
        let startingNames = Set(FamilyBuilder.startingLines.map(\.name))
        let named = entries.enumerated().filter { !$0.element.person.isEmpty && $0.offset < parentSides.count }
        for (i, e) in named {
            let side = parentSides[i]
            // Only a line that holds nobody but this new parent (the working copy already includes them).
            guard side != .core, people.filter({ $0.side == side }).count == 1,
                  var line = app.lines.first(where: { $0.id == side }), startingNames.contains(line.name) else { continue }
            line.name = "\(e.person.givenName.trimmingCharacters(in: .whitespacesAndNewlines))'s family"
            _ = await app.commit(.line(line.cleaned), quiet: true)
        }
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
