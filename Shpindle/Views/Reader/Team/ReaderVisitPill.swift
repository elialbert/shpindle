// Purpose: Task 0247 — the "Back to Updates" pill a book visited from an Updates note shows.
// Tapping it closes the book (the saved place never moved) and the library reopens the
// Updates sheet on the row the note came from.
//
// Key decisions:
// - Never over text: under the top chrome when that is up, else in the bottom-leading corner
//   below the readout. The note card (a sheet) covers it while up; a plain VoiceOver button.
// - Shown only while the visit is on: it goes when the visit becomes reading.
//
// @coordinates-with: ReaderVisit.swift, ReaderContainerView.swift, LibraryView.swift

import SwiftUI

struct ReaderVisitPill: View {
    let bookKey: String
    let theme: ReaderThemeV2
    let onBack: () -> Void
    var visit: ReaderVisit = .shared

    var body: some View {
        if visit.showsBackPill(bookKey) {
            Button {
                visit.backToUpdates(forBook: bookKey)
                onBack()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Back to Updates")
                        .font(.system(size: 13, weight: .medium))
                }
                .foregroundStyle(Color(theme.accentColor))
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Capsule().fill(theme.readerChromeBackground))
                .overlay(Capsule().stroke(Color(theme.ruleColor), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back to Updates")
            .accessibilityHint("Closes the book. Your reading place stays where it was.")
            .accessibilityIdentifier("readerVisitBackButton")
            .transition(.opacity)
        }
    }
}

extension View {
    /// Task 0247: runs `action` for each change of this book's visit (`ReaderVisit`).
    func readerVisitEvents(bookKey: String, perform action: @escaping (ReaderVisit.Event) -> Void) -> some View {
        onReceive(NotificationCenter.default.publisher(for: .readerVisitDidChange)) { note in
            guard note.object as? String == bookKey, let event = note.readerVisitEvent else { return }
            action(event)
        }
    }
}

extension ReaderContainerView {
    /// Task 0247: the Back to Updates pill, placed clear of the page's text.
    func visitPill(safeArea: EdgeInsets, hudUp: Bool) -> some View {
        ReaderVisitPill(bookKey: book.fingerprintKey, theme: settingsStore.theme, onBack: { dismiss() })
            .padding(.top, hudUp
                ? max(24, safeArea.top) + ReaderTopChrome.controlsHeight + ReaderTopChrome.bottomPadding + 8 : 0)
            .padding(.bottom, hudUp ? 0 : max(4, safeArea.bottom - 30))
            .padding(.leading, hudUp ? 0 : 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: hudUp ? .top : .bottomLeading)
            .animation(ReaderChromeTiming.animation, value: hudUp)
            .zIndex(2)
    }
}
