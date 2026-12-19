import PhotosUI
import SwiftData
import SwiftUI

/// A person's page: their name, their years, and their stories. Family links live one step away.
struct PersonView: View {
    @EnvironmentObject private var app: AppState
    let personID: UUID
    @Query private var people: [Person]
    @Query private var relationships: [Relationship]
    @Query(sort: \Story.createdAt, order: .reverse) private var stories: [Story]
    @Query(sort: \PhotoItem.createdAt, order: .reverse) private var photos: [PhotoItem]
    @Query(sort: \DocumentItem.createdAt, order: .reverse) private var documents: [DocumentItem]
    @Query private var conditions: [Condition]
    @EnvironmentObject private var sync: SyncEngine
    @State private var editing = false
    @State private var addingStory = false
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var importedPhotos: [PhotoData] = []
    @StateObject private var player = AudioPlayer()
    @Query(sort: \SuggestionItem.createdAt, order: .reverse) private var suggestions: [SuggestionItem]

    private var person: Person? { people.first { $0.id == personID } }
    private var myStories: [Story] { stories.filter { $0.personIDs.contains(personID) } }
    private var myPhotos: [PhotoItem] { photos.filter { $0.personIDs.contains(personID) } }
    private var myDocs: [DocumentItem] { documents.filter { $0.personIDs.contains(personID) } }
    private var myConditions: [Condition] { conditions.filter { $0.personID == personID } }

