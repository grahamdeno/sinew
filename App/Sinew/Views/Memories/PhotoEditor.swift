import SwiftData
import SwiftUI

/// Screen 5: describe photos one at a time: when, where, who, and a caption.
struct PhotoEditor: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var queue: [PhotoData]
    @State private var index = 0
    @State private var note = ""
    @State private var confirmDelete = false
    @State private var confirmDiscard = false
    @State private var saving = false
    let isNew: Bool

    init(queue: [PhotoData], isNew: Bool) {
        _queue = State(initialValue: queue)
        self.isNew = isNew
    }

    var body: some View {
        Form {
            if queue.indices.contains(index) {
                Section {
                    SealedImage(attachmentID: queue[index].attachmentID, contentMode: .fit)
                        .frame(maxHeight: 280)
                        .listRowInsets(EdgeInsets())
                }
                if isNew {
                    DisclosureGroup("Add details") {
                        TextField("When, for example Summer 1964", text: $queue[index].whenLabel)
                        TextField("Where", text: $queue[index].place)
                        NavigationLink { PeoplePicker(selection: $queue[index].personIDs) } label: {
                            LabeledContent("About", value: queue[index].personIDs.isEmpty ? "Choose" : "\(queue[index].personIDs.count) people")
                        }
                        TextField("Caption", text: $queue[index].caption, axis: .vertical).lineLimit(2...6)
                    }
                } else {
                    Section("Photo details") {
                        TextField("When, for example Summer 1964", text: $queue[index].whenLabel)
                        TextField("Where", text: $queue[index].place)
                        NavigationLink { PeoplePicker(selection: $queue[index].personIDs) } label: {
                            LabeledContent("About", value: queue[index].personIDs.isEmpty ? "Choose" : "\(queue[index].personIDs.count) people")
                        }
                        TextField("Caption", text: $queue[index].caption, axis: .vertical).lineLimit(2...6)
                    }
                }
                // The keeper's "Only me" and who will see it, for every photo (restored after PR 8, Fable S2).
                Section {
                    if app.isKeeper { Toggle("Only me", isOn: $queue[index].isPrivate) }
                    AudienceLabel(scope: app.store.policy.scope(for: .photo(queue[index])),
                                  reason: app.store.policy.privateReason(for: queue[index].personIDs))
                }
                if app.role == .contributor {
                    Section { TextField("Note for \(app.approverPhrase) (optional)", text: $note) } footer: {
                        Text("This waits until \(app.approverPhrase) approves it.")
                    }
                }
                if !isNew && app.canEdit { Section { Button("Delete photo", role: .destructive) { confirmDelete = true } } }
            }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle(queue.count > 1 ? "\(index + 1) of \(queue.count)" : "Photo")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    if isNew && queue.count - index > 1 { confirmDiscard = true } else { discardRemaining(); dismiss() }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                if isNew && queue.count - index > 1 {
                    Button(app.role == .contributor ? "Suggest all \(queue.count - index) photos" : "Add all \(queue.count - index) photos") {
                        Task { await saveRest() }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                } else {
                    Button(app.role == .contributor ? "Suggest" : (isNew ? "Add to archive" : "Save")) {
                        Task { await saveCurrent() }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                }
            }
            .disabled(!app.canEdit || saving)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(.bar)
        }
        .confirmationDialog("Discard \(queue.count - index) photos not added yet?", isPresented: $confirmDiscard,
                            titleVisibility: .visible) {
            Button("Discard photos", role: .destructive) { discardRemaining(); dismiss() }
            Button("Add them without details") { Task { await saveRest() } }
        }
        .sensoryFeedback(.warning, trigger: confirmDelete) { _, shown in shown }
        .confirmationDialog("Delete this photo?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                Task { if await app.commit(.deletion(type: .photo, recordID: queue[index].id.uuidString), note: note) { dismiss() } }
            }
        }
    }

    private func discardRemaining() {
        if isNew { for p in queue[index...] { AttachmentStore.shared.remove(p.attachmentID) } }
    }

    /// Adds this photo and every one after it as they are; details can be added later from the archive.
    private func saveRest() async {
        saving = true
        defer { saving = false }
        while queue.indices.contains(index) {
            guard await app.commit(.photo(queue[index]), note: note) else { return }
            if index + 1 < queue.count { index += 1 } else { break }
        }
        dismiss()
    }

    private func saveCurrent() async {
        guard await app.commit(.photo(queue[index]), note: note) else { return }
        if index + 1 < queue.count { index += 1 } else { dismiss() }
    }
}
