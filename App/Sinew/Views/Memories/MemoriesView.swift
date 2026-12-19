import PhotosUI
import SwiftData
import SwiftUI

/// Stories and photos for the whole family.
struct MemoriesView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var sync: SyncEngine
    @Query(sort: \Story.createdAt, order: .reverse) private var stories: [Story]
    @Query(sort: \PhotoItem.createdAt, order: .reverse) private var photos: [PhotoItem]
    @State private var part: Part = .stories
    @State private var newStory = false
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var importedPhotos: [PhotoData] = []
    @State private var editingPhoto: PhotoItem?
    @StateObject private var player = AudioPlayer()
    @Query(sort: \SuggestionItem.createdAt, order: .reverse) private var suggestions: [SuggestionItem]

    enum Part: String { case stories, photos }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ScreenTitle(text: "Memories")
                Picker("Show", selection: $part) {
                    Text("Stories").tag(Part.stories)
                    Text("Photos").tag(Part.photos)
                }
                .pickerStyle(.segmented)
                .sensoryFeedback(.selection, trigger: part)
                if part == .stories {
                    ForEach(waiting(.stories)) { PendingSuggestionCard(item: $0, phrase: app.approverPhrase) }
                    if stories.isEmpty && waiting(.stories).isEmpty {
                        EmptyStateView(symbol: "mic", title: "Every family has stories",
                                       message: app.canEdit ? "Tap Record a story below." : "Stories your family saves show here.")
                    }
                    ForEach(stories) { StoryRow(story: $0, player: player) }
                } else {
                    ForEach(waiting(.photos)) { PendingSuggestionCard(item: $0, phrase: app.approverPhrase) }
                    if photos.isEmpty && waiting(.photos).isEmpty {
                        EmptyStateView(symbol: "photo.stack", title: "Your photo archive",
                                       message: app.canEdit ? "Tap Add photos below." : "Photos your family saves show here.")
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 8)], spacing: 8) {
                        ForEach(photos) { p in
                            Button { editingPhoto = p } label: {
                                SealedImage(attachmentID: p.attachmentID).frame(height: 104)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .accessibilityLabel(p.caption.isEmpty ? "Photo" : p.caption)
                        }
                    }
                }
                NavigationLink { VaultView() } label: {
                    HStack {
                        Text("Papers")
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Palette.muted)
                    }
                    .font(.body.weight(.semibold)).foregroundStyle(Palette.ink)
                    .frame(minHeight: 44)
                }
                NavigationLink { HealthView() } label: {
                    HStack {
                        Text("Health")
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Palette.muted)
                    }
                    .font(.body.weight(.semibold)).foregroundStyle(Palette.ink)
                    .frame(minHeight: 44)
                }
            }
            .padding(20)
        }
        .screenBackground()
        .task { if !app.isKeeper { sync.reconcileOutgoingSuggestions() } }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if app.canEdit {
                Group {
                    if part == .stories { recordButton(fixed: false) } else { photosButton(fixed: false) }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(.bar)
            }
        }
        .sheet(isPresented: $newStory) { NavigationStack { StoryEditor(about: []) } }
        .sheet(item: $editingPhoto) { p in NavigationStack { PhotoEditor(queue: [p.data], isNew: false) } }
        .sheet(isPresented: Binding(get: { !importedPhotos.isEmpty }, set: { if !$0 { importedPhotos = [] } })) {
            NavigationStack { PhotoEditor(queue: importedPhotos, isNew: true) }
        }
        .onChange(of: pickerItems) { _, items in
            // Clearing the selection below fires this again with nothing; ignore that.
            guard !items.isEmpty else { return }
            Task {
                var drafts: [PhotoData] = []
                for item in items {
                    guard let data = try? await item.loadTransferable(type: Data.self),
                          let id = try? AttachmentStore.shared.save(Self.normalized(data)) else { continue }
                    drafts.append(PhotoData(attachmentID: id))
                }
                pickerItems = []
                part = .photos
                importedPhotos = drafts
            }
        }
        .onDisappear { player.stop() }
    }

    private func waiting(_ place: SuggestionPeople.Place) -> [SuggestionItem] {
        guard app.role == .contributor else { return [] }
        return suggestions.filter { item in
            guard !item.isIncoming, item.status != .approved, item.status != .declined,
                  let payload = item.payload, SuggestionPeople.place(payload) == place else { return false }
            switch payload {
            case .story(let d): return !stories.contains { $0.id == d.id }
            case .photo(let d): return !photos.contains { $0.id == d.id }
            default: return false
            }
        }
    }

    /// `fixed` keeps the label on one line, so the side-by-side layout is chosen only when both fit unwrapped.
    private func recordButton(fixed: Bool) -> some View {
        Button { newStory = true } label: { Label("Record a story", systemImage: "mic.fill").fixedSize(horizontal: fixed, vertical: false) }
            .buttonStyle(PrimaryButtonStyle())
    }

    private func photosButton(fixed: Bool) -> some View {
        PhotosPicker(selection: $pickerItems, maxSelectionCount: 20, matching: .images) {
            Label("Add photos", systemImage: "photo.badge.plus").fixedSize(horizontal: fixed, vertical: false)
                .font(.headline).foregroundStyle(Palette.ink)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Palette.divider, lineWidth: 1))
        }
    }

    /// Re-encodes as JPEG, which also drops location and camera metadata.
    static func normalized(_ data: Data) -> Data {
        guard let image = UIImage(data: data), let jpeg = image.jpegData(compressionQuality: 0.85) else { return data }
        return jpeg
    }
}

