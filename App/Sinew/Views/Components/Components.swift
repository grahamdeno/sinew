import AVFoundation
import CoreImage.CIFilterBuiltins
import SwiftData
import SwiftUI

/// The side tag shown on people and items: always a word, never color alone.
struct SideTag: View {
    @EnvironmentObject private var app: AppState
    let side: Side
    var body: some View {
        if side.isLine {
            Tag(text: Self.shortName(app.lineName(side)), kind: .line(app.lineColor(side) ?? 0))
        }
    }
    static func shortName(_ s: String) -> String { s.replacingOccurrences(of: " side", with: "") }
}

/// "Who can see this", from the scope rules.
struct AudienceLabel: View {
    @EnvironmentObject private var app: AppState
    let scope: Scope
    /// Shown under the label when an item is private because it spans family lines (protocol 1.2, item 3).
    var reason: String? = nil
    var body: some View {
        let text = ScopePolicy.audience(scope, lines: app.lines)
        VStack(alignment: .leading, spacing: 2) {
            Label(text, systemImage: scope == .private ? "lock.fill" : "person.2.fill")
                .font(.caption)
                .foregroundStyle(Palette.muted)
            if let reason { Text(reason).font(.caption2).foregroundStyle(Palette.muted) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Who can see this: \(text). \(reason ?? "")")
    }
}

/// An empty screen or section: what goes here, and (where there is one) the button that fills it.
struct EmptyStateView: View {
    let symbol: String
    let title: String
    let message: String
    var actionTitle: String? = nil
    var actionSymbol: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: Space.m) {
            Image(systemName: symbol).font(.system(size: 36)).foregroundStyle(Palette.orchidMist)
                .accessibilityHidden(true)
            Text(title).font(TypeRamp.heading).foregroundStyle(Palette.plumNoir)
                .multilineTextAlignment(.center)
            Text(message).font(.subheadline).foregroundStyle(Palette.muted).multilineTextAlignment(.center)
            if let actionTitle, let action {
                Button(action: action) {
                    if let actionSymbol { Label(actionTitle, systemImage: actionSymbol) } else { Text(actionTitle) }
                }
                .buttonStyle(PrimaryButtonStyle())
                .padding(.top, Space.s)
            }
        }
        .padding(Space.xxl)
        .frame(maxWidth: .infinity)
    }
}

/// A circle with a person's initial, tinted by side.
struct InitialBadge: View {
    @EnvironmentObject private var app: AppState
    let person: PersonData
    var size: CGFloat = 44
    var body: some View {
        let colors: (ink: Color, tint: Color) = app.lineColor(person.side).map { Palette.line($0) }
            ?? (ink: Palette.plumNoir, tint: Palette.plumTint)
        Text(String(person.givenName.prefix(1)).uppercased())
            .font(Typeface.serif(size * 0.45, relativeTo: .headline))
            .foregroundStyle(colors.ink)
            .frame(width: size, height: size)
            .background(colors.tint, in: Circle())
            .accessibilityHidden(true)
    }
}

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

    static func make(_ text: String, correction: String = "M") -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = correction
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// Camera QR scanner for invitations and the recovery sheet.
struct QRScannerView: UIViewControllerRepresentable {
    let onCode: (String) -> Void
    /// The camera is off or was refused. The screen that presents this scanner should explain how to allow it.
    var onUnavailable: (() -> Void)? = nil

    func makeUIViewController(context: Context) -> ScannerController {
        let c = ScannerController()
        c.onCode = onCode
        c.onUnavailable = onUnavailable
        return c
    }
    func updateUIViewController(_ controller: ScannerController, context: Context) {}

    final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var onCode: ((String) -> Void)?
        var onUnavailable: (() -> Void)?
        private let session = AVCaptureSession()
        private var delivered = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            let allowed = AVCaptureDevice.authorizationStatus(for: .video)
            guard allowed != .denied, allowed != .restricted,
                  let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input) else {
                DispatchQueue.main.async { [weak self] in self?.onUnavailable?() }
                return
            }
            session.addInput(input)
            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else {
                DispatchQueue.main.async { [weak self] in self?.onUnavailable?() }
                return
            }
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
    /// Called when the sheet closes: true if the item was saved or sent somewhere.
    var onComplete: ((Bool) -> Void)? = nil
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let c = UIActivityViewController(activityItems: items, applicationActivities: nil)
        // Copying isn't keeping a copy anywhere, so it doesn't count as saved or sent.
        c.completionWithItemsHandler = { type, completed, _, _ in onComplete?(completed && type != .copyToPasteboard) }
        return c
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
                    SideTag(side: p.side)
                    Spacer()
                    if selection.contains(p.id) { Image(systemName: "checkmark").foregroundStyle(Palette.mulberryInk) }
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

/// A short note after a save or a sharing event, shown near the bottom of the screen. Errors use the error color
/// and an icon, so they never look like a confirmation.
struct BannerView: View {
    let text: String
    var isError = false
    var body: some View {
        HStack(spacing: Space.s) {
            if isError { Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true) }
            Text(text)
        }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 18).padding(.vertical, 12)
            .background(isError ? Palette.errorSurface : Palette.brandSurface,
                        in: RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
            .padding(.horizontal, 20)
            .accessibilityAddTraits(.isStaticText)
    }
}

/// "Done. Undo" for a few seconds, inside the screen where it happened (the banner layer never takes a touch).
/// Used in place of an "Are you sure?" question for steps that can be put back.
struct UndoBar: View {
    let text: String
    let onUndo: () -> Void

    /// People using VoiceOver or Switch Control need longer than a few seconds to reach Undo.
    static var needsMoreTime: Bool { UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning }

    var body: some View {
        HStack(spacing: Space.m) {
            Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Undo", action: onUndo)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Palette.antiqueGold)
                .frame(minWidth: 64, minHeight: 44)
        }
        .padding(.leading, Space.l).padding(.trailing, Space.s)
        .background(Palette.brandSurface, in: RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
        .accessibilityElement(children: .contain)
        .onAppear { AccessibilityNotification.Announcement("\(text). Undo available.").post() }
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
                        HStack(spacing: 4) {
                            Image(systemName: "gearshape")
                            Text("Settings")
                        }
                        .font(.body)
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Settings")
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

/// One choice among a few, shown as a pill. The chosen one is filled and carries a check, so color isn't the only sign.
struct ChoiceChip: View {
    let text: String
    let isOn: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.xs) {
                if isOn { Image(systemName: "checkmark").font(.caption.weight(.bold)).accessibilityHidden(true) }
                Text(text)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(isOn ? Color.white : Palette.ink)
            .padding(.horizontal, Space.m)
            .frame(minHeight: 44)
            .background(isOn ? Palette.mulberry : Palette.plumTint, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Lays children out left to right, wrapping onto new lines, so chips never clip at large text sizes.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0 && x + size.width > width { y += rowHeight + spacing; x = 0; rowHeight = 0 }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: proposal.width ?? widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            if x > bounds.minX && x + size.width > bounds.maxX { y += rowHeight + spacing; x = bounds.minX; rowHeight = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// Test-only screens (the sharing ID that locks the test server) show in TestFlight and Xcode builds, never in the
/// App Store release.
enum BuildInfo {
    static let isTestBuild: Bool = {
        #if DEBUG
        return true
        #else
        return Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"
        #endif
    }()
}

/// Side by side normally; stacked at accessibility text sizes, so fields and labels never squeeze or clip.
struct AdaptiveRow<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder let content: () -> Content
    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s))
                                                  : AnyLayout(HStackLayout(spacing: Space.s))
        layout { content() }
    }
}
