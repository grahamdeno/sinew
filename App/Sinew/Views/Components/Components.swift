import AVFoundation
import CoreImage.CIFilterBuiltins
import SwiftData
import SwiftUI

/// The side tag shown on people and items: always a word, never color alone.
struct SideTag: View {
    let side: Side
    let settings: SettingsData
    var body: some View {
        switch side {
        case .sideA: Tag(text: shortName(settings.sideAName), kind: .sideA)
        case .sideB: Tag(text: shortName(settings.sideBName), kind: .sideB)
        case .core: EmptyView()
        }
    }
    private func shortName(_ s: String) -> String { s.replacingOccurrences(of: " side", with: "") }
}

/// "Who can see this", from the scope rules.
struct AudienceLabel: View {
    let scope: Scope
    let settings: SettingsData
    var body: some View {
        Label(ScopePolicy.audience(scope, settings: settings), systemImage: scope == .private ? "lock.fill" : "person.2.fill")
            .font(.caption)
            .foregroundStyle(Palette.muted)
            .accessibilityLabel("Who can see this: \(ScopePolicy.audience(scope, settings: settings))")
    }
}

struct EmptyStateView: View {
    let symbol: String
    let title: String
    let message: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 36)).foregroundStyle(Palette.orchidMist)
                .accessibilityHidden(true)
            Text(title).font(Typeface.serif(22, relativeTo: .title2)).foregroundStyle(Palette.plumNoir)
            Text(message).font(.subheadline).foregroundStyle(Palette.muted).multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity)
    }
}

/// A circle with a person's initial, tinted by side.
struct InitialBadge: View {
    let person: PersonData
    var size: CGFloat = 44
    var body: some View {
        Text(String(person.givenName.prefix(1)).uppercased())
            .font(Typeface.serif(size * 0.45, relativeTo: .headline))
            .foregroundStyle(foreground)
            .frame(width: size, height: size)
            .background(background, in: Circle())
            .accessibilityHidden(true)
    }
    private var background: Color {
        switch person.side {
        case .sideA: return Palette.rosewoodTint
        case .sideB: return Palette.sageTint
        case .core: return Palette.plumTint
        }
    }
    private var foreground: Color {
        switch person.side {
        case .sideA: return Palette.rosewood
        case .sideB: return Palette.sageInk
        case .core: return Palette.plumNoir
        }
    }
}

/// Shows a sealed photo after opening it in memory.
struct SealedImage: View {
    let attachmentID: UUID
    var contentMode: ContentMode = .fill
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
            } else {
                Rectangle().fill(Palette.plumTint)
                    .overlay(Image(systemName: "photo").foregroundStyle(Palette.orchidMist))
            }
        }
        .task(id: attachmentID) {
            if let data = try? AttachmentStore.shared.load(attachmentID) { image = UIImage(data: data) }
        }
    }
}

struct QRCodeView: View {
    let text: String
    var body: some View {
        if let image = Self.make(text) {
            Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                .accessibilityLabel("Invitation code")
        }
    }

    static func make(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// Camera QR scanner for invitations.
struct QRScannerView: UIViewControllerRepresentable {
    let onCode: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerController {
        let c = ScannerController()
        c.onCode = onCode
        return c
    }
    func updateUIViewController(_ controller: ScannerController, context: Context) {}

    final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var onCode: ((String) -> Void)?
        private let session = AVCaptureSession()
        private var delivered = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input) else { return }
            session.addInput(input)
            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { return }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]
            let preview = AVCaptureVideoPreviewLayer(session: session)
            preview.videoGravity = .resizeAspectFill
            preview.frame = view.bounds
            view.layer.addSublayer(preview)
            DispatchQueue.global(qos: .userInitiated).async { [session] in session.startRunning() }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            view.layer.sublayers?.first?.frame = view.bounds
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            session.stopRunning()
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard !delivered, let code = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
            delivered = true
            onCode?(code)
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Pick people for a story, photo or document.
struct PeoplePicker: View {
    @Binding var selection: [UUID]
    @Query(sort: \Person.givenName) private var people: [Person]
    @EnvironmentObject private var app: AppState

    var body: some View {
        List(people) { p in
            Button {
                if let i = selection.firstIndex(of: p.id) { selection.remove(at: i) } else { selection.append(p.id) }
            } label: {
                HStack {
                    InitialBadge(person: p.data, size: 32)
                    Text(p.fullName).foregroundStyle(Palette.ink)
                    SideTag(side: p.side, settings: app.settingsData)
                    Spacer()
                    if selection.contains(p.id) { Image(systemName: "checkmark").foregroundStyle(Palette.mulberry) }
                }
            }
            .accessibilityAddTraits(selection.contains(p.id) ? .isSelected : [])
        }
        .navigationTitle("Who is this about?")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Names of the given people, joined for display.
struct PeopleNames: View {
    let ids: [UUID]
    @Query private var people: [Person]
    var body: some View {
        let names = ids.compactMap { id in people.first { $0.id == id }?.givenName }
        if !names.isEmpty {
            Text(names.joined(separator: ", ")).font(.caption).foregroundStyle(Palette.muted)
        }
    }
}

/// A short note after a save or a sharing event, shown near the bottom of the screen.
struct BannerView: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 18).padding(.vertical, 12)
            .background(Palette.plumNoir, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(.horizontal, 20)
            .accessibilityAddTraits(.isStaticText)
    }
}

/// The same button on every tab: Settings, family sharing, Pass it down and the recovery code, one tap away.
struct AccountButton: ViewModifier {
    @State private var open = false
    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { open = true } label: {
                        Image(systemName: "person.crop.circle").font(.title3)
                            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Settings, sharing and Pass it down")
                }
            }
            .sheet(isPresented: $open) {
                NavigationStack {
                    SettingsView()
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { open = false } } }
                }
            }
    }
}

extension View {
    func accountButton() -> some View { modifier(AccountButton()) }
}