struct StoryRow: View {
    @EnvironmentObject private var app: AppState
    let story: Story
    @ObservedObject var player: AudioPlayer
    @State private var editing = false

    /// A typed title wins. Otherwise a name built from what is known, so no two rows read "Untitled story".
    private var displayTitle: String {
        if !story.title.isEmpty { return story.title }
        // The teller and period already show in the row, so the name says who it's about, or when it was added.
        let about = story.personIDs.prefix(3).compactMap { app.store.person($0)?.givenName }.filter { !$0.isEmpty }
        if !about.isEmpty { return "About \(about.joined(separator: " and "))" }
        return "\(story.kind == .voice ? "Voice story" : "Story") from \(story.createdAt.formatted(.dateTime.day().month(.abbreviated)))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Tag(text: story.kind == .voice ? "Voice" : "Written", kind: story.kind == .voice ? .gold : .plum)
                if story.isPrivate { Tag(text: "Only you") }
                Spacer()
                if !story.periodLabel.isEmpty { Text(story.periodLabel).font(.caption).foregroundStyle(Palette.muted) }
            }
            Text(displayTitle).font(Typeface.serif(20, relativeTo: .title3)).foregroundStyle(Palette.ink)
            HStack(spacing: 4) {
                if !story.author.isEmpty { Text((story.kind == .voice ? "Told by " : "Written by ") + story.author) }
                if story.kind == .voice { Text("· \(Int(story.durationSeconds / 60)) min \(Int(story.durationSeconds) % 60) s") }
            }
            .font(.caption).foregroundStyle(Palette.muted)
            if !story.body.isEmpty {
                Text("“\(story.body)”").font(Typeface.serif(16, weight: .italic, relativeTo: .body)).foregroundStyle(Palette.ink).lineLimit(4)
            }
            PeopleNames(ids: story.personIDs)
            HStack {
                if let audio = story.audioID {
                    Button { player.toggle(audio) } label: {
                        Label(player.playingID == audio ? "Stop" : "Listen", systemImage: player.playingID == audio ? "stop.fill" : "play.fill")
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.bordered).tint(Palette.mulberryInk)
                }
                Spacer()
                if app.canEdit {
                    Button { editing = true } label: {
                        Text("Edit").font(.subheadline.weight(.semibold)).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                }
            }
        }
        .cardStyle()
        .sheet(isPresented: $editing) { NavigationStack { StoryEditor(original: story.data) } }
    }
}
