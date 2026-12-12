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
                Section("Photo details") {
                    TextField("When, for example Summer 1964", text: $queue[index].whenLabel)
                    Toggle("Approximate", isOn: $queue[index].whenApproximate)
                    TextField("Where", text: $queue[index].place)
                    NavigationLink { PeoplePicker(selection: $queue[index].personIDs) } label: {
                        LabeledContent("People", value: queue[index].personIDs.isEmpty ? "Tag" : "\(queue[index].personIDs.count)")
                    }
                    TextField("Caption", text: $queue[index].caption, axis: .vertical).lineLimit(2...6)
                }
                Section {
                    if app.isKeeper { Toggle("Only me", isOn: $queue[index].isPrivate) }
                    AudienceLabel(scope: app.store.policy.scope(for: .photo(queue[index])), reason: app.store.policy.privateReason(for: queue[index].personIDs))
                }
                if app.role == .contributor { Section { TextField("Note for the keeper (optional)", text: $note) } }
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
                    if isNew { for p in queue[index...] { AttachmentStore.shared.remove(p.attachmentID) } }
                    dismiss()
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(index + 1 < queue.count ? "Next" : (app.role == .contributor ? "Suggest" : "Add to archive")) {
                    Task { await saveCurrent() }
                }
                .disabled(!app.canEdit)
            }
        }
        .confirmationDialog("Delete this photo?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                Task { if await app.commit(.deletion(type: .photo, recordID: queue[index].id.uuidString), note: note) { dismiss() } }
            }
        }
    }

    private func saveCurrent() async {
        guard await app.commit(.photo(queue[index]), note: note) else { return }
        if index + 1 < queue.count { index += 1 } else { dismiss() }
    }
}
