import UIKit

/// A simple printable book: one section per person with their dates, notes and stories, and their photos.
@MainActor
enum FamilyBook {
    static let ink = UIColor(red: 0x22 / 255, green: 0x11 / 255, blue: 0x1F / 255, alpha: 1)

    static func pdf(store: FamilyStore, settings: SettingsData) -> Data {
        let page = CGRect(x: 0, y: 0, width: 612, height: 792)
        let margin: CGFloat = 60
        let width = page.width - margin * 2
        let people = store.people().sorted { ($0.birthYear ?? 9999, $0.givenName) < ($1.birthYear ?? 9999, $1.givenName) }
        let stories = store.stories()
        let photos = store.photos()
        let serif = UIFont(name: "Newsreader-SemiBold", size: 30) ?? .boldSystemFont(ofSize: 30)
        let serifSmall = UIFont(name: "Newsreader-SemiBold", size: 20) ?? .boldSystemFont(ofSize: 20)

        return UIGraphicsPDFRenderer(bounds: page).pdfData { ctx in
            var y: CGFloat = margin
            func newPage() { ctx.beginPage(); y = margin }
            func text(_ s: String, _ font: UIFont, color: UIColor = FamilyBook.ink, gap: CGFloat = 6) {
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
                let h = (s as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                                     options: .usesLineFragmentOrigin, attributes: attrs, context: nil).height
                if y + h > page.height - margin { newPage() }
                (s as NSString).draw(with: CGRect(x: margin, y: y, width: width, height: h), options: .usesLineFragmentOrigin,
                                     attributes: attrs, context: nil)
                y += h + gap
            }
            newPage()
            y = 280
            text(settings.familyName, serif, gap: 12)
            text("A family book, made with Sinew", .italicSystemFont(ofSize: 14), color: .darkGray)
            for p in people {
                newPage()
                text(PersonNames.described(p.data), serifSmall)
                text([p.lifespan, p.birthPlace].filter { !$0.isEmpty }.joined(separator: " · "), .systemFont(ofSize: 12), color: .darkGray, gap: 12)
                if !p.notes.isEmpty { text(p.notes, .systemFont(ofSize: 12), gap: 12) }
                for s in stories where s.personIDs.contains(p.id) {
                    text(s.title, .boldSystemFont(ofSize: 13), gap: 2)
                    if !s.body.isEmpty { text(s.body, .systemFont(ofSize: 12), gap: 10) }
                    else if s.kind == .voice { text("A voice recording, kept in Sinew.", .italicSystemFont(ofSize: 12), gap: 10) }
                }
                for ph in photos where ph.personIDs.contains(p.id) {
                    guard let data = try? AttachmentStore.shared.load(ph.attachmentID), let image = UIImage(data: data) else { continue }
                    let w = min(width, 300), h = w * image.size.height / max(image.size.width, 1)
                    if y + h > page.height - margin { newPage() }
                    image.draw(in: CGRect(x: margin, y: y, width: w, height: h))
                    y += h + 4
                    if !ph.caption.isEmpty { text(ph.caption, .italicSystemFont(ofSize: 11), color: .darkGray, gap: 12) }
                }
            }
        }
    }
}
