import SwiftUI

/// First invitation: turn on sharing, save the recovery code, then invite. Each step says where you are.
/// Saving the code can be put off, and the invitation is still there afterwards.
struct InviteSetupView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var sync: SyncEngine
    @Environment(\.dismiss) private var dismiss
    var personID: UUID? = nil
    @State private var guided = false
    @State private var skippedRecovery = false
    @State private var confirmSkip = false
    @State private var started = false

    private enum Phase { case unavailable, sharing, reclaim, recovery, invite }

    private var phase: Phase {
        if !SyncEngine.isAvailable { return .unavailable }
        if sync.needsReclaim() { return .reclaim }
        if app.link == nil { return .sharing }
        if !app.recoveryCodeSaved && !skippedRecovery { return .recovery }
        return .invite
    }

    var body: some View {
        Group {
            switch phase {
            case .unavailable: unavailable
            case .sharing: sharing
            case .reclaim: reclaim
            case .recovery: recovery
            case .invite:
                InviteView(personID: personID, stepLabel: guided ? "Step 3 of 3" : nil, remindRecovery: skippedRecovery)
            }
        }
        .onAppear {
            guard !started else { return }
            started = true
            guided = !SyncEngine.isAvailable || app.link == nil || sync.needsReclaim() || !app.recoveryCodeSaved
        }
    }

    private var unavailable: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Family sharing isn't available in this version")
                .font(Typeface.serif(28, relativeTo: .title)).foregroundStyle(Palette.plumNoir)
            Text("Everything stays on this iPhone for now. You can invite someone when sharing is available.")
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
            stepHeading("Step 1 of 3", "Turn on family sharing")
            Text("This lets the relatives you invite see the family record. It is locked on this iPhone first. The service that carries it between iPhones can't read names, stories, photos or health details.")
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
            stepHeading("Step 1 of 3", "Share from this iPhone")
            Text("This iPhone was restored from a backup. To invite someone, it needs to be the iPhone that shares the family. Your old iPhone will stop sharing. Use this only if you no longer use that iPhone.")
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

    private var recovery: some View {
        RecoveryCodeView(code: app.vault?.recoveryCode ?? "", stepLabel: "Step 2 of 3") {
            app.recoveryCodeSaved = true
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .topBarTrailing) { Button("Not now") { confirmSkip = true } }
        }
        .confirmationDialog("Save the code later?", isPresented: $confirmSkip, titleVisibility: .visible) {
            Button("Continue to the invitation") { skippedRecovery = true }
            Button("Go back and save it", role: .cancel) {}
        } message: {
            Text("The invitation is still next. You can save the code afterwards from Settings, under Keep it safe. Without that code, a new iPhone can't open this family record.")
        }
    }

    private func stepHeading(_ step: String, _ title: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(step).font(.footnote.weight(.semibold)).foregroundStyle(Palette.muted)
            Text(title).font(Typeface.serif(28, relativeTo: .title)).foregroundStyle(Palette.plumNoir)
        }
        .accessibilityElement(children: .combine)
    }
}
