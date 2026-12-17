import PhotosUI
import SwiftData
import SwiftUI

/// Screen 3: a person's profile with their stories, photos, documents and health.
struct PersonView: View {
    @EnvironmentObject private var app: AppState
    let personID: UUID
    @Query private var people: [Person]
    @Query private var relationships: [Relationship]
    @Query(sort: \Story.createdAt, order: .reverse) private var stories: [Story]
    @Query(sort: \PhotoItem.createdAt, order: .reverse) private var photos: [PhotoItem]
    @Query private var documents: [DocumentItem]
    @Query private var conditions: [Condition]
    @Query private var members: [MemberProfile]
    @EnvironmentObject private var sync: SyncEngine
    @State private var inviting = false
    @State private var editing = false
    @State private var addingStory = false
    @State private var addingCondition = false
    @State private var section: Part = .stories
    @State private var addingRelative: AddRelation?
    @StateObject private var player = AudioPlayer()
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var importedPhotos: [PhotoData] = []
    @State private var openPhoto: PhotoItem?

    enum Part: String, CaseIterable { case stories = "Stories", photos = "Photos", documents = "Papers", health = "Health" }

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
                    if canInvite(person) {
                        // Invite starts from the person: their name and family line are already chosen.
                        Button("Invite \(person.givenName) to the family", systemImage: "person.badge.plus") { inviting = true }
                            .buttonStyle(SecondaryButtonStyle())
                    }
                    if app.canEdit {
                        AddRelativesBar { addingRelative = $0 }
                    }
                    if !person.notes.isEmpty { Text(person.notes).foregroundStyle(Palette.ink).cardStyle() }
                    RelationshipsSection(person: person.data)
                    Picker("Section", selection: $section) {
                        Text("Stories \(myStories.count)").tag(Part.stories)
                        Text("Photos \(myPhotos.count)").tag(Part.photos)
                        Text("Papers \(myDocs.count)").tag(Part.documents)
                        Text("Health").tag(Part.health)
                    }
                    .pickerStyle(.segmented)
                .sensoryFeedback(.selection, trigger: section)
                    content
                    AudienceLabel(scope: app.store.policy.scope(of: person.data))
                }
                .padding(20)
            }
            .screenBackground()
            .navigationTitle(person.givenName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if app.canEdit {
                    ToolbarItem(placement: .primaryAction) { Button("Edit") { editing = true } }
                }
            }
            .sheet(isPresented: $editing) { NavigationStack { PersonEditor(original: person.data) } }
            .sheet(isPresented: $inviting) {
                // Same rule as the tree's Invite: straight to the code once sharing is set up and the recovery code is saved;
                // otherwise Family sharing walks through those steps first.
                if SyncEngine.isAvailable, app.link != nil, app.recoveryCodeSaved, !sync.needsReclaim() {
                    NavigationStack { InviteView(personID: personID) }
                } else {
                    NavigationStack {
                        MembersView()
                            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { inviting = false } } }
                    }
                }
            }
            .sheet(item: $addingRelative) { r in NavigationStack { QuickAddSheet(anchor: person.data, relation: r) } }
            .sheet(isPresented: $addingStory) { NavigationStack { StoryEditor(about: [personID]) } }
            .sheet(isPresented: $addingCondition) { NavigationStack { ConditionEditor(original: nil, personID: personID) } }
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
                        // Photos added from a profile are already tagged with that person.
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

    /// The keeper can invite a living relative who isn't a member yet (not themselves).
    private func canInvite(_ p: Person) -> Bool {
        app.isKeeper && p.isLiving && p.id != app.keeperPersonID && !members.contains { $0.personID == p.id }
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

    @ViewBuilder private var content: some View {
        switch section {
        case .stories:
            if myStories.isEmpty { EmptyStateView(symbol: "text.bubble", title: "No stories yet", message: "Record a voice memory or write one down.") }
            ForEach(myStories) { s in StoryRow(story: s, player: player) }
        case .photos:
            if app.canEdit {
                PhotosPicker(selection: $pickerItems, maxSelectionCount: 20, matching: .images) {
                    Label("Add photos of \(person?.givenName ?? "them")", systemImage: "photo.badge.plus")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(SecondaryButtonStyle())
            }
            if myPhotos.isEmpty { EmptyStateView(symbol: "photo.on.rectangle", title: "No photos yet", message: "Photos you add here are tagged with them.") }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
                ForEach(myPhotos) { p in
                    Button { openPhoto = p } label: {
                        SealedImage(attachmentID: p.attachmentID).frame(height: 100).clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(p.caption.isEmpty ? "Photo" : p.caption)
                }
            }
        case .documents:
            if myDocs.isEmpty { EmptyStateView(symbol: "doc", title: "No documents yet", message: "Papers scanned in the Vault and tagged with them show here.") }
            ForEach(myDocs) { d in DocumentRow(document: d) }
        case .health:
            if myConditions.isEmpty {
                EmptyStateView(symbol: "heart.text.square", title: "No health entries", message: "Add what you know, even if it's uncertain.",
                               actionTitle: app.canEdit ? "Add a health entry" : nil, actionSymbol: "plus") { addingCondition = true }
            } else if app.canEdit {
                Button("Add a health entry", systemImage: "plus") { addingCondition = true }
                    .buttonStyle(SecondaryButtonStyle())
            }
            ForEach(myConditions) { c in ConditionRow(condition: c) }
        }
    }
}
