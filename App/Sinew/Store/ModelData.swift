import Foundation
import SwiftData

// Conversions between stored models and the value types used for editing and sharing.

extension Person {
    var data: PersonData {
        PersonData(id: id, givenName: givenName, familyName: familyName, birthName: birthName, birthYear: birthYear,
                   deathYear: deathYear, datesApproximate: datesApproximate, isLiving: isLiving, birthPlace: birthPlace,
                   notes: notes, sexAtBirth: sexAtBirth, side: side, isPrivate: isPrivate, sourceName: sourceName,
                   otherNames: otherNames)
    }

    convenience init(_ d: PersonData) {
        self.init(id: d.id, givenName: d.givenName)
        apply(d)
    }

    func apply(_ d: PersonData) {
        givenName = d.givenName; familyName = d.familyName; birthName = d.birthName
        birthYear = d.birthYear; deathYear = d.deathYear; datesApproximate = d.datesApproximate
        isLiving = d.isLiving; birthPlace = d.birthPlace; notes = d.notes; sexAtBirth = d.sexAtBirth
        side = d.side; isPrivate = d.isPrivate; sourceName = d.sourceName
        // A missing list (an older build wrote this record) keeps what is stored; limits apply to what arrives.
        otherNames = PersonNames.clamp(PersonNames.merged(stored: otherNames, incoming: d.otherNames),
                                       current: d.familyName, birth: PersonNames.birthSurname(d))
    }
}

extension Relationship {
    var data: RelationshipData {
        RelationshipData(id: id, fromID: fromID, toID: toID, kind: kind, qualifier: qualifier, ended: ended)
    }

    convenience init(_ d: RelationshipData) {
        self.init(id: d.id, from: d.fromID, to: d.toID, kind: d.kind, qualifier: d.qualifier)
        ended = d.ended
    }

    func apply(_ d: RelationshipData) {
        fromID = d.fromID; toID = d.toID; kindRaw = d.kind.rawValue; qualifierRaw = d.qualifier.rawValue; ended = d.ended
    }
}

extension Condition {
    var data: ConditionData {
        ConditionData(id: id, personID: personID, name: name, category: category, ageAtOnset: ageAtOnset, outcome: outcome,
                      isCauseOfDeath: isCauseOfDeath, confidence: confidence, source: source, sharing: sharing)
    }

    convenience init(_ d: ConditionData) {
        self.init(id: d.id, personID: d.personID, name: d.name)
        apply(d)
    }

    func apply(_ d: ConditionData) {
        personID = d.personID; name = d.name; category = d.category; ageAtOnset = d.ageAtOnset; outcome = d.outcome
        isCauseOfDeath = d.isCauseOfDeath; confidence = d.confidence; source = d.source; sharing = d.sharing
    }
}

extension Story {
    var data: StoryData {
        StoryData(id: id, title: title, body: body, kind: kind, audioID: audioID, durationSeconds: durationSeconds,
                  personIDs: personIDs, author: author, periodLabel: periodLabel, isPrivate: isPrivate)
    }

    convenience init(_ d: StoryData) {
        self.init(id: d.id, title: d.title)
        apply(d)
    }

    func apply(_ d: StoryData) {
        title = d.title; body = d.body; kindRaw = d.kind.rawValue; audioID = d.audioID
        durationSeconds = d.durationSeconds; personIDs = d.personIDs; author = d.author; periodLabel = d.periodLabel
        isPrivate = d.isPrivate
    }
}

extension PhotoItem {
    var data: PhotoData {
        PhotoData(id: id, attachmentID: attachmentID, caption: caption, whenLabel: whenLabel,
                  whenApproximate: whenApproximate, place: place, personIDs: personIDs, isPrivate: isPrivate,
                  sourceName: sourceName)
    }

    convenience init(_ d: PhotoData) {
        self.init(id: d.id, attachmentID: d.attachmentID)
        apply(d)
    }

    func apply(_ d: PhotoData) {
        attachmentID = d.attachmentID; caption = d.caption; whenLabel = d.whenLabel; whenApproximate = d.whenApproximate
        place = d.place; personIDs = d.personIDs; isPrivate = d.isPrivate; sourceName = d.sourceName
    }
}

extension DocumentItem {
    var data: DocumentData {
        DocumentData(id: id, attachmentID: attachmentID, title: title, category: category, yearLabel: yearLabel,
                     personIDs: personIDs, pageCount: pageCount, isPrivate: isPrivate)
    }

    convenience init(_ d: DocumentData) {
        self.init(id: d.id, attachmentID: d.attachmentID, title: d.title)
        apply(d)
    }

    func apply(_ d: DocumentData) {
        attachmentID = d.attachmentID; title = d.title; category = d.category; yearLabel = d.yearLabel
        personIDs = d.personIDs; pageCount = d.pageCount; isPrivate = d.isPrivate
    }
}

extension FamilySettings {
    /// Line names no longer travel in the core settings record (protocol 1.2, item 4); the old columns stay only so
    /// earlier families can be moved onto `line` records.
    var data: SettingsData { SettingsData(familyName: familyName) }
    func apply(_ d: SettingsData) {
        familyName = d.familyName
        if let a = d.sideAName { sideAName = a }
        if let b = d.sideBName { sideBName = b }
    }
}
