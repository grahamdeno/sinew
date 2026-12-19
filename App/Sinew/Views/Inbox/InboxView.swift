import SwiftData
import SwiftUI

/// Screen 9: the approval inbox. On the keeper's phone, suggestions to approve; on a relative's, what they sent.
struct InboxView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var sync: SyncEngine
    @Query(sort: \SuggestionItem.createdAt, order: .reverse) private var items: [SuggestionItem]
    @State private var approvingAll = false
    /// A decline waits a few seconds with Undo before it is sent; only one at a time.
    @State private var pendingDecline: SuggestionItem?
    @State private var batchApproved = 0

    private var waiting: [SuggestionItem] {
        items.filter { $0.isIncoming && $0.status == .waiting && $0.suggestionID != pendingDecline?.suggestionID }
    }
    private var sent: [SuggestionItem] { items.filter { !$0.isIncoming } }

    /// New records from one relative (by their member ID, never by name). Removals, changes to existing records and
    /// kinds the keeper never takes from suggestions are left for one-at-a-time review.
    private func additions(from member: String) -> [SuggestionItem] {
        waiting.filter { item in
            guard item.authorMemberID == member, let p = item.payload, !p.isDeletion,
                  ![RecordType.member, .settings, .line].contains(p.type) else { return false }
            return sync.existing(for: p) == nil
        }
    }

    /// Relatives with two or more additions waiting, in the order their newest suggestion arrived.
    private var batchAuthors: [String] {
        var seen: [String] = []
        for item in waiting where !seen.contains(item.authorMemberID) && additions(from: item.authorMemberID).count > 1 {
            seen.append(item.authorMemberID)
        }
        return seen
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ScreenTitle(text: app.isKeeper ? "Inbox" : "Waiting")
                if app.isKeeper {
                    Text("Nothing joins the family record until you approve it.").font(.subheadline).foregroundStyle(Palette.muted)
                    if app.link == nil {
                        SharingIntroCard()
                    } else if waiting.isEmpty {
                        EmptyStateView(symbol: "tray", title: "All caught up", message: "Suggestions from relatives appear here.")
                    }
                    // One decision for a batch from one relative; removals still need their own approval.
                    ForEach(batchAuthors, id: \.self) { member in
                        let batch = additions(from: member)
                        Button("Approve all \(batch.count) new from \(batch.first?.authorName ?? "this relative")", systemImage: "checkmark.circle") {
                            approvingAll = true
                            Task {
                                var approved = 0
                                for item in batch where item.status == .waiting { if await sync.approve(item) == nil { approved += 1 } }
                                approvingAll = false
                                if approved > 0 { batchApproved += 1 }
                            }
                        }
                        .buttonStyle(GoldButtonStyle())
                        .disabled(sync.isSyncing || approvingAll)
                    }
                    ForEach(waiting) { item in
                        SuggestionCard(item: item, onDecline: { decline(item) }, onApproved: { batchApproved += 1 })
                    }
                } else {
                    Text("What you've suggested. \(app.approverPhrase == "the person who invited you" ? "The person who invited you" : app.approverPhrase) approves each one before it joins the record.")
                        .font(.subheadline).foregroundStyle(Palette.muted)
                    if sent.isEmpty { EmptyStateView(symbol: "paperplane", title: "Nothing waiting", message: app.canEdit ? "A story or photo you suggest shows here until it's added." : "Nothing is waiting.") }
                    ForEach(sent) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack { Tag(text: item.payload?.kindLabel ?? "Item", kind: .plum); Spacer(); Text(item.createdAt, style: .relative).font(.caption).foregroundStyle(Palette.muted) }
                            Text(item.payload?.summary ?? "").font(.headline).foregroundStyle(Palette.ink)
                            Text(item.status == .approved ? "Added" : "\(app.approverPhrase.capitalizedFirst) hasn't added this yet")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(item.status == .approved ? Palette.sageInk : Palette.goldInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .cardStyle()
                    }
                    if !sent.isEmpty {
                        Text("\(app.approverPhrase.capitalizedFirst) hasn't added this yet.")
                            .font(.footnote).foregroundStyle(Palette.muted)
                    }
                }
                if let e = sync.lastError { Text(e).font(.footnote).foregroundStyle(Palette.error) }
            }
            .padding(20)
        }
        .screenBackground()
        .refreshable { await app.refreshSharing() }
        .task { if !app.isKeeper { sync.reconcileOutgoingSuggestions() } }
        .sensoryFeedback(.success, trigger: batchApproved)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let item = pendingDecline {
                UndoBar(text: "Declined \(item.authorName)'s \(item.payload?.kindLabel.lowercased() ?? "suggestion")") {
                    pendingDecline = nil
                }
                .padding(.horizontal, Space.l).padding(.vertical, Space.s)
                .task(id: item.suggestionID) {
                    guard !UndoBar.needsMoreTime else { return } // sent when they leave the Inbox
                    try? await Task.sleep(for: .seconds(5))
                    guard !Task.isCancelled, pendingDecline?.suggestionID == item.suggestionID else { return }
                    finishDecline()
                }
            }
        }
        // Leaving the Inbox sends a decline that is still waiting.
        .onDisappear { finishDecline() }
    }

    private func decline(_ item: SuggestionItem) {
        finishDecline()
        pendingDecline = item
    }

    private func finishDecline() {
        guard let item = pendingDecline else { return }
        pendingDecline = nil
        Task { if let failure = await sync.decline(item) { app.errorBanner = failure } }
    }
}

