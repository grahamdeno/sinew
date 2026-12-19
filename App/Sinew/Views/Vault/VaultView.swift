import PDFKit
import PhotosUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

/// Screen 6: family papers. Scans become PDFs, kept locked on this iPhone.
struct VaultView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var lock: LockManager
    @Query(sort: \DocumentItem.createdAt, order: .reverse) private var documents: [DocumentItem]
    @State private var scanning = false
    @State private var newDocument: DocumentData?
    @State private var category: DocumentCategory?
    @State private var importingFile = false
    @State private var photoItems: [PhotosPickerItem] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ScreenTitle(text: "Papers")
                Label("\(lock.lockEnabled ? "Locks with \(lock.biometryName) when you leave" : "Lock is off") · \(documents.count) papers",
                      systemImage: lock.lockEnabled ? "lock.fill" : "lock.slash")
                    .font(.subheadline).foregroundStyle(Palette.muted)
                if app.canEdit {
                    Button { scanning = true } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "doc.viewfinder").font(.title).foregroundStyle(Palette.antiqueGold)
                            VStack(alignment: .leading) {
                                Text("Scan a paper").font(.headline).foregroundStyle(.white)
                                Text("Certificates, letters, deeds. Kept private on this iPhone.").font(.caption).foregroundStyle(.white.opacity(0.85))
                            }
                            Spacer()
                        }
                        .padding(16)
                        .background(Palette.brandSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .disabled(!VNDocumentCameraViewController.isSupported)
                    HStack(spacing: 16) {
                        Button("From Files") { importingFile = true }
                        PhotosPicker(selection: $photoItems, maxSelectionCount: 20, matching: .images) {
                            Text("From Photos")
                        }
                    }
                    .font(.subheadline).foregroundStyle(Palette.mulberryInk)
                    .frame(minHeight: 44)
                }
                if !documents.isEmpty {
                SectionLabel(text: "Browse")
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    ForEach(DocumentCategory.allCases) { c in
                        let count = documents.filter { $0.category == c }.count
                        Button { category = c } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Image(systemName: c.symbol).foregroundStyle(Palette.mulberryInk)
                                Text(c.label).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink).multilineTextAlignment(.leading)
                                Text("\(count) \(count == 1 ? "paper" : "papers")").font(.caption).foregroundStyle(Palette.muted)
                            }
                            .cardStyle()
                        }
                        .buttonStyle(.plain)
                    }
                }
                }
                if !documents.isEmpty {
                    SectionLabel(text: "Recently added")
                    ForEach(documents.prefix(10)) { DocumentRow(document: $0) }
                } else if !app.canEdit {
                    EmptyStateView(symbol: "doc", title: "No papers yet", message: "Papers your family saves show here.")
                }
            }
            .padding(20)
        }
        .screenBackground()
        .navigationTitle("Papers")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $scanning) {
            DocumentScanner { pdf, pages in
                scanning = false
                if let pdf, let id = try? AttachmentStore.shared.save(pdf) {
                    newDocument = DocumentData(attachmentID: id, pageCount: pages)
                }
            }
            .ignoresSafeArea()
        }
        .sheet(item: $newDocument) { d in NavigationStack { DocumentEditor(draft: d, isNew: true) } }
        .navigationDestination(item: $category) { c in DocumentList(category: c) }
        .fileImporter(isPresented: $importingFile, allowedContentTypes: [.pdf, .image]) { result in
            guard case .success(let url) = result else { return }
            importFile(url)
        }
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            Task {
                var datas: [Data] = []
                for item in items { if let data = try? await item.loadTransferable(type: Data.self) { datas.append(data) } }
                photoItems = []
                let loaded = datas
                let made = await Task.detached(priority: .userInitiated) {
                    VaultView.pdf(from: loaded.compactMap { UIImage(data: $0).map(VaultView.downscaled) })
                }.value
                seal(made)
            }
        }
    }

    /// A PDF is kept as it is; an image becomes a one-page PDF. Either way it is sealed like a scan.
    private func importFile(_ url: URL) {
        Task {
            // Read and convert off the main thread; the result comes back here to be sealed.
            let outcome: Result<(data: Data, pages: Int), ImportProblem> = await Task.detached(priority: .userInitiated) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= VaultView.maxBytes else {
                    return .failure(.tooLarge)
                }
                guard let data = try? Data(contentsOf: url) else { return .failure(.unreadable) }
                if let pdf = PDFDocument(data: data), pdf.pageCount > 0 { return .success((data, pdf.pageCount)) }
                if let image = UIImage(data: data), let made = VaultView.pdf(from: [VaultView.downscaled(image)]) {
                    return .success(made)
                }
                return .failure(.notPDFOrPicture)
            }.value
            switch outcome {
            case .success(let made): seal(made)
            case .failure(.tooLarge): app.errorBanner = "That file is too large (50 MB at most)."
            case .failure(.unreadable): app.errorBanner = "That file couldn't be opened."
            case .failure(.notPDFOrPicture): app.errorBanner = "That file isn't a PDF or a picture."
            }
        }
    }

    enum ImportProblem: Error { case tooLarge, unreadable, notPDFOrPicture }
    nonisolated static let maxBytes = 50_000_000

    /// Pictures become pages at most 2,000 pixels on the long edge, so 20 photos stay a sensible size.
    nonisolated static func downscaled(_ image: UIImage) -> UIImage {
        let longEdge = max(image.size.width, image.size.height) * image.scale
        guard longEdge > 2000 else { return image }
        let factor = 2000 / longEdge
        let size = CGSize(width: image.size.width * image.scale * factor, height: image.size.height * image.scale * factor)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }

    private func seal(_ made: (data: Data, pages: Int)?) {
        if let made, made.data.count > VaultView.maxBytes {
            app.errorBanner = "Those pages are too large together (50 MB at most). Try fewer at a time."
            return
        }
        guard let made, made.pages > 0, let id = try? AttachmentStore.shared.save(made.data) else {
            app.errorBanner = "Those pages couldn't be added."
            return
        }
        newDocument = DocumentData(attachmentID: id, pageCount: made.pages)
    }

    /// One page per picture, in the order chosen.
    nonisolated static func pdf(from images: [UIImage]) -> (data: Data, pages: Int)? {
        let pdf = PDFDocument()
        for image in images { if let page = PDFPage(image: image) { pdf.insert(page, at: pdf.pageCount) } }
        guard pdf.pageCount > 0, let data = pdf.dataRepresentation() else { return nil }
        return (data, pdf.pageCount)
    }
}

