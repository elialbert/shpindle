// Purpose: Shows a Shpindex position offer in the open reader (task 0101, booksync
// §16.6). Re-reads the open offer on open and after each sync; Go navigates to
// the offered place, Stay keeps the page, both answer it so it is not asked again.
// Closing the card hides it until the book is next opened.
//
// @coordinates-with: ShpindexPositionOfferBanner.swift,
//   PersistenceActor+ShpindexPositionOffer.swift, ReaderContainerView.swift

import os
import SwiftUI

extension ReaderContainerView {

    @ViewBuilder
    func positionOfferOverlay(bottomSafeArea: CGFloat, hidden: Bool) -> some View {
        if let offer = positionOffer, offer.rev != closedPositionOfferRev, !hidden {
            ShpindexPositionOfferBanner(
                message: ShpindexPositionOfferPrompt.message(
                    deviceName: offer.deviceName,
                    chapter: ShpindexPositionOfferPrompt.chapterTitle(
                        for: offer.locator, entries: tocEntries, spineHrefs: tocSpineHrefs
                    ),
                    totalProgression: offer.totalProgression
                ),
                theme: settingsStore.theme,
                onGo: { answerPositionOffer(offer, .go) },
                onStay: { answerPositionOffer(offer, .stay) },
                onClose: { withAnimation { closedPositionOfferRev = offer.rev } }
            )
            .frame(maxWidth: 520)
            .padding(.horizontal, 16)
            // Clear of the bottom chrome and progress bar.
            .padding(.bottom, bottomSafeArea + 72)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    func refreshPositionOffer() async {
        // Task 0105: a read that started before an answer committed is stale; the
        // answer re-reads when it is done.
        guard let ticket = positionOfferGate.beginRefresh() else { return }
        let persistence = PersistenceActor(modelContainer: modelContext.container)
        let offer = try? await persistence.openPositionOffer(bookFingerprintKey: book.fingerprintKey)
        guard !Task.isCancelled, positionOfferGate.accepts(ticket), offer != positionOffer else { return }
        withAnimation { positionOffer = offer }
    }

    private func answerPositionOffer(_ offer: ShpindexPositionOfferInfo, _ answer: ShpindexPositionOfferAnswer) {
        guard positionOfferGate.beginAnswer() else { return }
        withAnimation { positionOffer = nil }
        let container = modelContext.container
        Task {
            let persistence = PersistenceActor(modelContainer: container)
            let answered = (try? await persistence.answerPositionOffer(
                bookId: offer.bookId, rev: offer.rev, answer: answer, shown: offer.locatorData
            )) ?? false
            // Go always navigates: the user asked to be there, whether or not the
            // answer could be stored (a failed store keeps the offer; it is re-read below).
            if ShpindexPositionOfferGate.navigates(after: answer) {
                NotificationCenter.default.post(name: .readerNavigateToLocator, object: offer.locator)
            }
            if !answered {
                Logger(subsystem: "com.elialbert.shpindle", category: "ShpindexPositionOffer")
                    .notice("Position offer rev \(offer.rev, privacy: .public): answer not stored")
            }
            positionOfferGate.endAnswer()
            await refreshPositionOffer()
        }
    }
}

/// Orders offer answers and sync refreshes in the reader (task 0105). While an
/// answer is being stored no refresh may show an offer, and a refresh whose read
/// began before an answer (or overlapped one) is discarded, so a sync finishing
/// mid-answer can never re-show the offer the user just answered.
struct ShpindexPositionOfferGate: Equatable {
    struct Ticket: Equatable { fileprivate let generation: Int }

    private(set) var answering = false
    private var generation = 0

    /// Nil while an answer is in flight (its completion refreshes).
    func beginRefresh() -> Ticket? {
        answering ? nil : Ticket(generation: generation)
    }

    /// Whether a refresh started with `ticket` may publish its result.
    func accepts(_ ticket: Ticket) -> Bool {
        !answering && ticket.generation == generation
    }

    /// Starts an answer. False when one is already in flight (a double tap).
    mutating func beginAnswer() -> Bool {
        guard !answering else { return false }
        answering = true
        generation += 1
        return true
    }

    mutating func endAnswer() {
        answering = false
        generation += 1
    }

    /// Go always moves the reader; Stay never does.
    static func navigates(after answer: ShpindexPositionOfferAnswer) -> Bool {
        answer == .go
    }
}
