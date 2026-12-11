import Foundation
import UIKit

/// A one-page family health summary to show a doctor. It leaves encryption, so the screen warns first.
@MainActor
enum DoctorSummary {
    struct Row { var relation: String; var name: String; var condition: String; var onset: String; var note: String }

    static func rows(store: FamilyStore, root: UUID) -> [Row] {
        let graph = store.graph
        let degrees = graph.bloodRelatives(of: root)
        let people = Dictionary(store.people().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return store.conditions()
            .filter { degrees[$0.personID] != nil || $0.personID == root }
            .sorted { (degrees[$0.personID] ?? 0, $0.name) < (degrees[$1.personID] ?? 0, $1.name) }
            .map { c in
                let degree = degrees[c.personID]
                let relation = c.personID == root ? "Me" : degree == 1 ? "Close family" : degree == 2 ? "Second degree" : "Extended family"
                var note = c.confidence.label
                if c.isCauseOfDeath { note += ", cause of death" }
                if let p = people[c.personID], let age = p.ageAtDeath { note += ", died at \(age)" }
                return Row(relation: relation, name: people[c.personID]?.fullName ?? "Unknown", condition: c.name,
                           onset: c.ageAtOnset.map(String.init) ?? "", note: note)
            }
    }

    static func pdf(title: String, rows: [Row], patterns: [String]) -> Data {
        let page = CGRect(x: 0, y: 0, width: 612, height: 792)
        let renderer = UIGraphicsPDFRenderer(bounds: page)
        return renderer.pdfData { ctx in
            ctx.beginPage()
            var y: CGFloat = 48
            func draw(_ text: String, font: UIFont, color: UIColor = .black, x: CGFloat = 48, width: CGFloat = 516) -> CGFloat {
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
                let rect = (text as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                                           options: .usesLineFragmentOrigin, attributes: attrs, context: nil)
                (text as NSString).draw(with: CGRect(x: x, y: y, width: width, height: rect.height),
                                        options: .usesLineFragmentOrigin, attributes: attrs, context: nil)
                return rect.height
            }
            y += draw(title, font: .boldSystemFont(ofSize: 20)) + 4
            let df = DateFormatter(); df.dateStyle = .long
            y += draw("Family health history, prepared \(df.string(from: .now)). Reported by family members; not a medical record.",
                      font: .systemFont(ofSize: 10), color: .darkGray) + 16
            if !patterns.isEmpty {
                y += draw("Patterns worth discussing", font: .boldSystemFont(ofSize: 13)) + 4
                for p in patterns { y += draw("• " + p, font: .systemFont(ofSize: 11)) + 3 }
                y += 12
            }
            let cols: [(String, CGFloat, CGFloat)] = [("Relation", 48, 90), ("Name", 140, 120), ("Condition", 262, 140),
                                                      ("Age", 404, 36), ("Notes", 442, 122)]
            for c in cols { _ = draw(c.0, font: .boldSystemFont(ofSize: 10), x: c.1, width: c.2) }
            y += 16
            for r in rows {
                if y > 740 { ctx.beginPage(); y = 48 }
                let values = [r.relation, r.name, r.condition, r.onset, r.note]
                var h: CGFloat = 0
                for (i, c) in cols.enumerated() { h = max(h, draw(values[i], font: .systemFont(ofSize: 10), x: c.1, width: c.2)) }
                y += h + 6
            }
        }
    }
}
