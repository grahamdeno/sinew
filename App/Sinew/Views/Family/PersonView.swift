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
    @State private var editing = false
    @State private var addingStory = false
    @State private var addingCondition = false
    @State private var section: Part = .stories
    @State private var addingRelative: AddRelation?
    @StateObject private var player = AudioPlayer()

    enum Part: String, CaseIterable { case stories = "Stories", photos = "Photos", documents = "Docs", health = "Health" }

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
                    if app.canEdit {
                        AddRelativesBar { addingRelative = $0 }
                    }
                    if !person.notes.isEmpty { Text(person.notes).foregroundStyle(Palette.ink).cardStyle() }
                    RelationshipsSection(person: person.data)
                    Picker("Section", selection: $section) {
                        Text("Stories \(myStories.count)").tag(Part.stories)
                        Text("Photos \(myPhotos.count)").tag(Part.photos)
                        Text("Docs \(myDocs.count)").tag(Part.documents)
                        Text("Health").tag(Part.health)
                    }
                    .pickerStyle(.segmented)
                    content
                    AudienceLabel(scope: app.store.policy.scope(of: person.data), settings: app.settingsData)
                }
                .padding(20)
            }
            .screenBackground()
            .navigationTitle(person.givenName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if app.canEdit {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Button("Edit details", systemImage: "pencil") { editing = true }
                            Button("Add a story", systemImage: "text.bubble") { addingStory = true }
                            Button("Add a health entry", systemImage: "heart.text.square") { addingCondition = true }
                        } label: { Label("Edit", systemImage: "ellipsis.circle") }
                    }
                }
            }
            .sheet(isPresented: $editing) { NavigationStack { PersonEditor(original: person.data) } }
            .sheet(item: $addingRelative) { r in NavigationStack { QuickAddSheet(anchor: person.data, relation: r) } }
            .sheet(isPresented: $addingStory) { NavigationStack { StoryEditor(about: [personID]) } }
            .sheet(isPresented: $addingCondition) { NavigationStack { ConditionEditor(original: nil, personID: personID) } }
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
                    SideTag(side: p.side, settings: app.settingsData)
                    if !p.birthName.isEmpty { Tag(text: "Née \(p.birthName)") }
                    if p.isPrivate { Tag(text: "Only you", kind: .plum) }
                }
                if !p.sourceName.isEmpty { Text("Added by \(p.sourceName)").font(.caption).foregroundStyle(Palette.muted) }
                relations(p)
            }
        }
    }

    @ViewBuilder private func relations(_ p: Person) -> some View {
        let graph = FamilyGraph(people: people.map(\.data), relationships: relationships.map(\.data))
        let names: ([UUID]) -> String = { ids in ids.compactMap { id in people.first { $0.id == id }?.givenName }.joined(separator: ", ") }
        let parents = names(graph.parents(of: p.id)), children = names(graph.children(of: p.id))
        let partners = names(graph.currentPartners(of: p.id))
        let former = names(graph.partners(of: p.id).filter { graph.partnershipEnded(p.id, $0) })
        let siblings = names(graph.siblings(of: p.id))
        VStack(alignment: .leading, spacing: 2) {
            if !parents.isEmpty { Text("Parents: \(parents)") }
            if !partners.isEmpty { Text("Partner: \(partners)") }
            if !former.isEmpty { Text("Former partner: \(former)") }
            if !siblings.isEmpty { Text("Siblings: \(siblings)") }
            if !children.isEmpty { Text("Children: \(children)") }
        }
        .font(.caption).foregroundStyle(Palette.muted)
    }

    @ViewBuilder private var content: some View {
        switch section {
        case .stories:
            if myStories.isEmpty { EmptyStateView(symbol: "text.bubble", title: "No stories yet", message: "Record a voice memory or write one down.") }
            ForEach(myStories) { s in StoryRow(story: s, player: player) }
        case .photos:
            if myPhotos.isEmpty { EmptyStateView(symbol: "photo.on.rectangle", title: "No photos yet", message: "Add photos from the Memories tab.") }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
                ForEach(myPhotos) { p in
                    SealedImage(attachmentID: p.attachmentID).frame(height: 100).clipShape(RoundedRectangle(cornerRadius: 10))
                        .accessibilityLabel(p.caption.isEmpty ? "Photo" : p.caption)
                }
            }
        case .documents:
            if myDocs.isEmpty { EmptyStateView(symbol: "doc", title: "No documents yet", message: "Scan certificates and records in the Vault.") }
            ForEach(myDocs) { d in DocumentRow(document: d) }
        case .health:
            if myConditions.isEmpty { EmptyStateView(symbol: "heart.text.square", title: "No health entries", message: "Add what you know, even if it's uncertain.") }
            ForEach(myConditions) { c in ConditionRow(condition: c) }
        }
    }
}