extension DocumentData: Identifiable {}
extension PhotoData: Identifiable {}

struct DocumentList: View {
    let category: DocumentCategory
    @Query(sort: \DocumentItem.createdAt, order: .reverse) private var documents: [DocumentItem]
    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                let list = documents.filter { $0.category == category }
                if list.isEmpty { EmptyStateView(symbol: category.symbol, title: "Nothing here yet", message: "Documents in this category appear here.") }
                ForEach(list) { DocumentRow(document: $0) }
            }
            .padding(20)
        }
        .screenBackground()
        .navigationTitle(category.label)
    }
}

struct DocumentRow: View {
    @EnvironmentObject private var app: AppState
    let document: DocumentItem
    @State private var viewing = false
    @State private var editing = false

    var body: some View {
        Button { viewing = true } label: {
            HStack(spacing: 12) {
                Image(systemName: document.category.symbol).font(.title3).foregroundStyle(Palette.mulberryInk)
                    .frame(width: 40, height: 40).background(Palette.plumTint, in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2) {
                    Text(document.title.isEmpty ? "\(document.category.label) paper\(document.yearLabel.isEmpty ? "" : ", \(document.yearLabel)")" : document.title).font(.headline).foregroundStyle(Palette.ink)
                    Text([document.category.label, document.yearLabel].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(Palette.muted)
                }
                Spacer()
                if document.isPrivate || document.category == .medical { Tag(text: "Only you") }
                if app.canEdit { Color.clear.frame(width: 32, height: 1) } // room for the ⋯ button
            }
            .cardStyle(padding: 12)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) {
            // A visible way to edit, not only a long press.
            if app.canEdit {
                Menu {
                    Button("Edit details", systemImage: "pencil") { editing = true }
                } label: {
                    Image(systemName: "ellipsis").font(.body.weight(.semibold)).foregroundStyle(Palette.muted)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("More for \(document.title.isEmpty ? "this paper" : document.title)")
            }
        }
        .contextMenu { if app.canEdit { Button("Edit details", systemImage: "pencil") { editing = true } } }
        .accessibilityAction(named: "Edit details") { if app.canEdit { editing = true } }
        .sheet(isPresented: $viewing) { NavigationStack { DocumentViewer(document: document) } }
        .sheet(isPresented: $editing) { NavigationStack { DocumentEditor(draft: document.data, isNew: false) } }
    }
}

/// Shows a sealed PDF from memory; nothing plain is written to disk.
struct DocumentViewer: View {
    @Environment(\.dismiss) private var dismiss
    let document: DocumentItem
    var body: some View {
        PDFKitView(data: try? AttachmentStore.shared.load(document.attachmentID))
            .navigationTitle(document.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
    }
}

struct PDFKitView: UIViewRepresentable {
    let data: Data?
    func makeUIView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        if let data { v.document = PDFDocument(data: data) }
        return v
    }
    func updateUIView(_ view: PDFView, context: Context) {}
}

struct DocumentEditor: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State var draft: DocumentData
    let isNew: Bool
    @State private var note = ""
    @State private var confirmDelete = false
    @State private var categoryTouched = false

    /// A best guess from common words in a title; the person can always change it.
    static func category(for title: String) -> DocumentCategory? {
        let t = title.lowercased()
        let words = t.split { !$0.isLetter && !$0.isNumber && $0 != "-" }.map(String.init)
        // Medical first, so a medical word always keeps the document private.
        let rules: [(DocumentCategory, [String])] = [
            (.medical, ["medical", "hospital", "vaccin", "prescription", "doctor", "health", "immuni"]),
            (.birthMarriage, ["birth", "marriage", "wedding", "baptism", "christening", "adoption", "divorce"]),
            (.military, ["military", "army", "navy", "air force", "marine", "dd-214", "dd214", "discharge", "service record", "draft card"]),
            (.legal, ["will", "trust", "attorney", "probate", "court", "death certificate", "obituary"]),
            (.property, ["deed", "property", "mortgage", "house", "land"]),
            (.immigration, ["passport", "visa", "naturali", "immigration", "citizenship", "manifest", "green card"]),
        ]
        func matches(_ key: String) -> Bool {
            key.contains(" ") ? t.contains(key) : words.contains { ["will", "land", "house", "trust", "court", "army", "navy"].contains(key) ? $0 == key : $0.hasPrefix(key) }
        }
        return rules.first { $0.1.contains(where: matches) }?.0
    }

    var body: some View {
        Form {
            Section {
                TextField("Title, for example Birth certificate", text: $draft.title)
                    .font(.headline)
                DisclosureGroup("More about this paper") {
                // The guessed kind is already selected; any other kind is one tap.
                VStack(alignment: .leading, spacing: Space.s) {
                    Text("Kind").font(.footnote.weight(.semibold)).foregroundStyle(Palette.muted)
                    FlowLayout(spacing: Space.s) {
                        ForEach(DocumentCategory.allCases) { c in
                            ChoiceChip(text: c.label, isOn: draft.category == c) {
                                draft.category = c
                                categoryTouched = true
                            }
                        }
                    }
                }
                .padding(.vertical, Space.xs)
                TextField("Year", text: $draft.yearLabel)
                NavigationLink { PeoplePicker(selection: $draft.personIDs) } label: {
                    LabeledContent("About", value: draft.personIDs.isEmpty ? "Choose" : "\(draft.personIDs.count) people")
                }
                }
            }
            Section {
                if app.isKeeper { Toggle("Only me", isOn: $draft.isPrivate) }
                AudienceLabel(scope: app.store.policy.scope(for: .document(draft)), reason: app.store.policy.privateReason(for: draft.personIDs))
            } footer: {
                if draft.category == .medical { Text("Medical papers always stay with you in this version.") }
            }
            if app.role == .contributor {
                Section { TextField("Note for \(app.approverPhrase) (optional)", text: $note) } footer: {
                    Text("This waits until \(app.approverPhrase) approves it.")
                }
            }
            if !isNew && app.canEdit { Section { Button("Delete paper", role: .destructive) { confirmDelete = true } } }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle(isNew ? "New paper" : "Edit paper")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { if isNew { AttachmentStore.shared.remove(draft.attachmentID) }; dismiss() }
            }
        }
        .bottomAction(app.role == .contributor ? "Suggest" : "Save") {
            Task { if await app.commit(.document(draft), note: note) { dismiss() } }
        }
        .onChange(of: draft.title) { _, title in
            // A new document's category follows its title until the person picks one.
            if isNew, !categoryTouched, let guess = Self.category(for: title) { draft.category = guess }
        }
        .sensoryFeedback(.warning, trigger: confirmDelete) { _, shown in shown }
        .confirmationDialog("Delete this paper?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                Task { if await app.commit(.deletion(type: .document, recordID: draft.id.uuidString), note: note) { dismiss() } }
            }
        }
    }
}

/// VisionKit's document camera, returning the pages as one PDF.
struct DocumentScanner: UIViewControllerRepresentable {
    let onFinish: (Data?, Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let c = VNDocumentCameraViewController()
        c.delegate = context.coordinator
        return c
    }
    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let onFinish: (Data?, Int) -> Void
        init(onFinish: @escaping (Data?, Int) -> Void) { self.onFinish = onFinish }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            let pdf = PDFDocument()
            for i in 0..<scan.pageCount {
                if let page = PDFPage(image: scan.imageOfPage(at: i)) { pdf.insert(page, at: pdf.pageCount) }
            }
            onFinish(pdf.dataRepresentation(), scan.pageCount)
        }
        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { onFinish(nil, 0) }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) { onFinish(nil, 0) }
    }
}
