import SwiftData
import SwiftUI

/// The family's lines (protocol 1.2): rename them, add one, or remove an empty one. Each line is shared only with
/// the relatives the keeper chooses, so a partner's family never shows to the keeper's brothers by default.
struct FamilyLinesView: View {
    @EnvironmentObject private var app: AppState
    @Query private var people: [Person]
    @Query(sort: \FamilyLine.sortIndex) private var rows: [FamilyLine]
    @State private var names: [String: String] = [:]
    @State private var newName = ""
    @State private var removing: LineData?

    private var lines: [LineData] { rows.compactMap(\.data) }
    private func count(_ side: Side) -> Int { people.filter { $0.side == side }.count }

    var body: some View {
        Form {
            Section {
                ForEach(lines) { l in
                    HStack(spacing: 10) {
                        Circle().fill(Palette.line(l.colorIndex).ink).frame(width: 12, height: 12).accessibilityHidden(true)
                        TextField("Line name", text: Binding(get: { names[l.id.rawValue] ?? l.name },
                                                             set: { names[l.id.rawValue] = $0 }))
                            .onSubmit { rename(l) }
                        Text("\(count(l.id))").font(.caption).foregroundStyle(Palette.muted)
                            .accessibilityLabel(count(l.id) == 1 ? "1 person" : "\(count(l.id)) people")
                    }
                    .frame(minHeight: 44)
                    .swipeActions { if count(l.id) == 0 { Button("Remove", role: .destructive) { removing = l } } }
                    .accessibilityAction(named: "Remove") { if count(l.id) == 0 { removing = l } }
                }
            } header: { Text("Family lines") } footer: {
                Text("Family lines control which side of the family can see which people. Your mother's family and your father's family can stay separate, and you choose which relatives see each one. A line can be removed once nobody is on it.")
            }
            if lines.contains(where: { (names[$0.id.rawValue] ?? $0.name) != $0.name }) {
                Section { Button("Save names") { for l in lines { rename(l) } } }
            }
            Section {
                if app.canAddLine {
                    TextField("For example, Claire's family", text: $newName)
                    Button("Add family line") {
                        let line = app.newLine(named: newName)
                        newName = ""
                        Task { _ = await app.commit(.line(line)) }
                    }
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                } else {
                    Text("A family can have up to \(LineData.maxLines) lines.").foregroundStyle(Palette.muted)
                }
            } header: { Text("Add a line") }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("Family lines")
        .confirmationDialog("Remove this line?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible) {
            Button("Remove \(removing?.name ?? "line")", role: .destructive) {
                if let l = removing, app.store.retireLine(l.id) { app.banner = "\(l.name) removed." }
                removing = nil
            }
        } message: { Text("Nobody is on this line. Once removed, it can't come back.") }
    }

    private func rename(_ l: LineData) {
        guard let n = names[l.id.rawValue], n != l.name else { return }
        var u = l; u.name = n
        names[l.id.rawValue] = nil
        Task { _ = await app.commit(.line(u.cleaned)) }
    }
}
