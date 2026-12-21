// Purpose: Task 0247 — the "Back to Updates" pill a book visited from an Updates note shows.
// Tapping it closes the book (the saved place never moved) and the library reopens the
// Updates sheet on the row the note came from.
//
// Key decisions:
// - Never over text: in the top chrome's title slot when the chrome is up, else in the
//   bottom-leading corner below the readout. The note card (a sheet) covers it while up; a plain
//   VoiceOver button.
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
            ReaderVisitBackButton(theme: theme) {
                visit.backToUpdates(forBook: bookKey)
                onBack()
            }
            .transition(.opacity)
        }
    }
}

/// The "Back to Updates" capsule, floating or in the top chrome's title slot.
struct ReaderVisitBackButton: View {
    let theme: ReaderThemeV2
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 12, weight: .semibold))
                Text("Back to Updates")
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(Color(theme.accentColor))
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Capsule().fill(theme.readerChromeBackground))
            .overlay(Capsule().stroke(Color(theme.ruleColor), lineWidth: 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Back to Updates")
        .accessibilityHint("Closes the book. Your reading place stays where it was.")
        .accessibilityIdentifier("readerVisitBackButton")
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
    /// Task 0247: the floating Back to Updates pill, only while the chrome is hidden, in the
    /// bottom-leading corner below the readout (the home-indicator strip, no text). With the
    /// chrome up the button is in the top chrome's title slot instead (PR #256 review).
    @ViewBuilder
    func visitPill(safeArea: EdgeInsets, hudUp: Bool) -> some View {
        if !hudUp {
            ReaderVisitPill(bookKey: book.fingerprintKey, theme: settingsStore.theme, onBack: { dismiss() })
                .padding(.bottom, max(4, safeArea.bottom - 30))
                .padding(.leading, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .zIndex(2)
        }
    }
}
