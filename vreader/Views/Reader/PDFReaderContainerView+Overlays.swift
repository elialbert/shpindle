// Purpose: Password, loading, error overlays, progress bar, and bottom overlay
// for PDFReaderContainerView. Pure code extraction — no logic changes.
//
// @coordinates-with: PDFReaderContainerView.swift, PDFPasswordPromptView.swift,
//   ReadingProgressBar.swift, PDFProgressHelper.swift, PDFReaderViewModel.swift

#if canImport(UIKit)
import SwiftUI

extension PDFReaderContainerView {

    // MARK: - Overlays

    @ViewBuilder
    var passwordOverlay: some View {
        Color.black.opacity(0.4)
            .ignoresSafeArea()
        PDFPasswordPromptView(
            password: $password,
            errorMessage: viewModel.errorMessage,
            onSubmit: {
                passwordAttemptId += 1
                submittedPassword = password
            },
            onCancel: {
                dismiss()
            }
        )
    }

    @ViewBuilder
    var loadingOverlay: some View {
        Color(.systemBackground).opacity(0.9)
            .ignoresSafeArea()
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.large)
            Text("Loading\u{2026}")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .accessibilityIdentifier("pdfReaderLoading")
    }

    func errorOverlay(message: String) -> some View {
        ZStack {
            Color(.systemBackground).opacity(0.9)
                .ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 48))
                    .foregroundStyle(.secondary)
                Text(message)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            .accessibilityIdentifier("pdfReaderError")
        }
    }

    /// Feature #60 WI-6b: shared bottom chrome (scrubber + labels +
    /// Contents/Notes/Display toolbar) replaces the legacy PDF
    /// progress bar + page-indicator overlay. Page-snap seek and the
    /// "Page X of Y" label are preserved; the pages/hour stat is
    /// dropped — the v2 design's two-label row has no slot for it.
    @ViewBuilder
    var bottomOverlay: some View {
        // Bug #214 / GH #834: do NOT apply a container `.accessibilityIdentifier`
        // here. A container identifier on `ReaderBottomChrome` propagates
        // onto every descendant accessibility element, overriding the
        // toolbar buttons' own identifiers (`readerDisplayButton` /
        // `readerNotesButton` — set inside `ReaderBottomChrome`) so XCUITest
        // cannot resolve them. EPUB/PDF mount the chrome with no wrapping
        // identifier. The
        // former `pdfBottomOverlay` identifier had no test consumer.
        PDFBottomChromeOverlay(
            theme: settingsStore?.theme ?? .default,
            readingProgress: readingProgress,
            currentPageIndex: viewModel.currentPageIndex,
            totalPages: viewModel.totalPages,
            preview: scrubPreview,
            onSeek: { seekValue in
                // Task 0114: one jump, on release; the drag itself only
                // moved the preview.
                let targetPage = PDFProgressHelper.pageForSeekValue(
                    seekValue: seekValue, totalPages: viewModel.totalPages
                )
                readingProgress = PDFProgressHelper.progressForPage(
                    currentPageIndex: targetPage, totalPages: viewModel.totalPages)
                jump(toPage: targetPage, source: .scrubber)
            },
            bookFingerprintKey: viewModel.bookFingerprintKey,
            jumpHistory: jumpHistory,
            onHistoryMove: { moveInHistory($0) }
        )
    }
}

/// The PDF bottom chrome. It reads the drag preview itself, so a drag tick
/// re-renders only this view: the page label and thumb follow the finger and
/// the PDF jumps once, on release (task 0114).
struct PDFBottomChromeOverlay: View {
    let theme: ReaderThemeV2
    let readingProgress: Double
    let currentPageIndex: Int
    let totalPages: Int
    let preview: ReaderScrubPreviewModel
    let onSeek: (Double) -> Void
    let bookFingerprintKey: String
    let jumpHistory: PDFJumpHistory
    let onHistoryMove: (ReadiumHistoryDirection) -> Void

    var body: some View {
        let totalPages = totalPages
        let page = preview.progress.map {
            PDFProgressHelper.pageForSeekValue(seekValue: $0, totalPages: totalPages)
        } ?? currentPageIndex
        let preview = preview
        ReaderBottomChrome(
            theme: theme,
            progress: .constant(readingProgress),
            onSeek: onSeek,
            discreteSteps: PDFProgressHelper.discreteSteps(totalPages: totalPages),
            leadingLabel: PDFProgressHelper.pageLabel(currentPageIndex: page, totalPages: totalPages),
            // Feature #101: the trailing slot is the pages readout — the
            // design's "N pages left in book" label.
            trailingLabel: Self.pagesLeftReadout(currentPageIndex: page, totalPages: totalPages),
            seekPreview: ReaderScrubPreview(
                progress: preview.progress,
                label: { fraction in
                    PDFProgressHelper.pageLabel(
                        currentPageIndex: PDFProgressHelper.pageForSeekValue(
                            seekValue: fraction, totalPages: totalPages),
                        totalPages: totalPages)
                },
                onDrag: { preview.progress = $0 }
            ),
            bookFingerprintKey: bookFingerprintKey,
            perBookBaseURL: ReaderContainerView.perBookSettingsBaseURL,
            linkHistoryControls: ReaderLinkHistoryControls(
                theme: theme, history: jumpHistory, onMove: onHistoryMove
            ),
            goToPageEnabled: totalPages > 0
        )
        // Task 0152: the bar dims with the page in the Dark theme.
        .lowLightDimmed(.multiply, isActive: theme.supportsLowLight)
    }

    /// Feature #101: "N pages left in book" — the design's canonical pages
    /// readout. The string form stays uniform for every count (Gate-4 r1
    /// Medium: no "Last page" substitution); only singular grammar varies.
    static func pagesLeftReadout(currentPageIndex: Int, totalPages: Int) -> String {
        let left = max(0, totalPages - currentPageIndex - 1)
        return left == 1 ? "1 page left in book" : "\(left) pages left in book"
    }
}
#endif
