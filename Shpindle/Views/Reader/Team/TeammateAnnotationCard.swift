// Purpose: What a teammate's highlight or note shows (task 0099): the quote, the
// note and who made it. Task 0227 moved the tap from a read-only card to the
// thread sheet (`AnnotationThreadSheet.swift`); the list rows, the overlap popover
// and the thread read their labels from here.
//
// @coordinates-with: AnnotationThreadSheet.swift, TeammateListCard.swift, AnnotationOverlap.swift

import Foundation

/// Everything the card shows, derived from a display item. Pure for tests.
struct TeammateAnnotationCardContent: Equatable {
    let initial: String
    let colorSlot: Int
    let authorLabel: String
    /// "Sam's highlight" when the teammate's name is known, else "Teammate's highlight"
    /// (task 0105); "note" for a note.
    let title: String
    let quote: String
    let note: String?

    init(_ item: TeammateAnnotationDisplay) {
        initial = item.member.initial
        colorSlot = item.member.colorSlot
        let name = item.member.username
        authorLabel = name ?? "\(item.member.initial) (teammate)"
        let what = item.annotation.kind == .note ? "note" : "highlight"
        title = "\(name ?? "Teammate")'s \(what)"
        quote = item.annotation.quote
        note = item.annotation.note
    }
}
