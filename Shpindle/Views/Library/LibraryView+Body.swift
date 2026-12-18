// Purpose: Feature #60 WI-9 — the grid / list body, empty state, and
// per-book context menu for the re-skinned `LibraryView`. Split out of
// `LibraryView.swift` to keep each file near the ~300-line guideline
// (rule 50 §9). The split mirrors `ReaderContainerView` ↔
// `ReaderContainerView+Sheets.swift`.
//
// Behavior is preserved verbatim from the pre-#60 `LibraryView`: the
// 3-column grid, the rounded list card, list-mode swipe-to-delete, the
// empty-state CTA, and the Info / Share / Set-Cover / Remove-Cover /
// Delete context menu (feature #47 share gating).
//
// Key decision: list mode is a native `List` (insetGrouped style) so
// `.swipeActions` swipe-to-delete survives the re-skin. `List` cannot
// nest inside a `ScrollView`, so the Continue-reading rail + the "All
// books" sort header are list rows at the top of the `List` in list
// mode. Grid mode keeps a `ScrollView` + `LazyVGrid`.
//
// @coordinates-with: LibraryView.swift, BookCardView.swift,
//   BookRowView.swift, LibrarySectionHeader.swift, ContinueReadingRail.swift,
//   LibraryCardTokens.swift, CustomCoverStore.swift,
//   AccessibilityFormatters.swift

import SwiftUI

extension LibraryView {

    // MARK: - Grid body

    /// 3-column generative-cover grid — design `GridView`'s
    /// `repeat(3, 1fr)` with the design's `22px 14px` gaps.
    var gridBody: some View {
        LazyVGrid(
            columns: Array(
                repeating: GridItem(.flexible(), spacing: 14),
                count: 3
            ),
            spacing: 22
        ) {
            ForEach(displayedBooks) { book in
                Button {
                    tapBook(book)
                } label: {
                    BookCardView(
                        book: book,
                        coverVersion: coverPickCoordinator.coverVersion,
                        isDownloading: viewModel.downloadingKeys.contains(book.fingerprintKey))
                }
                .buttonStyle(.plain)
                .contextMenu {
                    bookContextMenu(for: book)
                }
                .accessibilityIdentifier("bookCard_\(book.fingerprintKey)")
                .accessibilityLabel(AccessibilityFormatters.accessibleBookDescription(
                    title: book.title,
                    author: book.author,
                    format: book.format,
                    isFileMissing: !book.fileState.isReadable
                ))
                .accessibilityHint(book.isReadable ? "Double tap to open" : "Double tap to download and open")
            }
        }
        .padding(.horizontal, LibraryCardTokens.shellContentPadding)
    }

    // MARK: - List body

