// Purpose: Shows a Shpindex position offer in the open reader (task 0101, booksync
// §16.6). Re-reads the open offer on open and after each sync; Go navigates to
// the offered place, Stay keeps the page, both answer it so it is not asked again.
// Closing the card hides it until the book is next opened.
//
// @coordinates-with: ShpindexPositionOfferBanner.swift,
//   PersistenceActor+ShpindexPositionOffer.swift, ReaderContainerView.swift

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
        let persistence = PersistenceActor(modelContainer: modelContext.container)
        let offer = try? await persistence.openPositionOffer(bookFingerprintKey: book.fingerprintKey)
        guard !Task.isCancelled, offer != positionOffer else { return }
        withAnimation { positionOffer = offer }
    }

    private func answerPositionOffer(_ offer: ShpindexPositionOfferInfo, _ answer: ShpindexPositionOfferAnswer) {
        withAnimation { positionOffer = nil }
        let container = modelContext.container
        Task {
            let persistence = PersistenceActor(modelContainer: container)
            let answered = (try? await persistence.answerPositionOffer(
                bookId: offer.bookId, rev: offer.rev, answer: answer
            )) ?? false
            if answered, answer == .go {
                NotificationCenter.default.post(name: .readerNavigateToLocator, object: offer.locator)
            }
        }
    }
}
