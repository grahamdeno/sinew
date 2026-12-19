import SwiftData
import SwiftUI

/// Screen 4: record or write a story.
struct StoryEditor: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @StateObject private var recorder = AudioRecorder()
    @State private var draft: StoryData
    @State private var mode: StoryKind
    @State private var promptIndex: Int
    @State private var note = ""
    @State private var confirmDelete = false
    @State private var confirmRerecord = false
    private let isNew: Bool
    /// The saved recording, kept until a replacement is saved.
    private let originalAudio: UUID?

    init(about people: [UUID]) {
        _draft = State(initialValue: StoryData(personIDs: people))
        _mode = State(initialValue: .voice)
        let day = Calendar.current.ordinality(of: .day, in: .era, for: .now) ?? 0
        _promptIndex = State(initialValue: day % max(StoryPrompts.all.count, 1))
        isNew = true
        originalAudio = nil
    }

    init(original: StoryData) {
        _draft = State(initialValue: original)
        _mode = State(initialValue: original.kind)
        _promptIndex = State(initialValue: 0)
        isNew = false
        originalAudio = original.audioID
    }

    var body: some View {
        if isNew { newStory } else { editForm }
    }

    private var newStory: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(StoryPrompts.all[promptIndex].0)
                .font(Typeface.serif(28, relativeTo: .title)).foregroundStyle(Palette.plumNoir)
            Text(StoryPrompts.all[promptIndex].1).foregroundStyle(Palette.muted)
            Button("A different idea") { promptIndex = (promptIndex + 1) % StoryPrompts.all.count }
                .font(.subheadline).foregroundStyle(Palette.mulberryInk)
            if mode == .written {
                TextField("Write it the way they'd tell it", text: $draft.body, axis: .vertical).lineLimit(6...16)
                Button("Speak it instead") { mode = .voice }.font(.subheadline).foregroundStyle(Palette.muted)
            } else if draft.audioID != nil && !recorder.isRecording {
                Label("Recorded, \(Int(draft.durationSeconds)) seconds", systemImage: "waveform").foregroundStyle(Palette.sageInk)
                DisclosureGroup("Add details") { detailFields }
            } else {
                Spacer()
                recordButton
                Button("Write it instead") { mode = .written }
                    .font(.subheadline).foregroundStyle(Palette.muted)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            if recorder.permissionDenied {
                Text("Sinew needs the microphone to record. You can allow it in Settings.").foregroundStyle(Palette.error)
            }
            Spacer(minLength: 0)
        }
        .padding(24)
        .screenBackground()
        .navigationTitle("New story")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { recorder.cancel(); discardUnsavedRecording(); dismiss() }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if mode == .written || draft.audioID != nil {
                Button(app.role == .contributor ? "Suggest" : "Save") { Task { await save() } }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(!canSave)
                    .padding()
                    .background(.bar)
            }
        }
    }

    private var editForm: some View {
        Form {
            if isNew {
                Picker("How", selection: $mode) {
                    Text("Speak").tag(StoryKind.voice)
                    Text("Write").tag(StoryKind.written)
                }
                .pickerStyle(.segmented)
                .sensoryFeedback(.selection, trigger: mode)
                .listRowBackground(Color.clear)
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(StoryPrompts.all[promptIndex].0).font(Typeface.serif(20, relativeTo: .title3)).foregroundStyle(Palette.plumNoir)
                        Text(StoryPrompts.all[promptIndex].1).font(.subheadline).foregroundStyle(Palette.muted)
                    }
                    Button("A different idea", systemImage: "shuffle") { promptIndex = (promptIndex + 1) % StoryPrompts.all.count }
                } header: { Text("Story idea") }
            }
            if mode == .voice {
                // The recording comes first; the record button itself sits at the bottom, under the thumb.
                Section {
                    if draft.audioID != nil, !recorder.isRecording {
                        Label("Recorded, \(Int(draft.durationSeconds)) seconds", systemImage: "waveform").foregroundStyle(Palette.sageInk)
                        Button("Record again", role: .destructive) { confirmRerecord = true }
                    } else {
                        Text(timeString(recorder.elapsed))
                            .font(.system(.largeTitle, design: .monospaced))
                            .foregroundStyle(recorder.isRecording ? Palette.ink : Palette.muted)
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel(recorder.isRecording ? "Recording, \(Int(recorder.elapsed)) seconds" : "Not recording yet")
                        if recorder.isRecording { ProgressView(value: Double(recorder.level)).tint(Palette.antiqueGold) }
                    }
                } footer: { Text("Recorded on this iPhone and kept locked here.") }
                if recorder.permissionDenied {
                    Text("Sinew needs microphone access to record. You can turn it on in Settings.").foregroundStyle(Palette.error)
                }
            }
            Section {
                if mode == .voice && isNew {
                    DisclosureGroup("Title, who's telling it, when") { detailFields }
                } else {
                    detailFields
                }
                NavigationLink {
                    PeoplePicker(selection: $draft.personIDs)
                } label: {
                    LabeledContent("About", value: draft.personIDs.isEmpty ? "Choose" : "\(draft.personIDs.count) people")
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
                Section { TextField("Note for \(app.approverPhrase) (optional)", text: $note) } footer: {
                    Text("This waits until \(app.approverPhrase) approves it.")
                }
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
            if showRecordButton {
                // While the big record button holds the bottom, Save stays reachable here.
                ToolbarItem(placement: .confirmationAction) {
                    Button(app.role == .contributor ? "Suggest" : "Save") { Task { await save() } }
                        .disabled(!canSave)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if showRecordButton {
                recordButton
            } else {
                Button(app.role == .contributor ? "Suggest" : "Save") { Task { await save() } }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(!canSave)
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(.bar)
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
        .sensoryFeedback(.warning, trigger: confirmDelete) { _, shown in shown }
        .confirmationDialog("Delete this story?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                Task { if await app.commit(.deletion(type: .story, recordID: draft.id.uuidString), note: note) { dismiss() } }
            }
        }
    }

    private func save() async {
        if recorder.isRecording, case let (id, d)? = recorder.stop() { draft.audioID = id; draft.durationSeconds = d }
        draft.kind = draft.audioID != nil ? .voice : .written
        // Left blank on purpose. A written story is not credited to whoever holds the phone, same as a recording,
        // because the words may be someone else's.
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

    private var canSave: Bool { !(draft.title.isEmpty && draft.body.isEmpty && draft.audioID == nil) || recorder.isRecording }

    private var showRecordButton: Bool { mode == .voice && (draft.audioID == nil || recorder.isRecording) }

    @ViewBuilder private var detailFields: some View {
        TextField("Title (the story idea if left empty)", text: $draft.title)
        TextField("Told or written by", text: $draft.author)
        TextField("When, for example 1960s", text: $draft.periodLabel)
    }

    /// One large button: tap to record, tap again to stop. The recording is kept as soon as it stops.
    private var recordButton: some View {
        Button {
            Task {
                if recorder.isRecording {
                    if case let (id, duration)? = recorder.stop() { draft.audioID = id; draft.durationSeconds = duration }
                } else { await recorder.start() }
            }
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    Circle().stroke(Palette.mulberryInk, lineWidth: 4).frame(width: 76, height: 76)
                    if recorder.isRecording {
                        RoundedRectangle(cornerRadius: 6).fill(Palette.mulberryInk).frame(width: 28, height: 28)
                    } else {
                        Circle().fill(Palette.mulberryInk).frame(width: 60, height: 60)
                    }
                }
                Text(recorder.isRecording ? "Tap to stop" : "Tap to record")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink)
            }
            .frame(maxWidth: .infinity, minHeight: 110)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(recorder.isRecording ? "Stop recording" : "Start recording")
        .sensoryFeedback(.impact(weight: .light), trigger: recorder.isRecording)
        .padding(.vertical, 8)
        .background(.bar)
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
