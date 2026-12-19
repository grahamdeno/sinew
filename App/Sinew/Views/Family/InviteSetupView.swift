import SwiftUI

/// First invitation: turn on sharing if it is off, then invite. The recovery code stays in Settings.
struct InviteSetupView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var sync: SyncEngine
    @Environment(\.dismiss) private var dismiss
    var personID: UUID? = nil

    private enum Phase { case unavailable, sharing, reclaim, invite }

    private var phase: Phase {
        if !SyncEngine.isAvailable { return .unavailable }
        if sync.needsReclaim() { return .reclaim }
        if app.link == nil { return .sharing }
        return .invite
    }

    var body: some View {
        switch phase {
        case .unavailable: unavailable
        case .sharing: sharing
        case .reclaim: reclaim
        case .invite: InviteView(personID: personID)
        }
    }

    private var unavailable: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Family sharing isn't available in this version")
                .font(Typeface.serif(28, relativeTo: .title)).foregroundStyle(Palette.plumNoir)
            Text("Everything stays on this iPhone for now.")
                .foregroundStyle(Palette.ink)
            Spacer()
        }
        .padding(24)
        .screenBackground()
        .navigationTitle("Invite")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
    }

    private var sharing: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Turn on family sharing")
                .font(Typeface.serif(28, relativeTo: .title)).foregroundStyle(Palette.plumNoir)
            Text("Then the relatives you invite can see the family record. It stays private to your family.")
                .foregroundStyle(Palette.ink)
            if let e = sync.lastError { Text(e).foregroundStyle(Palette.error) }
            Spacer()
            Button(sync.isSyncing ? "Starting…" : "Turn on family sharing") { Task { await sync.createFamily() } }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(sync.isSyncing)
        }
        .padding(24)
        .screenBackground()
        .navigationTitle("Invite")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
    }

    private var reclaim: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Share from this iPhone")
                .font(Typeface.serif(28, relativeTo: .title)).foregroundStyle(Palette.plumNoir)
            Text("This iPhone was restored from a backup. To invite someone, sharing has to come from this iPhone. Your old iPhone will stop sharing.")
                .foregroundStyle(Palette.ink)
            if let e = sync.lastError { Text(e).foregroundStyle(Palette.error) }
            Spacer()
            Button(sync.isSyncing ? "Starting…" : "Share from this iPhone") { Task { await sync.reclaimKeeper() } }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(sync.isSyncing)
        }
        .padding(24)
        .screenBackground()
        .navigationTitle("Invite")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
    }
}