    var body: some View {
        if let person {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header(person)
                    NavigationLink {
                        PersonFamilyView(personID: personID)
                    } label: {
                        HStack {
                            Text("\(person.givenName)'s family")
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Palette.muted)
                        }
                        .font(.body.weight(.semibold)).foregroundStyle(Palette.ink)
                        .frame(minHeight: 44)
                    }
                    if !person.notes.isEmpty { Text(person.notes).foregroundStyle(Palette.ink) }
                    pendingCards(.stories)
                    if myStories.isEmpty && pending(in: .stories).isEmpty {
                        EmptyStateView(symbol: "text.bubble", title: "No stories yet",
                                       message: app.canEdit ? "Record a story about \(person.givenName)."
                                                            : "Stories your family saves show here.")
                    }
                    ForEach(myStories) { s in StoryRow(story: s, player: player) }
                    if app.canEdit {
                        PhotosPicker(selection: $pickerItems, maxSelectionCount: 20, matching: .images) {
                            Text("Add photos of \(person.givenName)")
                                .font(.subheadline).foregroundStyle(Palette.mulberryInk)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                    }
                    if !myPhotos.isEmpty || !pending(in: .photos).isEmpty {
                        NavigationLink {
                            PersonPhotosView(personID: personID)
                        } label: {
                            Text(myPhotos.isEmpty ? "Photos waiting" : "Photos of \(person.givenName)")
                                .font(.subheadline).foregroundStyle(Palette.mulberryInk)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                    }
                    if !myDocs.isEmpty {
                        NavigationLink {
                            PersonPapersView(personID: personID)
                        } label: {
                            Text("Papers about \(person.givenName)")
                                .font(.subheadline).foregroundStyle(Palette.mulberryInk)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                    }
                    if !myConditions.isEmpty {
                        NavigationLink {
                            PersonHealthView(personID: personID)
                        } label: {
                            Text("Health notes about \(person.givenName)")
                                .font(.subheadline).foregroundStyle(Palette.mulberryInk)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                    }
                }
                .padding(20)
            }
            .screenBackground()
            .navigationTitle(person.givenName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if app.canEdit {
                    ToolbarItem(placement: .primaryAction) { Button("Edit details") { editing = true } }
                }
            }
            .sheet(isPresented: $editing) { NavigationStack { PersonEditor(original: person.data) } }
            .task { sync.reconcileOutgoingSuggestions() }
            .sheet(isPresented: $addingStory) { NavigationStack { StoryEditor(about: [personID]) } }
            .sheet(isPresented: Binding(get: { !importedPhotos.isEmpty }, set: { if !$0 { importedPhotos = [] } })) {
                NavigationStack { PhotoEditor(queue: importedPhotos, isNew: true) }
            }
            .onChange(of: pickerItems) { _, items in
                guard !items.isEmpty else { return }
                Task {
                    var drafts: [PhotoData] = []
                    for item in items {
                        guard let data = try? await item.loadTransferable(type: Data.self),
                              let id = try? AttachmentStore.shared.save(MemoriesView.normalized(data)) else { continue }
                        drafts.append(PhotoData(attachmentID: id, personIDs: [personID]))
                    }
                    pickerItems = []
                    importedPhotos = drafts
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if app.canEdit {
                    Button { addingStory = true } label: { Label("Record a story about \(person.givenName)", systemImage: "mic.fill") }
                        .buttonStyle(PrimaryButtonStyle())
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .background(.bar)
                }
            }
            .onDisappear { player.stop() }
        } else {
            EmptyStateView(symbol: "person.crop.circle.badge.questionmark", title: "Not found", message: "This person was removed.")
        }
    }

    private func header(_ p: Person) -> some View {
        HStack(alignment: .top, spacing: 14) {
            InitialBadge(person: p.data, size: 72)
            VStack(alignment: .leading, spacing: 4) {
                Text(p.fullName).font(Typeface.serif(28, relativeTo: .title)).foregroundStyle(Palette.plumNoir)
                Text([p.lifespan, p.birthPlace].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(Palette.muted)
                HStack {
                    SideTag(side: p.side)
                    if let born = PersonNames.bornAs(p.data) { Tag(text: "Born \(born)") }
                    if p.isPrivate { Tag(text: "Only you", kind: .plum) }
                }
                // A line of its own, so several names wrap at large text sizes instead of clipping (change 45).
                let others = PersonNames.otherNames(p.data)
                if !others.isEmpty {
                    Text("Also \(others.joined(separator: ", "))").font(.subheadline).foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !p.sourceName.isEmpty { Text("Added by \(p.sourceName)").font(.caption).foregroundStyle(Palette.muted) }
            }
        }
    }

    /// Suggestions this relative sent about this person that are not in the record on this phone yet.
    private func pending(in place: SuggestionPeople.Place) -> [SuggestionItem] {
        guard app.role == .contributor else { return [] }
        return suggestions.filter { item in
            guard !item.isIncoming, item.status != .approved, item.status != .declined,
                  let payload = item.payload, SuggestionPeople.place(payload) == place,
                  SuggestionPeople.ids(in: payload).contains(personID) else { return false }
            return !alreadyShown(payload)
        }
    }

    @ViewBuilder private func pendingCards(_ place: SuggestionPeople.Place) -> some View {
        ForEach(pending(in: place)) { PendingSuggestionCard(item: $0, phrase: app.approverPhrase) }
    }

    /// A new story, photo, paper or health entry is on the page once the shared record has it, so the waiting card goes.
    private func alreadyShown(_ payload: RecordPayload) -> Bool {
        switch payload {
        case .story(let d): return stories.contains { $0.id == d.id }
        case .photo(let d): return photos.contains { $0.id == d.id }
        default: return false
        }
    }
}

/// Papers tagged to one person, reached from their page.
struct PersonPapersView: View {
    let personID: UUID
    @Query(sort: \DocumentItem.createdAt, order: .reverse) private var documents: [DocumentItem]
    @Query private var people: [Person]

    private var mine: [DocumentItem] { documents.filter { $0.personIDs.contains(personID) } }
    private var name: String { people.first { $0.id == personID }?.givenName ?? "them" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if mine.isEmpty {
                    EmptyStateView(symbol: "doc", title: "No papers yet", message: "Papers your family saves show here.")
                }
                ForEach(mine) { DocumentRow(document: $0) }
            }
            .padding(20)
        }
        .screenBackground()
        .navigationTitle("Papers about \(name)")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Health notes for one person, reached from their page.
struct PersonHealthView: View {
    let personID: UUID
    @Query private var conditions: [Condition]
    @Query private var people: [Person]

    private var mine: [Condition] { conditions.filter { $0.personID == personID } }
    private var name: String { people.first { $0.id == personID }?.givenName ?? "them" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if mine.isEmpty {
                    EmptyStateView(symbol: "heart.text.square", title: "No health notes yet",
                                   message: "Health notes your family saves show here.")
                }
                ForEach(mine) { ConditionRow(condition: $0) }
            }
            .padding(20)
        }
        .screenBackground()
        .navigationTitle("Health notes about \(name)")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Adding people, inviting, and family links. One step away from the person's stories.
struct PersonFamilyView: View {
    @EnvironmentObject private var app: AppState
    let personID: UUID
    @Query private var people: [Person]
    @Query private var members: [MemberProfile]
    @State private var inviting = false
    @State private var addingRelative: AddRelation?

    private var person: Person? { people.first { $0.id == personID } }

    var body: some View {
        if let person {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if canInvite(person) {
                        Button("Invite \(person.givenName) to the family", systemImage: "person.badge.plus") { inviting = true }
                            .buttonStyle(SecondaryButtonStyle())
                    }
                    if app.canEdit {
                        AddRelativesBar { addingRelative = $0 }
                    }
                    RelationshipsSection(person: person.data)
                }
                .padding(20)
            }
            .screenBackground()
            .navigationTitle("\(person.givenName)'s family")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $inviting) { NavigationStack { InviteSetupView(personID: personID) } }
            .sheet(item: $addingRelative) { r in NavigationStack { QuickAddSheet(anchor: person.data, relation: r) } }
        }
    }

    private func canInvite(_ p: Person) -> Bool {
        app.isKeeper && p.isLiving && p.id != app.keeperPersonID && !members.contains { $0.personID == p.id }
    }
}

/// Photos of one person, reached from their page when there is something to see.
struct PersonPhotosView: View {
    let personID: UUID
    @Query(sort: \PhotoItem.createdAt, order: .reverse) private var photos: [PhotoItem]
    @Query private var people: [Person]
    @State private var openPhoto: PhotoItem?
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var importedPhotos: [PhotoData] = []
    @EnvironmentObject private var app: AppState

