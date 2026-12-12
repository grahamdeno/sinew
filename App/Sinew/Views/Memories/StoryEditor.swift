import SwiftData
import SwiftUI

/// Screen 4: record or write a story.
struct StoryEditor: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @StateObject private var recorder = AudioRecorder()
    @State private var draft: StoryData
    @State private var mode: StoryKind
    @State private var promptIndex = Int.random(in: 0..<StoryPrompts.all.count)
    @State private var note = ""
    @State private var confirmDelete = false
    @State private var confirmRerecord = false
    private let isNew: Bool
    /// The saved recording, kept until a replacement is saved.
    private let originalAudio: UUID?

    init(about people: [UUID]) {
        _draft = State(initialValue: StoryData(personIDs: people))
        _mode = State(initialValue: .voice)
        isNew = true
        originalAudio = nil
    }

    init(original: StoryData) {
        _draft = State(initialValue: original)
        _mode = State(initialValue: original.kind)
        isNew = false
        originalAudio = original.audioID
    }

    var body: some View {
        Form {
            if isNew {
                Picker("How", selection: $mode) {
                    Text("Speak").tag(StoryKind.voice)
                    Text("Write").tag(StoryKind.written)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(StoryPrompts.all[promptIndex].0).font(Typeface.serif(20, relativeTo: .title3)).foregroundStyle(Palette.plumNoir)
                        Text(StoryPrompts.all[promptIndex].1).font(.subheadline).foregroundStyle(Palette.muted)
                    }
                    Button("Another prompt", systemImage: "shuffle") { promptIndex = (promptIndex + 1) % StoryPrompts.all.count }
                } header: { Text("Today's prompt") }
            }
            Section("Story") {
                TextField("Title", text: $draft.title)
                TextField("Told or written by", text: $draft.author)
                TextField("When, for example 1960s", text: $draft.periodLabel)
                NavigationLink {
                    PeoplePicker(selection: $draft.personIDs)
                } label: {
                    LabeledContent("About", value: draft.personIDs.isEmpty ? "Choose" : "\(draft.personIDs.count) people")
                }
            }
            if mode == .voice {
                Section {
                    if draft.audioID != nil, !recorder.isRecording {
                        Label("Recorded, \(Int(draft.durationSeconds)) seconds", systemImage: "waveform").foregroundStyle(Palette.sageInk)
                        Button("Record again", role: .destructive) { confirmRerecord = true }
                    } else {
                        HStack {
                            Text(timeString(recorder.elapsed)).font(.system(.title, design: .monospaced)).foregroundStyle(Palette.ink)
                            Spacer()
                            Button {
                                Task {
                                    if recorder.isRecording {
                                        if case let (id, duration)? = recorder.stop() { draft.audioID = id; draft.durationSeconds = duration }
                                    } else { await recorder.start() }
                                }
                            } label: {
                                Image(systemName: recorder.isRecording ? "stop.circle.fill" : "record.circle")
                                    .font(.system(size: 52)).foregroundStyle(Palette.mulberry)
                            }
                            .accessibilityLabel(recorder.isRecording ? "Stop recording" : "Start recording")
                        }
                        if recorder.isRecording { ProgressView(value: Double(recorder.level)).tint(Palette.antiqueGold) }
                    }
                } footer: { Text("Recorded and sealed on this iPhone.") }
                if recorder.permissionDenied {
                    Text("Sinew needs microphone access to record. You can turn it on in Settings.").foregroundStyle(Palette.error)
                }
            }
            Section(mode == .voice ? "Notes or transcript" : "The story") {
                TextField(mode == .voice ? "Optional" : "Write it the way they'd tell it", text: $draft.body, axis: .vertical).lineLimit(6...20)
            }
            Section {
                if app.isKeeper { Toggle("Only me", isOn: $draft.isPrivate) }
                AudienceLabel(scope: app.store.policy.scope(for: .story(draft)), reason: app.store.policy.privateReason(for: draft.personIDs))
            }
            if app.role == .contributor {
                Section { TextField("Note for the keeper (optional)", text: $note) }
            }
            if !isNew && app.canEdit {
                Section { Button("Delete story", role: .destructive) { confirmDelete = true } }
            }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle(isNew ? "New story" : "Edit story")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    recorder.cancel()
                    discardUnsavedRecording()
                    dismiss()
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(app.role == .contributor ? "Suggest" : "Save") { Task { await save() } }
                    .disabled(draft.title.isEmpty && draft.body.isEmpty && draft.audioID == nil)
            }
        }
        .confirmationDialog("Record again?", isPresented: $confirmRerecord, titleVisibility: .visible) {
            Button("Record again", role: .destructive) {
                discardUnsavedRecording()
                draft.audioID = nil
                draft.durationSeconds = 0
            }
        } message: {
            Text(originalAudio != nil ? "The saved recording stays until you save the new one." : "This recording will be discarded.")
        }
        .confirmationDialog("Delete this story?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                Task { if await app.commit(.deletion(type: .story, recordID: draft.id.uuidString), note: note) { dismiss() } }
            }
        }
    }

    private func save() async {
        if recorder.isRecording, case let (id, d)? = recorder.stop() { draft.audioID = id; draft.durationSeconds = d }
        draft.kind = draft.audioID != nil ? .voice : .written
        if draft.title.isEmpty && isNew { draft.title = StoryPrompts.all[promptIndex].0 }
        if await app.commit(.story(draft), note: note) {
            // The keeper's saved story now points at the new recording, so the old one can go.
            if app.isKeeper, let old = originalAudio, old != draft.audioID { AttachmentStore.shared.remove(old) }
            dismiss()
        }
    }

    /// Removes a recording made in this editor that hasn't been saved; never the saved one.
    private func discardUnsavedRecording() {
        if let a = draft.audioID, a != originalAudio { AttachmentStore.shared.remove(a) }
    }

    private func timeString(_ t: TimeInterval) -> String { String(format: "%02d:%02d", Int(t) / 60, Int(t) % 60) }
}

enum StoryPrompts {
    static let all: [(String, String)] = [
        ("Tell about your childhood home.", "What did it smell like? Who was always in the kitchen?"),
        ("How did your parents meet?", "Who told the story, and did the versions agree?"),
        ("What was a holiday like when you were young?", "Food, music, who argued, who laughed."),
        ("Describe your first job.", "What did you earn, and what did you buy?"),
        ("What did your grandparents do for a living?", "Where did they work, and what did they bring home?"),
        ("Tell about a time the family moved.", "Why, where to, and what was left behind?"),
        ("What recipe should never be lost?", "Who made it best, and what's the secret?"),
        ("Who was the family character?", "The one everyone still tells stories about."),
        ("What was school like?", "Teachers, friends, the walk there."),
        ("What do you want your grandchildren to know?", "Advice, a hope, a warning."),
    ]
}
