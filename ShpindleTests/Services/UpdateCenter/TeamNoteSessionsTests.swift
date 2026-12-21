// Purpose: Task 0245. Writing-session grouping rules, the row header's wording, the deep
// link's pending slot, and the one-time regroup of rows made before sessions existed.

import Foundation
import SwiftData
import Testing
@testable import Shpindle

@MainActor
@Suite("Teammate writing sessions (task 0245)", .serialized)
struct TeamNoteSessionsTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }

    @Test("Notes within 45 minutes of the previous one share a session; a longer gap splits")
    func splitAtGap() {
        let runs = TeamNoteSessions.split([0, 20, 65, 110, 156].map(at), date: { $0 })
        #expect(runs.map(\.count) == [4, 1])
    }

    @Test("The boundary is inclusive at exactly 45 minutes and splits just after")
    func boundary() {
        #expect(TeamNoteSessions.split([at(0), at(45)], date: { $0 }).count == 1)
        #expect(TeamNoteSessions.split([at(0), at(45.1)], date: { $0 }).count == 2)
    }

    @Test("Unsorted input is ordered by time first")
    func unsorted() {
        #expect(TeamNoteSessions.split([at(100), at(0), at(10)], date: { $0 }).map(\.count) == [2, 1])
    }

    @Test("A later note continues a session only for the same teammate and within the gap")
    func continuation() {
        let span = TeamSessionSpan(userId: "u", first: at(0), last: at(30))
        #expect(TeamNoteSessions.continues(existing: span, first: at(70), last: at(75), userId: "u"))
        #expect(!TeamNoteSessions.continues(existing: span, first: at(80), last: at(81), userId: "u"))
        #expect(!TeamNoteSessions.continues(existing: span, first: at(40), last: at(41), userId: "other"))
    }

    // MARK: - Header

    private func summary(
        name: String? = "Sara", notes: Int, highlights: Int = 0, first: Double = 0, last: Double = 0
    ) -> TeamSessionSummary {
        TeamSessionSummary(
            userName: name, count: notes + highlights, noteCount: notes, highlightCount: highlights,
            first: at(first), last: at(last))
    }

    @Test("Line 1 names the teammate, the count and the book")
    func titleWording() {
        #expect(TeamSessionHeader.title(summary(notes: 6), book: "The Witch") == "Sara · 6 notes in The Witch")
        #expect(TeamSessionHeader.title(summary(notes: 1), book: "B") == "Sara · 1 note in B")
        #expect(TeamSessionHeader.title(summary(notes: 0, highlights: 2), book: "B") == "Sara · 2 highlights in B")
        #expect(TeamSessionHeader.title(summary(notes: 2, highlights: 1), book: "B") == "Sara · 3 notes and highlights in B")
        #expect(TeamSessionHeader.title(summary(name: nil, notes: 1), book: "B") == "A teammate · 1 note in B")
    }

    @Test("Chapters collapse to one title or a first–last range")
    func chapterRange() {
        #expect(TeamSessionHeader.chapterRange([]) == nil)
        #expect(TeamSessionHeader.chapterRange(["Ch. 12", "Ch. 12"]) == "Ch. 12")
        #expect(TeamSessionHeader.chapterRange(["Ch. 12", "Ch. 12", "Ch. 13"]) == "Ch. 12 – Ch. 13")
    }

    private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = .gmt; return c }
    private let us = Locale(identifier: "en_US")
    private func date(_ epoch: TimeInterval) -> Date { Date(timeIntervalSince1970: epoch) }

    @Test("Line 2 shows the day and the time span, sharing AM/PM")
    func timeSpan() {
        let span = TeamSessionHeader.timeSpan(
            first: date(1797693000), last: date(1797695520), calendar: utc, locale: us)
        #expect(span == "Sat 3:10–3:52 PM")
        let single = TeamSessionHeader.timeSpan(
            first: date(1797693000), last: date(1797693020), calendar: utc, locale: us)
        #expect(single == "Sat 3:10 PM")
        let across = TeamSessionHeader.timeSpan(
            first: date(1797724200), last: date(1797726000), calendar: utc, locale: us)
        #expect(across == "Sat 11:50 PM – Sun 12:20 AM")
    }

    @Test("Subtitle joins chapters and time; without chapters it is the time alone")
    func subtitle() {
        let s = TeamSessionSummary(
            userName: "Sara", count: 6, noteCount: 6, highlightCount: 0,
            first: date(1797693000), last: date(1797695520))
        #expect(TeamSessionHeader.subtitle(s, chapters: "Ch. 12–13", calendar: utc, locale: us) == "Ch. 12–13 · Sat 3:10–3:52 PM")
        #expect(TeamSessionHeader.subtitle(s, chapters: nil, calendar: utc, locale: us) == "Sat 3:10–3:52 PM")
    }

    // MARK: - Row presentation

    @Test("A session row shows the header; other rows keep title and detail")
    func rowPresentation() {
        let team = UpdateEntryRecord(
            id: UUID(), kind: .teamAnnotations, fingerprintKey: "k", title: "The Witch", detail: "old detail",
            createdAt: at(0), isRead: false, bookServerId: "b", team: summary(notes: 6))
        #expect(UpdateCenterView.title(for: team) == "Sara · 6 notes in The Witch")
        #expect(UpdateCenterView.subtitle(for: team, chapters: "Ch. 2").hasPrefix("Ch. 2 · "))
        #expect(UpdateCenterView.accessibilityLabel(for: team).hasPrefix("Unread. Sara · 6 notes in The Witch."))
        var legacy = team
        legacy = UpdateEntryRecord(
            id: legacy.id, kind: .teamAnnotations, fingerprintKey: "k", title: "The Witch", detail: "Sara added 2 notes",
            createdAt: at(0), isRead: true, bookServerId: "b", team: nil)
        #expect(UpdateCenterView.title(for: legacy) == "The Witch")
        #expect(UpdateCenterView.subtitle(for: legacy, chapters: nil) == "Sara added 2 notes")
    }

    @Test("Day sections follow each row's time")
    func daySections() {
        func record(_ epoch: TimeInterval) -> UpdateEntryRecord {
            UpdateEntryRecord(
                id: UUID(), kind: .teamAnnotations, fingerprintKey: nil, title: "B", detail: "",
                createdAt: date(epoch), isRead: false)
        }
        let groups = UpdateCenterView.groupedByDay(
            [record(1797674400), record(1797588000), record(1797681600)], calendar: utc)
        #expect(groups.map(\.entries.count) == [2, 1])
    }

    // MARK: - Deep link slot

    @Test("A link is taken once, only by its own book, and not after it expires")
    func linkSlot() {
        let center = TeammateAnnotationLinkCenter()
        let note = TeammateAnnotation(
            id: "a1", userId: "u", kind: .note, quote: "q", note: nil, href: "ch1.xhtml", progression: 0.1,
            totalProgression: 0.1, page: nil, textBefore: nil, textAfter: nil)
        let key = DocumentFingerprint(contentSHA256: String(repeating: "a", count: 64), fileByteCount: 10, format: .epub).canonicalKey
        let link = TeammateAnnotationLink(fingerprintKey: key, note: note, requestedAt: at(0))
        #expect(link.locator?.href == "ch1.xhtml")
        center.request(link)
        #expect(center.take(forBook: "other", now: at(0)) == nil)
        #expect(center.take(forBook: key, now: at(0.1))?.annotationId == "a1")
        #expect(center.take(forBook: key, now: at(0.1)) == nil, "taken once")
        center.request(link)
        #expect(center.take(forBook: key, now: at(5)) == nil, "expired")
    }

    @Test("A jump has landed only when the reader reports the annotation's chapter or page")
    func landingMatch() throws {
        let fp = DocumentFingerprint(contentSHA256: String(repeating: "b", count: 64), fileByteCount: 10, format: .epub)
        func locator(href: String? = nil, page: Int? = nil) -> Locator {
            Locator(
                bookFingerprint: fp, href: href, progression: nil, totalProgression: nil, cfi: nil, page: page,
                charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
                textQuote: nil, textContextBefore: nil, textContextAfter: nil)
        }
        let target = locator(href: "OEBPS/ch2.xhtml#p4")
        let landed: (Locator, Locator) -> Bool = { TeammateAnnotationLinkOpener.landed(on: $0, at: $1) }
        #expect(!landed(target, locator(href: "OEBPS/ch1.xhtml")), "the saved page is not the note")
        #expect(!landed(target, locator(href: nil)))
        #expect(landed(target, locator(href: "OEBPS/ch2.xhtml")))
        #expect(landed(target, locator(href: "/OEBPS/ch2.xhtml#top")), "slashes and fragments are ignored")
        #expect(landed(locator(href: "ch2.xhtml"), locator(href: "OEBPS/ch2.xhtml")), "a path suffix on a boundary matches")
        #expect(!landed(locator(href: "h2.xhtml"), locator(href: "OEBPS/ch2.xhtml")), "not a partial name")
        // Within a chapter: the annotation's progression must be on or next to the page shown.
        let aimed = Locator(
            bookFingerprint: fp, href: "ch2.xhtml", progression: 0.1, totalProgression: nil, cfi: nil, page: nil,
            charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: nil, textContextBefore: nil, textContextAfter: nil)
        let late = Locator(
            bookFingerprint: fp, href: "ch2.xhtml", progression: 0.85, totalProgression: nil, cfi: nil, page: nil,
            charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: nil, textContextBefore: nil, textContextAfter: nil)
        #expect(!TeammateAnnotationLinkOpener.landed(on: aimed, at: late, visible: 0.8...0.9), "saved page, same chapter")
        #expect(!TeammateAnnotationLinkOpener.landed(on: aimed, at: late), "saved page, no range")
        #expect(TeammateAnnotationLinkOpener.landed(on: aimed, at: aimed, visible: 0.08...0.14))
        #expect(TeammateAnnotationLinkOpener.landed(on: aimed, at: late, visible: 0.0...1.0), "whole chapter on screen")
        #expect(landed(locator(page: 7), locator(page: 7)))
        #expect(!landed(locator(page: 7), locator(page: 0)))
    }

    // MARK: - Migration

    @Test("Rows made before sessions are re-split by the notes' own times, once, keeping read state")
    func regroupsLegacyRows() async throws {
        TeamUpdateNoteStore.standard.clearAll()
        let container = try PersistenceTestHelper.makeContainer()
        let persistence = PersistenceActor(modelContainer: container)
        let suite = "regroup-\(UUID().uuidString)"
        let bookId = "book-legacy"
        func note(_ id: String, _ minutes: Double, user: String = "u-sara") -> TeammateAnnotation {
            TeammateAnnotation(
                id: id, userId: user, kind: .note, quote: "q\(id)", note: nil, href: "ch1.xhtml", progression: 0.1,
                totalProgression: 0.1, page: nil, textBefore: nil, textAfter: nil, createdAt: at(minutes))
        }
        // One old row holding a morning session, an evening session, and another teammate's note.
        let old = UpdateEntry(
            kind: .teamAnnotations, bookServerId: bookId, fingerprintKey: "fp", title: "The Witch",
            detail: "Sara and Ben added 4 notes", createdAt: at(600))
        old.readAt = at(601)
        let context = ModelContext(container)
        context.insert(old)
        try context.save()
        TeamUpdateNoteStore.standard.append(
            [note("a", 0), note("b", 10), note("c", 400), note("d", 5, user: "u-ben")],
            names: ["u-sara": "Sara", "u-ben": "Ben"], bookId: bookId)
        TeamUpdateNoteStore.standard.attach(["a", "b", "c", "d"], entryId: old.entryId.uuidString, bookId: bookId)

        await persistence.regroupLegacyTeamRows(suiteName: suite)
        let rows = await persistence.fetchUpdateEntries(now: at(700))
        #expect(rows.count == 3)
        #expect(rows.allSatisfy { $0.isRead }, "read state carries over")
        #expect(rows.map { $0.team?.count ?? 0 }.sorted() == [1, 1, 2])
        #expect(Set(rows.compactMap { $0.team?.userName }) == ["Sara", "Ben"])
        #expect(rows.contains { $0.createdAt == at(10) }, "ordered by the last note's own time")

        await persistence.regroupLegacyTeamRows(suiteName: suite)
        #expect(await persistence.fetchUpdateEntries(now: at(700)).count == 3, "runs once")
    }
}
