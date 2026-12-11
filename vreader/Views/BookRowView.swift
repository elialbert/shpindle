// Purpose: List row view for a book in the library — re-skinned for
// feature #60 visual identity v2.
//
// Key decisions:
// - Horizontal layout: cover thumbnail (44×62), then a left-aligned
//   text stack — Source Serif 4 title, warm-taupe author, and a
//   metadata line carrying the format chip (or feature-#47 file-state
//   badge).
// - Visual tokens come from `LibraryCardTokens` (one home for the
//   design spec). Reading-time / speed metadata rows are omitted in
//   the v2 design — the row is cover + title + author + chip.
// - The feature-#47 file-state badge is preserved verbatim per state
//   (remote / downloading / failed / missing); only the chip container
//   is re-skinned to the design's warm-wash capsule.
// - Accessibility label uses AccessibilityFormatters for VoiceOver-
//   friendly expanded text; exposed as a testing surface so the WI-8
//   contract tests can pin it without inspecting SwiftUI internals.
//
// @coordinates-with: AccessibilityFormatters.swift, LibraryBookItem.swift,
//   CustomCoverStore.swift, LibraryCardTokens.swift, BookFileState.swift

import SwiftUI

/// List row view for a single book in the library.
struct BookRowView: View {
    let book: LibraryBookItem
    /// Bumped by parent when custom cover changes, to force reload.
    var coverVersion: Int = 0
    /// A download started by tapping this not-downloaded book is running (task 0128).
    var isDownloading: Bool = false

