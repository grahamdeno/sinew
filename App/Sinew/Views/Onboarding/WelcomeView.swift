import SwiftUI

/// Screen 1: welcome. Start a family record, accept an invitation, or restore a backup.
struct WelcomeView: View {
    @State private var path: [Step] = []
    enum Step: Hashable { case create, join, restore }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Image("BrandMark")
                        .resizable().scaledToFit().frame(width: 84, height: 84)
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .accessibilityHidden(true)
                        .padding(.top, 24)
                    Text("Sinew").font(Typeface.serif(44, relativeTo: .largeTitle)).foregroundStyle(Palette.plumNoir)
                    Text("Your family's story, kept private and kept forever.")
                        .font(Typeface.serif(22, weight: .italic, relativeTo: .title3)).foregroundStyle(Palette.ink)
                    VStack(alignment: .leading, spacing: 16) {
                        point("lock.shield", "Private to your family",
                              "Only the people in the family can read it. Sinew can't, and neither can Apple.")
                        point("arrow.triangle.2.circlepath", "Shared between their iPhones",
                              "It passes locked between the family's iPhones. No ads and no tracking.")
                        point("checkmark.seal", "One person approves additions",
                              "Relatives can suggest stories and photos. The person who started the record decides what joins it.")
                    }
                    .cardStyle(padding: 18)
                    VStack(spacing: 12) {
                        Button("I have an invitation") { path.append(.join) }.buttonStyle(PrimaryButtonStyle())
                        Text("Someone texted you an invitation? Tap this, then paste the message.")
                            .font(.subheadline).foregroundStyle(Palette.ink)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                        Button("Start your family record") { path.append(.create) }.buttonStyle(SecondaryButtonStyle())
                        Text("Tap this only if you are starting the family's record on your own iPhone.")
                            .font(.subheadline).foregroundStyle(Palette.muted)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                        Button { path.append(.restore) } label: {
                            Text("Restore from a backup").font(.subheadline).foregroundStyle(Palette.mulberryInk)
                                .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                        }
                    }
                }
                .padding(24)
            }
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

    private func point(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.title3).foregroundStyle(Palette.mulberryInk).frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).foregroundStyle(Palette.ink)
                Text(text).font(.subheadline).foregroundStyle(Palette.muted)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
