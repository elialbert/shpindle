// Purpose: DEBUG-only seed for the update center (task 0219). With `--seed-update-center`,
// fills the inbox with sample entries across three days so UI tests can drive the list,
// the badge, "Mark all read" and the missing-book alert without a server.
//
// @coordinates-with: ShpindleApp.swift, UpdateEntry.swift, UpdateCenterView.swift

#if DEBUG

import Foundation
import SwiftData

extension TestSeeder {
    static let updateCenterArgument = "--seed-update-center"

    static func seedUpdateCenter(persistence: PersistenceActor) async {
        await persistence.debugSeedUpdateEntries()
    }
}

extension PersistenceActor {
    /// Three teammate notes behind the "Sara added 3 notes" row, and a 40% reading position,
    /// so the 3-note row shows two read notes, "You are here" and one hidden ahead note.
    func seedTeamNotes(context: ModelContext, title: String) {
        guard let book = (try? context.fetch(FetchDescriptor<Book>()))?.first else { return }
        if book.readingPosition == nil {
            let locator = Locator(
                bookFingerprint: book.fingerprint, href: nil, progression: nil,
                totalProgression: 0.4, cfi: nil, page: nil, charOffsetUTF16: nil,
                charRangeStartUTF16: nil, charRangeEndUTF16: nil,
                textQuote: nil, textContextBefore: nil, textContextAfter: nil
            )
            let position = ReadingPosition(locator: locator, updatedAt: Date(), deviceId: "debug")
            position.book = book
            book.readingPosition = position
            context.insert(position)
        }
        // Server-shaped (UUID) ids, so the Updates conversation can reply to them (task 0248).
        func note(_ id: String, _ quote: String, _ at: Double) -> TeammateAnnotation {
            TeammateAnnotation(
                id: Self.seedNoteId(id), userId: Self.seedSaraId, kind: .note, quote: quote,
                note: "Sara's thought on \(id)", href: "ch1.xhtml",
                progression: at, totalProgression: at, page: nil,
                textBefore: "The night was long. Nobody slept. And then,", textAfter: "said the inspector. The room went quiet.",
                createdAt: Date().addingTimeInterval(-3_600))
        }
        var notes = [note("n1", "An early passage", 0.1), note("n2", "A passage you have read", 0.3),
                     note("n3", "The butler did it", 0.8)]
        // Task 0246: a second sitting wholly behind the reader, so its row shows no marker.
        if !ProcessInfo.processInfo.arguments.contains("--render-teammate-quotes") {
            notes += [note("n4", "A very early line", 0.05), note("n5", "Another read line", 0.2)]
        }
        // Task 0245: with the teammate-quote harness the reader paints these same notes, so a
        // tap in the Updates list can open the real EPUB at one and present its card.
        if ProcessInfo.processInfo.arguments.contains("--render-teammate-quotes") {
            notes = renderNotes()
        }
        TeamUpdateNoteStore.standard.append(notes, names: [Self.seedSaraId: "Sara"], bookId: "debug-\(title)")
    }

    /// The reader harness's teammate quotes, as stored notes by the same teammate.
    private func renderNotes() -> [TeammateAnnotation] {
        TestSeeder.renderTeammateQuotes.map {
            TeammateAnnotation(
                id: $0.id, userId: Self.seedSaraId, kind: .highlight, quote: $0.quote, note: nil,
                href: "OEBPS/chapter1.xhtml", progression: TestSeeder.renderTeammateProgression, totalProgression: nil, page: nil,
                textBefore: $0.before, textAfter: $0.after)
        }
    }

    static let seedSaraId = "5a5a5a5a-0000-4000-8000-0000000000a1"

    /// "n3" -> a UUID ending in 3 (seed ids stay readable in this file).
    static func seedNoteId(_ short: String) -> String {
        "5a5a5a5a-0000-4000-8000-" + String(repeating: "0", count: 12 - short.dropFirst().count) + short.dropFirst()
    }

    /// Links to the first local book (if any) so one row opens a book; the rest point nowhere.
    func debugSeedUpdateEntries() {
        let context = ModelContext(modelContainer)
        let firstKey = (try? context.fetch(FetchDescriptor<Book>()))?.first?.fingerprintKey
        let firstTitle = (try? context.fetch(FetchDescriptor<Book>()))?.first?.title ?? "The Witch"
        // Idempotent: the fixture sign-in wipes the inbox (account change) and re-seeds after it.
        for old in (try? context.fetch(FetchDescriptor<UpdateEntry>())) ?? [] { context.delete(old) }
        TeamUpdateNoteStore.standard.clearAll()
        let now = Date()
        let rows: [(UpdateEntryKind, String?, String, String, TimeInterval)] = [
            (.syncProblem, nil, "Sync problem", "3 changes waiting, server unreachable", 600),
            (.teamAnnotations, firstKey, firstTitle, "Sara added 3 notes", 1_800),
            (.teamAnnotations, firstKey, firstTitle, "Sara added 2 notes", 2_700),
            (.positionMoved, firstKey, firstTitle, "Position updated from Web", 3_600),
            (.sharedBook, firstKey, firstTitle, "New book in the shared library", 7_200),
            (.sharedBook, "debug-missing-fingerprint", "A book that was deleted",
             "New book in the shared library", 90_000),
            (.highlightsMoved, nil, "Old highlights", "Highlights updated from iPad", 200_000),
        ]
        let render = ProcessInfo.processInfo.arguments.contains("--render-teammate-quotes")
        for (kind, key, title, detail, age) in rows {
            // The all-behind row (task 0246) is left out of the reader harness's seed.
            if render, detail.contains("2 notes") { continue }
            let entry = UpdateEntry(
                kind: kind, bookServerId: key == nil ? nil : "debug-\(title)", fingerprintKey: key,
                title: title, detail: detail, createdAt: now.addingTimeInterval(-age)
            )
            context.insert(entry)
            if kind == .teamAnnotations, key != nil {
                let ids = render ? TestSeeder.renderTeammateQuotes.map(\.id)
                    : (detail.contains("2 notes") ? ["n4", "n5"] : ["n1", "n2", "n3"]).map(Self.seedNoteId)
                // One writing session ending at the row's time (task 0245).
                let span = TeamSessionSpan(
                    userId: Self.seedSaraId, first: entry.createdAt.addingTimeInterval(-20 * 60), last: entry.createdAt)
                TeamUpdateNoteStore.standard.attach(
                    ids, entryId: entry.entryId.uuidString, bookId: "debug-\(title)", session: span)
            }
        }
        do { try context.save() } catch { print("seed-update-center: entries save failed: \(error)") }
        seedTeamNotes(context: context, title: firstTitle)
        do { try context.save() } catch { print("seed-update-center: position save failed: \(error)") }
        NotificationCenter.default.post(name: .updateCenterDidChange, object: nil)
    }
}

#endif