    /// Rounded white list card — design `ListView`. A native `List`
    /// with the inset-grouped style gives the design's 20pt-radius
    /// `#fff` card + hairline dividers natively, and — unlike a
    /// `LazyVStack` — keeps `.swipeActions` swipe-to-delete working.
    /// The rail + sort header ride as leading rows because `List`
    /// cannot nest inside a `ScrollView`.
    var listBody: some View {
        List {
            if hasContinueReadingRail {
                continueReadingRail
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }

            LibrarySectionHeader(sortOrder: $viewModel.sortOrder)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

            Section {
                ForEach(displayedBooks) { book in
                    listRow(for: book)
                }
            }
            .listRowBackground(LibraryCardTokens.listCardBackground)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
    }

    /// One list row — the WI-8 `BookRowView` wrapped with the open tap,
    /// the context menu, and the trailing swipe-to-delete action.
    private func listRow(for book: LibraryBookItem) -> some View {
        Button {
            tapBook(book)
        } label: {
            BookRowView(
                book: book,
                coverVersion: coverPickCoordinator.coverVersion,
                isDownloading: viewModel.downloadingKeys.contains(book.fingerprintKey))
        }
        .buttonStyle(.plain)
        .contextMenu {
            bookContextMenu(for: book)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            // NOT `role: .destructive`: UIKit removes a destructive swipe
            // row from the collection view the moment it is tapped, but
            // the book is only deleted after the confirmation alert. The
            // two row counts then disagree and UICollectionView aborts
            // ("Invalid number of items in section", task 0121).
            Button {
                bookToDelete = book
            } label: {
                Label("Delete", systemImage: "trash")
            }
            .tint(.red)
            .accessibilityIdentifier("bookRowDelete_\(book.fingerprintKey)")

            if book.canRemoveDownload {
                // Not destructive: the row stays, so no UIKit row removal (task 0121).
                Button {
                    Task { await viewModel.removeDownload(fingerprintKey: book.fingerprintKey) }
                } label: {
                    Label("Remove download", systemImage: "icloud.and.arrow.down")
                }
                .tint(.orange)
                .accessibilityIdentifier("bookRowRemoveDownload_\(book.fingerprintKey)")
            }
        }
        .accessibilityIdentifier("bookRow_\(book.fingerprintKey)")
        .accessibilityLabel(AccessibilityFormatters.accessibleBookDescription(
            title: book.title,
            author: book.author,
            format: book.format,
            isFileMissing: !book.fileState.isReadable
        ))
        .accessibilityHint(book.isReadable ? "Double tap to open" : "Double tap to download and open")
    }

    /// Whether the Continue-reading rail should render — used by
    /// `listBody` to decide whether to emit the rail row.
    private var hasContinueReadingRail: Bool {
        guard containerModel.showsContinueReadingRail else { return false }
        return !containerModel.continueReadingBooks(in: viewModel.books).isEmpty
    }

    // MARK: - Empty state

    /// Empty-library onboarding CTA — re-skinned to the warm-paper
    /// palette + Source Serif 4 headline.
    var emptyState: some View {
        VStack(spacing: 20) {
            Image(systemName: "books.vertical")
                .font(.system(size: 64))
                .foregroundStyle(LibraryCardTokens.subText)
                .accessibilityHidden(true)

            Text("Your Library is Empty")
                .font(LibraryCardTokens.serifTitleFont(size: 22))
                .fontWeight(.semibold)
                .foregroundStyle(LibraryCardTokens.ink)

            Text("Import books to start reading. Supports EPUB, PDF, and Kindle formats.")
                .font(.body)
                .foregroundStyle(LibraryCardTokens.subText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)

            Button {
                isShowingImporter = true
            } label: {
                Label("Import Books", systemImage: "plus.circle.fill")
                    .font(.headline)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(LibraryCardTokens.accent)
            .accessibilityIdentifier("importBooksButton")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("emptyLibraryState")
    }

    // MARK: - Context menu

    /// Per-book long-press context menu — Info / Share / Set Cover /
    /// Remove Cover / Delete. Preserved verbatim
    /// from the pre-#60 `LibraryView`.
    @ViewBuilder
    func bookContextMenu(for book: LibraryBookItem) -> some View {
        Button {
            bookForInfo = book
        } label: {
            Label("Info", systemImage: "info.circle")
        }

        // Share gated by feature #47 WI-5: only `.local` rows have
        // bytes to share. Non-`.local` rows omit the item rather than
        // showing it disabled.
        if book.canShare {
            Button {
                bookToShare = book
            } label: {
                Label("Share", systemImage: "square.and.arrow.up")
            }
        }

        Divider()

        Button {
            coverPickCoordinator.present(for: book)
        } label: {
            Label("Set Cover", systemImage: "photo")
        }

        if CustomCoverStore.hasCover(for: book.fingerprintKey) {
            Button(role: .destructive) {
                try? CustomCoverStore.removeCover(for: book.fingerprintKey)
                coverPickCoordinator.bumpCoverVersion()
            } label: {
                Label("Remove Cover", systemImage: "photo.badge.minus")
            }
        }

        Divider()

        if book.canRemoveDownload {
            Button {
                Task { await viewModel.removeDownload(fingerprintKey: book.fingerprintKey) }
            } label: {
                Label("Remove download", systemImage: "icloud.and.arrow.down")
            }
            .accessibilityIdentifier("bookRemoveDownload_\(book.fingerprintKey)")
        }

        Button(role: .destructive) {
            bookToDelete = book
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }

}