    var body: some View {
        HStack(spacing: LibraryCardTokens.rowContentSpacing) {
            // Cover thumbnail — shared spine/page-edge treatment.
            BookCoverArtView(
                image: customCoverImage,
                fingerprintKey: book.fingerprintKey,
                title: book.title,
                author: book.author,
                cornerRadius: LibraryCardTokens.rowCoverCornerRadius
            )
            .frame(
                width: LibraryCardTokens.rowCoverWidth,
                height: LibraryCardTokens.rowCoverHeight
            )

            // Title, author, metadata chip — left-aligned.
            VStack(alignment: .leading, spacing: 2) {
                Text(book.title)
                    .font(LibraryCardTokens.serifTitleFont(
                        size: LibraryCardTokens.rowTitleFontSize
                    ))
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .foregroundStyle(LibraryCardTokens.ink)

                if let author = book.author {
                    Text(author)
                        .font(.system(size: LibraryCardTokens.rowAuthorFontSize))
                        .foregroundStyle(LibraryCardTokens.subText)
                        .lineLimit(1)
                }

                metadataLine
            }

            Spacer(minLength: 0)

            // Trailing reading-progress ring (feature #60 WI-8).
            progressRing
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint(accessibilityHint)
    }

    // MARK: - Metadata line (feature #60 WI-8)

    /// The format / file-state chip followed by the reading-progress
    /// span — design `ListView`'s `gap:8` metadata row.
    private var metadataLine: some View {
        HStack(spacing: 8) {
            // Format badge OR file-state indicator (feature #47).
            fileStateBadge
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(badgeBackground)
                .foregroundStyle(badgeForeground)
                .clipShape(RoundedRectangle(cornerRadius: 4))

            if let progressText = progressMetadataText {
                Text(progressText)
                    .font(.system(size: 11))
                    .foregroundStyle(progressMetadataColor)
                    .lineLimit(1)
            }
        }
        .padding(.top, 3)
    }

    /// Progress span text per `ReadingProgressState`:
    /// - `.inProgress` → "X%", plus " · last-read" when a last-read
    ///   timestamp exists.
    /// - `.finished`   → "Finished".
    /// - `.notStarted` → nil. The design's "{n} pages" branch needs a
    ///   page count `LibraryBookItem` does not carry; the chip stands
    ///   alone here rather than inventing a substitute metric.
    private var progressMetadataText: String? {
        switch book.readingProgressState {
        case .notStarted:
            return nil
        case .finished:
            return "Finished"
        case .inProgress(let fraction):
            let percent = Int((fraction * 100).rounded())
            if let lastReadAt = book.lastReadAt {
                let relative = ReadingTimeFormatter.formatRelativeLastRead(
                    from: lastReadAt
                )
                return "\(percent)% · \(relative)"
            }
            return "\(percent)%"
        }
    }

    /// Progress span colour — the finished green for a completed book,
    /// otherwise the warm sub-text token.
    private var progressMetadataColor: Color {
        book.readingProgressState == .finished
            ? LibraryCardTokens.finishedStatus
            : LibraryCardTokens.subText
    }

    /// Trailing oxblood progress ring — shown only while the book is
    /// partially read (design `ListView`).
    @ViewBuilder
    private var progressRing: some View {
        if case .inProgress(let fraction) = book.readingProgressState {
            LibraryProgressRing(progress: fraction)
        }
    }

    // MARK: - File-state badge

    /// Format badge ("EPUB", "PDF", …), or "Missing" when the book's file
    /// isn't on this device.
    @ViewBuilder
    private var fileStateBadge: some View {
        let text = fileStateBadgeText
        if let symbol = fileStateBadgeSymbol {
            Label(text, systemImage: symbol)
                .font(.system(size: LibraryCardTokens.rowChipFontSize))
                .fontWeight(.semibold)
                .labelStyle(.titleAndIcon)
        } else {
            Text(text)
                .font(.system(size: LibraryCardTokens.rowChipFontSize))
                .fontWeight(.semibold)
                .tracking(0.5)
        }
    }

    /// Badge text — the format badge, or "Missing" without a local file.
    private var fileStateBadgeText: String {
        if isDownloading { return "Downloading…" }
        return book.fileState.isReadable ? book.formatBadge : book.fileState.unavailableBadgeText
    }

    /// SF Symbol for a missing file; nil for `.local` (format badge is
    /// text-only).
    private var fileStateBadgeSymbol: String? {
        if isDownloading { return "arrow.down.circle" }
        return book.fileState.isReadable ? nil : book.fileState.unavailableBadgeSymbol
    }

    /// Chip fill — the design's warm wash for the format badge, a format
    /// color tint for a missing file.
    private var badgeBackground: Color {
        switch book.fileState {
        case .local: return LibraryCardTokens.chipBackground
        default:     return formatColor.opacity(0.15)
        }
    }

    /// Chip text/icon colour — warm sub-text for the format badge,
    /// format colour for a missing file.
    private var badgeForeground: Color {
        switch book.fileState {
        case .local: return LibraryCardTokens.subText
        default:     return formatColor
        }
    }

    // MARK: - Testing surface

    /// Exposed so the WI-8 contract tests can assert the accessibility
    /// contract + file-state badge logic without inspecting opaque
    /// SwiftUI modifier state.
    var accessibilityLabelForTesting: String { accessibilityLabel }
    var accessibilityHintForTesting: String { accessibilityHint }
    var fileStateBadgeTextForTesting: String { fileStateBadgeText }
    var fileStateBadgeSymbolForTesting: String? { fileStateBadgeSymbol }

    /// The reading-progress span text, or nil for a not-started book —
    /// pins the `X% · last-read` / `Finished` contract without a render.
    var progressMetadataTextForTesting: String? { progressMetadataText }

    /// Which progress state the row derives — the span and trailing
    /// ring are otherwise opaque SwiftUI subviews.
    var progressStateForTesting: LibraryBookItem.ReadingProgressState {
        book.readingProgressState
    }

    // MARK: - Private

    private let accessibilityHint = "Double tap to open"

    /// Loads the custom cover for this book (if any). `coverVersion`
    /// dependency ensures SwiftUI re-evaluates when covers change.
    private var customCoverImage: UIImage? {
        _ = coverVersion // force re-evaluation when version changes
        return CustomCoverStore.loadCover(for: book.fingerprintKey)
    }

    /// Format colour — still used by the metadata chip's background /
    /// foreground for non-`.local` file states.
    private var formatColor: Color {
        switch book.format.lowercased() {
        case "epub": return .blue
        case "pdf": return .red
        case "txt": return .gray
        case "md": return .purple
        default: return .secondary
        }
    }

    private var accessibilityLabel: String {
        AccessibilityFormatters.accessibleBookDescription(
            title: book.title,
            author: book.author,
            format: book.format,
            isFileMissing: !book.fileState.isReadable
        )
    }
}