struct SharingIntroCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Invite your family").font(Typeface.serif(20, relativeTo: .title3)).foregroundStyle(Palette.plumNoir)
            Text("Relatives can add what they know. You approve each addition before it joins the record.")
                .font(.subheadline).foregroundStyle(Palette.ink)
            NavigationLink { MembersView() } label: { Text("Set up family sharing") }
                .buttonStyle(PrimaryButtonStyle())
        }
        .cardStyle()
    }
}

struct SuggestionCard: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var sync: SyncEngine
    let item: SuggestionItem
    var onDecline: (() -> Void)? = nil
    @State private var editing = false
    /// Called after a successful approval; the Inbox plays the haptic, since this card leaves the list.
    var onApproved: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(item.authorName).font(.headline).foregroundStyle(Palette.ink)
                Spacer()
                Text(item.createdAt, style: .relative).font(.caption).foregroundStyle(Palette.muted)
            }
            if let p = item.payload {
                // What the suggestion changes, against what this phone holds now (CR-08).
                let old = sync.existing(for: p)
                let verb = p.isDeletion ? "Remove " : old == nil ? "New " : "Change "
                // Which family line it joins, in words, so approving is one informed tap.
                let scope = app.store.policy.scope(for: SuggestionMerge.merge(p, over: old))
                let line = app.lines.first { $0.id.rawValue == scope.rawValue }
                HStack {
                    Tag(text: verb + (old ?? p).kindLabel.lowercased(), kind: .gold)
                    if let line, !p.isDeletion { Tag(text: line.name, kind: .line(line.colorIndex)) }
                    Spacer()
                }
                Text(p.isDeletion ? (old?.summary ?? "An item that's already gone") : p.summary)
                    .font(Typeface.serif(20, relativeTo: .title3)).foregroundStyle(Palette.ink)
                if p.isDeletion, case .person? = old {
                    Text("Approving also removes their links and health entries.").font(.caption).foregroundStyle(Palette.error)
                } else if let old, !p.isDeletion, old.summary != p.summary {
                    Text("Was: \(old.summary)").font(.caption).foregroundStyle(Palette.muted)
                }
                if !p.isDeletion {
                    detail(p)
                    AudienceLabel(scope: scope)
                }
            }
            if !item.note.isEmpty { Text("“\(item.note)”").font(.subheadline).italic().foregroundStyle(Palette.muted) }
            Button("Approve") { Task { if await sync.approve(item) == nil { onApproved?() } } }
                .buttonStyle(GoldButtonStyle())
                .disabled(sync.isSyncing)
            Button("Decline") {
                if let onDecline { onDecline() } else { Task { await sync.decline(item) } }
            }
            .font(.subheadline).foregroundStyle(Palette.muted)
            .frame(minHeight: 44)
            .disabled(sync.isSyncing)
            if let payload = item.payload, !payload.isDeletion {
                NavigationLink("Details") { SuggestionEditView(item: item, payload: payload) }
                    .font(.subheadline)
            }
        }
        .cardStyle()
        .sheet(isPresented: $editing) {
            if let p = item.payload { NavigationStack { SuggestionEditView(item: item, payload: p) } }
        }
    }

    @ViewBuilder private func detail(_ p: RecordPayload) -> some View {
        switch p {
        case .story(let d):
            if !d.body.isEmpty { Text("“\(d.body)”").font(.subheadline).italic().lineLimit(4).foregroundStyle(Palette.ink) }
            if d.audioID != nil { Text("Voice story, \(Int(d.durationSeconds / 60)) min").font(.caption).foregroundStyle(Palette.muted) }
        case .person(let d):
            Text([d.birthYear.map { "Born \($0)" }, d.birthPlace.isEmpty ? nil : d.birthPlace].compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(Palette.muted)
        case .condition(let d):
            Text([d.category.label, d.ageAtOnset.map { "age \($0)" }, d.confidence.label].compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(Palette.muted)
        default:
            EmptyView()
        }
    }
}

/// The keeper edits a suggestion before approving it.
struct SuggestionEditView: View {
    @EnvironmentObject private var sync: SyncEngine
    @Environment(\.dismiss) private var dismiss
    let item: SuggestionItem
    @State var payload: RecordPayload

    var body: some View {
        Form {
            switch payload {
            case .person(let d):
                TextField("First name", text: Binding(get: { d.givenName }, set: { var x = d; x.givenName = $0; payload = .person(x) }))
                TextField("Last name", text: Binding(get: { d.familyName }, set: { var x = d; x.familyName = $0; payload = .person(x) }))
                TextField("Notes", text: Binding(get: { d.notes }, set: { var x = d; x.notes = $0; payload = .person(x) }), axis: .vertical)
            case .story(let d):
                TextField("Title", text: Binding(get: { d.title }, set: { var x = d; x.title = $0; payload = .story(x) }))
                TextField("Story", text: Binding(get: { d.body }, set: { var x = d; x.body = $0; payload = .story(x) }), axis: .vertical)
            case .condition(let d):
                TextField("Condition", text: Binding(get: { d.name }, set: { var x = d; x.name = $0; payload = .condition(x) }))
            case .photo(let d):
                TextField("Caption", text: Binding(get: { d.caption }, set: { var x = d; x.caption = $0; payload = .photo(x) }))
            case .document(let d):
                TextField("Title", text: Binding(get: { d.title }, set: { var x = d; x.title = $0; payload = .document(x) }))
            default:
                Text("This kind of item can be approved or declined as sent.")
            }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("Edit, then approve")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Approve") { Task { await sync.approve(item, payload: payload); dismiss() } } }
        }
    }
}