    private var mine: [PhotoItem] { photos.filter { $0.personIDs.contains(personID) } }
    private var name: String { people.first { $0.id == personID }?.givenName ?? "them" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if app.canEdit {
                    PhotosPicker(selection: $pickerItems, maxSelectionCount: 20, matching: .images) {
                        Text("Add photos of \(name)").frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
                    ForEach(mine) { p in
                        Button { openPhoto = p } label: {
                            SealedImage(attachmentID: p.attachmentID).frame(height: 100).clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(p.caption.isEmpty ? "Photo" : p.caption)
                    }
                }
            }
            .padding(20)
        }
        .screenBackground()
        .navigationTitle("Photos of \(name)")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $openPhoto) { p in NavigationStack { PhotoEditor(queue: [p.data], isNew: false) } }
        .sheet(isPresented: Binding(get: { !importedPhotos.isEmpty }, set: { if !$0 { importedPhotos = [] } })) {
            NavigationStack { PhotoEditor(queue: importedPhotos, isNew: true) }
        }
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            Task {
                var drafts: [PhotoData] = []
                for item in items {
                    guard let data = try? await item.loadTransferable(type: Data.self),
                          let id = try? AttachmentStore.shared.save(MemoriesView.normalized(data)) else { continue }
                    drafts.append(PhotoData(attachmentID: id, personIDs: [personID]))
                }
                pickerItems = []
                importedPhotos = drafts
            }
        }
    }
}
