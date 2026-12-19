import SwiftUI

/// Screen 1: one question. Join a family that invited you, or start your own record.
struct WelcomeView: View {
    @State private var path: [Step] = []
    enum Step: Hashable { case create, join, restore }

    var body: some View {
        NavigationStack(path: $path) {
            VStack(alignment: .leading, spacing: 28) {
                Spacer()
                Image("BrandMark")
                    .resizable().scaledToFit().frame(width: 84, height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .accessibilityHidden(true)
                Text("Sinew").font(Typeface.serif(44, relativeTo: .largeTitle)).foregroundStyle(Palette.plumNoir)
                Text("Did someone send you an invitation?")
                    .font(Typeface.serif(28, relativeTo: .title)).foregroundStyle(Palette.ink)
                VStack(spacing: 12) {
                    Button("Yes, I have an invitation") { path.append(.join) }.buttonStyle(PrimaryButtonStyle())
                    Button("No, start my family record") { path.append(.create) }.buttonStyle(SecondaryButtonStyle())
                }
                Spacer()
                Button("Restore from a backup") { path.append(.restore) }
                    .font(.subheadline)
                    .foregroundStyle(Palette.mulberryInk)
                    .frame(minHeight: 44)
            }
            .padding(24)
            .screenBackground()
            .navigationDestination(for: Step.self) { step in
                switch step {
                case .create: CreateFamilyView()
                case .join: JoinFamilyView(prefilled: nil)
                case .restore: RestoreView()
                }
            }
        }
    }
}
